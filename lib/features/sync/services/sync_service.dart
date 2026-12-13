import 'dart:async';
import 'dart:convert';

import 'sync_acknowledgement.dart';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class SyncService {
  SyncService._();

  static final SyncService instance = SyncService._();

  bool _isSyncing = false;
  int _assetLifecycleRevision = 0;
  bool _isPullingCoreData = false;
  bool _isPullingSnapshots = false;
  Future<bool>? _inFlightCorePull;
  Future<int>? _inFlightSnapshotPull;
  Future<bool>? _inFlightRefresh;
  String? _inFlightCorePullUserId;
  String? _inFlightSnapshotPullUserId;
  String? _inFlightRefreshUserId;

  bool get canSync =>
      !AppDatabase.isDemo && AuthService.isInitialized && AuthService.currentUser != null;

  bool get isSyncing => _isSyncing || _isPullingCoreData || _isPullingSnapshots;

  Future<bool> syncNow({
    String reason = 'manual',
    bool requireAcknowledgement = true,
    String? expectedUserId,
  }) async {
    if (!canSync || _isSyncing) {
      return false;
    }

    _isSyncing = true;
    try {
      final startedUserId = AuthService.currentUser?.id;
      final owner = await AppDatabase.instance.localDataOwner();
      if (startedUserId == null ||
          (expectedUserId != null && startedUserId != expectedUserId) ||
          AuthService.currentUser?.id != startedUserId ||
          (owner != null && owner != startedUserId)) {
        return false;
      }
      if (owner == null) {
        if (await AppDatabase.instance.hasLocalCoreData()) return false;
        await AppDatabase.instance.assignLocalDataOwner(startedUserId);
      }
      if (!await _syncAssetClosures(startedUserId, closed: false)) return false;
      final payload = await _buildPayload();
      if (AuthService.currentUser?.id != startedUserId) return false;
      final session = AuthService.client.auth.currentSession;
      debugPrint(
        '[sync] start reason=$reason canSync=$canSync hasSession=${session != null}',
      );
      if (_isPayloadEmpty(payload)) {
        debugPrint('[sync] skipped empty payload reason=$reason');
        return await _syncAssetClosures(startedUserId, closed: true);
      }

      final response = await AuthService.client.functions
          .invoke('sync-local-db', body: payload)
          .onError<FunctionException>((error, stackTrace) async {
            final details = error.details;
            if (details is Map &&
                details['error'] == 'asset_closed' &&
                details['closed_assets'] is String &&
                AuthService.currentUser?.id == startedUserId &&
                await AppDatabase.instance.localDataOwner() == startedUserId) {
              final decoded = jsonDecode(details['closed_assets'] as String);
              if (decoded is Map) {
                _assetLifecycleRevision++;
                await AppDatabase.instance.applyRemoteAssetClosures(
                  Map<String, String>.from(decoded),
                );
              }
            }
            Error.throwWithStackTrace(error, stackTrace);
          });
      debugPrint('[sync] response reason=$reason status=${response.status}');
      if (response.status != 200) {
        debugPrint('[sync] non-200 reason=$reason');
        return false;
      }
      if (response.data is Map && (response.data as Map)['ok'] == false) {
        debugPrint('[sync] rejected reason=$reason');
        return false;
      }
      final responsePayload = response.data is Map
          ? Map<String, Object?>.from(response.data as Map)
          : const <String, Object?>{};
      if (AuthService.currentUser?.id != startedUserId) return false;
      final acceptedClientIds = responsePayload['accepted_client_ids'] is Map
          ? Map<String, Object?>.from(
              responsePayload['accepted_client_ids'] as Map,
            )
          : null;
      final conflictCount = responsePayload['conflict_count'];
      if (conflictCount is num && conflictCount > 0) {
        debugPrint(
          '[sync] conflict reason=$reason count=${conflictCount.toInt()}',
        );
      }
      if (requireAcknowledgement &&
          !syncPayloadWasAccepted(payload, responsePayload)) {
        return false;
      }
      await AppDatabase.instance.markDirtySyncPayloadAsSynced(
        payload,
        acceptedClientIds,
      );
      debugPrint('[sync] success reason=$reason');
      return await _syncAssetClosures(startedUserId, closed: true);
    } catch (error, stackTrace) {
      final session = AuthService.client.auth.currentSession;
      debugPrint('[sync] failed reason=$reason type=${error.runtimeType}');
      debugPrint(
        '[sync] session state reason=$reason hasSession=${session != null}',
      );
      debugPrintStack(stackTrace: stackTrace);
      return false;
    } finally {
      _isSyncing = false;
    }
  }

  Future<bool> _syncAssetClosures(String userId, {required bool closed}) async {
    final db = AppDatabase.instance;
    for (final asset in await db.fetchPendingAssetClosures()) {
      final clientId = asset.clientId;
      final requestedClosed = asset.pendingClosed;
      if (clientId == null || requestedClosed != closed) continue;
      if (AuthService.currentUser?.id != userId) return false;
      final result = await AuthService.client.rpc(
        'set_asset_closed',
        params: {
          'p_client_id': clientId,
          'p_closed': requestedClosed,
          'p_expected_closed_at': asset.closedAt,
        },
      );
      if (AuthService.currentUser?.id != userId ||
          await db.localDataOwner() != userId) {
        return false;
      }
      if (result is! Map ||
          !['applied', 'conflict', 'has_balance'].contains(result['status'])) {
        return false;
      }
      _assetLifecycleRevision++;
      await db.completeAssetClosure(
        clientId,
        requestedClosed: closed,
        closedAt: result['closed_at'] as String?,
      );
    }
    return true;
  }

  void syncInBackground({String reason = 'background'}) {
    unawaited(syncNow(reason: reason));
  }

  Future<bool> pullRemoteCoreData({
    String reason = 'foreground',
    bool allowAccountSwitch = false,
    bool allowSafeAccountSwitch = false,
  }) async {
    final userId = AuthService.currentUser?.id;
    if (userId == null || !canSync) {
      return false;
    }
    if (_inFlightCorePull != null && _inFlightCorePullUserId == userId) {
      return _inFlightCorePull!;
    }
    if (_isPullingCoreData && _inFlightCorePullUserId == userId) {
      return false;
    }

    final future = _pullRemoteCoreDataInternal(
      reason: reason,
      userId: userId,
      allowAccountSwitch: allowAccountSwitch,
      allowSafeAccountSwitch: allowSafeAccountSwitch,
    );
    _inFlightCorePull = future;
    _inFlightCorePullUserId = userId;
    try {
      return await future;
    } finally {
      if (identical(_inFlightCorePull, future)) {
        _inFlightCorePull = null;
        _inFlightCorePullUserId = null;
      }
    }
  }

  // Reopening a clean portfolio shortly after a complete pull should not start
  // another burst of Data API reads while the next stock quote is loading.
  Future<Duration> remainingAutoPullDelay(String userId) async {
    try {
      final stamp = await SharedPreferencesAsync().getInt('last_full_pull_$userId');
      if (stamp == null) return Duration.zero;
      final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(stamp));
      const interval = Duration(seconds: 30);
      return age.isNegative || age >= interval ? Duration.zero : interval - age;
    } catch (_) {
      return Duration.zero;
    }
  }

  Future<bool> refreshFromServer({String reason = 'foreground'}) async {
    final userId = AuthService.currentUser?.id;
    if (userId == null || !canSync) {
      return false;
    }
    if (_inFlightRefresh != null && _inFlightRefreshUserId == userId) {
      return _inFlightRefresh!;
    }
    final future = _refreshFromServerInternal(reason: reason);
    _inFlightRefresh = future;
    _inFlightRefreshUserId = userId;
    try {
      return await future;
    } finally {
      if (identical(_inFlightRefresh, future)) {
        _inFlightRefresh = null;
        _inFlightRefreshUserId = null;
      }
    }
  }

  Future<int> pullRemoteSnapshots({String reason = 'foreground'}) async {
    final userId = AuthService.currentUser?.id;
    if (userId == null || !canSync) {
      return 0;
    }
    if (_inFlightSnapshotPull != null &&
        _inFlightSnapshotPullUserId == userId) {
      return _inFlightSnapshotPull!;
    }
    if (_isPullingSnapshots && _inFlightSnapshotPullUserId == userId) {
      return 0;
    }

    final future = _pullRemoteSnapshotsInternal(reason: reason, userId: userId);
    _inFlightSnapshotPull = future;
    _inFlightSnapshotPullUserId = userId;
    try {
      return await future;
    } finally {
      if (identical(_inFlightSnapshotPull, future)) {
        _inFlightSnapshotPull = null;
        _inFlightSnapshotPullUserId = null;
      }
    }
  }

  Future<bool> _pullRemoteCoreDataInternal({
    required String reason,
    required String userId,
    required bool allowAccountSwitch,
    required bool allowSafeAccountSwitch,
  }) async {
    _isPullingCoreData = true;
    try {
      final owner = await AppDatabase.instance.localDataOwner();
      if (!allowAccountSwitch &&
          !allowSafeAccountSwitch &&
          owner != userId &&
          await AppDatabase.instance.hasLocalCoreData()) {
        debugPrint(
          '[core-pull] blocked: local data belongs to another or unknown account',
        );
        return false;
      }
      if (await AppDatabase.instance.hasPendingSyncChanges() ||
          (owner == userId &&
              (await AppDatabase.instance.fetchPendingAssetClosures())
                  .isNotEmpty)) {
        if (owner != userId ||
            !await syncNow(
              reason: '${reason}_before_pull',
              requireAcknowledgement: true,
            )) {
          debugPrint('[core-pull] blocked: local changes need synchronization');
          return false;
        }
      }
      final assetLifecycleRevision = _assetLifecycleRevision;
      debugPrint('[core-pull] start reason=$reason');
      final response = await AuthService.client.functions.invoke(
        'get-sync-local-db',
        body: const <String, Object?>{},
      );
      debugPrint(
        '[core-pull] response reason=$reason status=${response.status}',
      );

      if (response.status != 200 || response.data is! Map) {
        return false;
      }

      final payload = Map<String, dynamic>.from(response.data as Map);
      if (payload['ok'] != true) {
        return false;
      }
      if (!_isSupportedCorePayload(payload)) {
        debugPrint(
          '[core-pull] unsupported payload reason=$reason '
          'payload_version=${payload['payload_version']} '
          'schema_mode=${payload['schema_mode']}',
        );
        return false;
      }

      debugPrint(
        '[core-pull] payload counts reason=$reason '
        'assets=${_payloadCount(payload['assets'])} '
        'holdings=${_payloadCount(payload['holdings'])} '
        'cash_accounts=${_payloadCount(payload['cash_accounts'])} '
        'transaction_events=${_payloadCount(payload['transaction_events'])} '
        'transaction_lines=${_payloadCount(payload['transaction_lines'])}',
      );
      if (AuthService.currentUser?.id != userId) {
        debugPrint('[core-pull] ignored stale response reason=$reason');
        return false;
      }
      await AppDatabase.instance.replaceLocalSyncData(
        payload,
        requireCleanLocal: true,
        ownerId: userId,
        enforceOwnerMatch: true,
        expectedOwnerId: owner,
        requireOwnerlessMatch: allowSafeAccountSwitch && !allowAccountSwitch,
        canApply: () =>
            AuthService.currentUser?.id == userId &&
            assetLifecycleRevision == _assetLifecycleRevision,
      );
      debugPrint('[core-pull] success reason=$reason');
      return true;
    } catch (error, stackTrace) {
      debugPrint('[core-pull] failed reason=$reason type=${error.runtimeType}');
      debugPrintStack(stackTrace: stackTrace);
      return false;
    } finally {
      _isPullingCoreData = false;
    }
  }

  Future<bool> _refreshFromServerInternal({required String reason}) async {
    final userId = AuthService.currentUser?.id;
    final corePulled = await pullRemoteCoreData(reason: '${reason}_core');
    if (!corePulled) {
      return false;
    }

    final snapshots = await pullRemoteSnapshots(reason: '${reason}_snapshots');
    if (snapshots >= 0 && userId != null && AuthService.currentUser?.id == userId) {
      try {
        await SharedPreferencesAsync().setInt(
          'last_full_pull_$userId',
          DateTime.now().millisecondsSinceEpoch,
        );
      } catch (_) {
        // Preference storage is optional. The pull itself succeeded.
      }
    }
    return true;
  }

  bool _isSupportedCorePayload(Map<String, dynamic> payload) {
    return payload['payload_version'] == 4 &&
        payload['schema_mode'] == 'ledger_only_delta';
  }

  int _payloadCount(Object? value) {
    return value is List ? value.length : 0;
  }

  Future<int> _pullRemoteSnapshotsInternal({
    required String reason,
    required String userId,
  }) async {
    _isPullingSnapshots = true;
    try {
      debugPrint('[snapshot-pull] start reason=$reason');
      final db = AppDatabase.instance;
      bool sameUser() => AuthService.currentUser?.id == userId;
      if (await db.localDataOwner() != userId || !sameUser()) return -1;

      Future<Map<String, dynamic>> request(Map<String, Object?> body) async {
        if (!sameUser()) throw StateError('Snapshot owner changed');
        final response = await AuthService.client.functions.invoke(
          'get-portfolio-snapshots',
          body: body,
        );
        final data = response.data;
        if (response.status != 200 ||
            data is! Map ||
            data['ok'] != true ||
            data['user_id'] != userId ||
            !sameUser()) {
          throw StateError('Invalid snapshot response');
        }
        return Map<String, dynamic>.from(data);
      }

      List<Map<String, dynamic>> rows(Map<String, dynamic> payload) =>
          (payload['snapshots'] as List).cast<Map<String, dynamic>>();

      final manifest = await request({'mode': 'manifest'});
      if (!manifest.containsKey('revisions')) {
        // Servers predating revision tracking return the full snapshot payload.
        return await db.importRemotePortfolioSnapshots(
          rows(manifest),
          ownerId: userId,
          canApply: sameUser,
        );
      }
      final revisions = Map<String, String>.from(manifest['revisions'] as Map);
      final local = await db.snapshotRevisions();
      final changed = revisions.keys
          .where((date) => revisions[date] != local[date])
          .toList();
      final removed = local.keys
          .where((date) => !revisions.containsKey(date))
          .toList();
      var imported = 0;
      for (var start = 0; start < changed.length; start += 20) {
        final dates = changed.skip(start).take(20).toList();
        final snapshots = rows(
          await request({'mode': 'dates', 'dates': dates}),
        );
        if (snapshots.any(
          (row) =>
              !dates.contains(row['snapshot_date']) ||
              row['sync_revision'] is! String,
        )) {
          throw StateError('Invalid snapshot batch');
        }
        imported += await db.importRemotePortfolioSnapshots(
          snapshots,
          ownerId: userId,
          canApply: sameUser,
        );
      }
      await db.importRemotePortfolioSnapshots(
        [],
        removedDates: removed,
        ownerId: userId,
        canApply: sameUser,
      );
      return imported;
    } catch (error, stackTrace) {
      debugPrint(
        '[snapshot-pull] failed reason=$reason type=${error.runtimeType}',
      );
      debugPrintStack(stackTrace: stackTrace);
      return -1;
    } finally {
      _isPullingSnapshots = false;
    }
  }

  void pullRemoteSnapshotsInBackground({String reason = 'background'}) {
    unawaited(pullRemoteSnapshots(reason: reason));
  }

  Future<Map<String, Object?>> _buildPayload() async {
    return AppDatabase.instance.buildDirtySyncPayload();
  }

  bool _isPayloadEmpty(Map<String, Object?> payload) {
    for (final entry in payload.entries) {
      final value = entry.value;
      if (value is List && value.isNotEmpty) {
        return false;
      }
    }
    return true;
  }
}

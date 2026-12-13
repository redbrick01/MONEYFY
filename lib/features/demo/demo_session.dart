import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/auth/services/app_data_lifecycle_service.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';

/// Keep daily records and transactions aligned even when the app is installed
/// months after the example portfolio was captured. Use UTC calendar days to
/// avoid daylight-saving transitions changing the number of days.
Map<String, dynamic> _readSeed(Uint8List bytes) {
  final data =
      jsonDecode(utf8.decode(gzip.decode(bytes))) as Map<String, dynamic>;
  final days = (data['days'] as List).cast<Map<String, dynamic>>();
  final now = DateTime.now();
  final today = DateTime.utc(now.year, now.month, now.day);
  final offset = today.difference(
    DateTime.parse('${days.last['snapshot_date']}T00:00:00Z'),
  );
  String shift(String date) => DateTime.parse(
    '${date}T00:00:00Z',
  ).add(offset).toIso8601String().substring(0, 10);
  for (final day in days) {
    day['snapshot_date'] = shift(day['snapshot_date']);
    day['created_at'] = "${day['snapshot_date']}T00:00:00";
  }
  for (final event in data['transaction_events']) {
    event['occurred_at'] = shift(event['occurred_at']);
  }
  return data;
}

abstract final class DemoSession {
  static const owner = 'local-demo';
  static bool _busy = false;
  static String? _previousLock;

  static void _checkAccess() {
    if (AuthService.currentUser != null || SyncService.instance.isSyncing) {
      throw StateError('계정 상태가 변경되었어요.');
    }
  }

  static Future<void> start() async {
    if (_busy) throw StateError('체험 준비 중입니다.');
    _checkAccess();
    _busy = true;
    final next = AppDatabase.demo();
    try {
      final asset = await rootBundle.load('assets/demo.json.gz');
      final data = await compute(_readSeed, Uint8List.sublistView(asset));
      final days = (data.remove('days') as List).cast<Map<String, dynamic>>();
      final targets = (data.remove('targets') as Map).cast<String, num>();
      await next.transaction(() async {
        await next.replaceLocalSyncData(data, ownerId: owner);
        await next.saveExchangeRate(
          currencyPair: 'USD/KRW',
          rate: days.last['exchange_rate'].toDouble(),
        );
        final assets = await next.select(next.assets).get();
        await next.saveAssetAllocationTargets({
          for (final asset in assets)
            asset.id: targets[asset.title]!.toDouble(),
        });
        await next.importRemotePortfolioSnapshots(days, ownerId: owner);
      });
      _checkAccess();
      if (!AppDatabase.isDemo) {
        final scope = AppDataLifecycleService.state.value;
        _previousLock = scope.isReplacing ? scope.message : null;
      }
      final old = AppDatabase.switchDemo(next);
      AppDataLifecycleService.completeReplacement(refreshReason: 'demo_start');
      await old?.close();
    } catch (_) {
      if (!identical(AppDatabase.instance, next)) await next.close();
      rethrow;
    } finally {
      _busy = false;
    }
  }

  static Future<void> end() async {
    if (_busy || !AppDatabase.isDemo) return;
    final old = AppDatabase.switchDemo(null);
    AppDataLifecycleService.completeReplacement(refreshReason: 'demo_end');
    if (_previousLock != null) {
      AppDataLifecycleService.beginReplacement(message: _previousLock!);
    }
    _previousLock = null;
    await old?.close();
  }
}

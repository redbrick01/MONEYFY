import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'dart:ui' show AppExitResponse;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:path/path.dart' as p;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/auth/services/app_data_lifecycle_service.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';
import 'package:moneyfy/features/demo/demo_session.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'local_mcp_bridge.dart';

/// Explicit consent is scoped to one app run, database and owner.
class McpSession extends ChangeNotifier {
  McpSession({this.windowsData});
  static final instance = McpSession(
    windowsData: Platform.isWindows
        ? Platform.environment['LOCALAPPDATA'] ?? ''
        : null,
  );
  final String? windowsData;
  AppLifecycleListener? _lifecycle;
  File? _sessionFile;
  String? _sessionJson;

  Future<void> _publish(String json) async {
    final data = windowsData;
    if (data == null) {
      await channel.invokeMethod<void>('setSession', json);
      return;
    }
    if (!p.isAbsolute(data)) throw StateError('LOCALAPPDATA is missing');
    final folder = await Directory(
      p.join(data, 'MONEYFY'),
    ).create(recursive: true);
    final file = File(p.join(folder.path, 'mcp-session.json'));
    final temp = await folder.createTemp('session-');
    try {
      final staging = File(p.join(temp.path, 'session.json'));
      await staging.writeAsString(json, flush: true);
      await staging.rename(file.path);
      _sessionFile = file;
      _sessionJson = json;
    } finally {
      await temp.delete(recursive: true);
    }
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        await disable();
        return AppExitResponse.exit;
      },
    );
  }

  Future<void> _revoke() async {
    if (windowsData == null) {
      await channel.invokeMethod<void>('setSession');
      return;
    }
    _lifecycle?.dispose();
    _lifecycle = null;
    final file = _sessionFile;
    _sessionFile = null;
    if (file != null &&
        await file.exists() &&
        await file.readAsString() == _sessionJson) {
      await file.delete();
    }
    _sessionJson = null;
  }

  static const channel = MethodChannel('moneyfy/mcp');
  LocalMcpBridge? _bridge;
  StreamSubscription<dynamic>? _auth;
  bool busy = false;
  String? error;
  bool get enabled => _bridge != null;
  String? get _owner {
    if (AppDataLifecycleService.state.value.isReplacing) return null;
    if (AppDatabase.isDemo) return DemoSession.owner;
    return AppDataLifecycleService.startupChecked
        ? AuthService.currentUser?.id
        : null;
  }

  Future<void> enable(
    Future<bool> Function(Map<String, dynamic>) confirm, {
    Future<bool> Function()? allowAccess,
  }) async {
    if (busy) return;
    busy = true;
    error = null;
    notifyListeners();
    try {
      await _stop();
      final db = AppDatabase.instance;
      final owner = _owner;
      final demo = AppDatabase.isDemo;
      if (owner == null || await db.localDataOwner() != owner) {
        error = '로그인 또는 체험 시작 후 데이터가 준비되면 다시 시도하세요.';
        return;
      }
      late final LocalMcpBridge bridge;
      bool valid() =>
          identical(_bridge, bridge) &&
          identical(db, AppDatabase.instance) &&
          owner == _owner;
      void checkScope() {
        if (!valid() && !busy) unawaited(disable());
      }

      Future<bool>? access;
      bridge = LocalMcpBridge(
        db: db,
        demo: demo,
        userId: () => valid() ? owner : null,
        confirmChange: (preview) async =>
            valid() && await confirm(preview) && valid(),
        runtimeStatus: () => (
          loggedIn: !demo && valid(),
          loading: !valid(),
          syncing: !demo && SyncService.instance.isSyncing,
        ),
        sync: (user) async =>
            !demo &&
            valid() &&
            await SyncService.instance.syncNow(
              reason: 'mcp_write',
              expectedUserId: user,
            ),
        onSaved: () {
          if (valid()) {
            AppDataLifecycleService.completeReplacement(
              refreshReason: 'mcp_write',
            );
          }
        },
        authorize: demo
            ? null
            : () async {
                if (!valid()) return false;
                access ??= allowAccess?.call() ?? Future.value(false);
                final granted = await access!;
                if (!granted && valid()) unawaited(disable());
                return granted && valid();
              },
      );
      _bridge = bridge;
      final random = Random.secure();
      final token = List.generate(
        32,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      await bridge.start(token: token, port: 0);
      if (!valid()) throw StateError('계정 변경');
      await _publish(
        jsonEncode({'port': bridge.port, 'token': token, 'pid': pid}),
      );
      if (!valid()) throw StateError('계정 변경');
      _scopeCheck = checkScope;
      AppDataLifecycleService.state.addListener(checkScope);
      _auth = AuthService.authStateChanges.listen((_) {
        checkScope();
      });
    } catch (_) {
      await _stop();
      error = '연동을 시작하지 못했어요. 계정과 앱 설치 상태를 확인하세요.';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  VoidCallback? _scopeCheck;
  Future<void> _stop() async {
    final bridge = _bridge;
    _bridge = null;
    if (_scopeCheck case final callback?) {
      AppDataLifecycleService.state.removeListener(callback);
    }
    _scopeCheck = null;
    await _auth?.cancel();
    _auth = null;
    if (bridge == null) return;
    await bridge.close();
    try {
      await _revoke();
    } catch (_) {
      error = '연결은 종료했지만 만료된 설정 파일을 지우지 못했어요.';
    }
  }

  Future<void> disable() async {
    if (busy) return;
    busy = true;
    error = null;
    try {
      await _stop();
    } finally {
      busy = false;
      notifyListeners();
    }
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/auth/screens/login_page.dart';
import 'package:moneyfy/features/auth/services/app_data_lifecycle_service.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  testWidgets('login automatically replaces a previous account’s synced data', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const url = 'https://moneyfy.test';
    const currentUser = 'current-user';
    const previousUser = 'previous-user';
    const codec = StringCodec();
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final directory = Directory.systemTemp.createTempSync(
      'moneyfy_login_sync_',
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      pathProvider,
      (_) async => directory.path,
    );
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      return codec.decodeMessage(message) == 'assets/config.json'
          ? codec.encodeMessage(
              '{"SUPABASE_URL":"$url","SUPABASE_ANON_KEY":"test-key"}',
            )
          : null;
    });
    var coreRequests = 0;
    final supabase = await Supabase.initialize(
      url: url,
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path == '/functions/v1/get-sync-local-db') coreRequests++;
        final body = switch (path) {
          '/auth/v1/token' => {
            'access_token': 'e30.e30.test',
            'refresh_token': 'test-refresh-token',
            'token_type': 'bearer',
            'user': {'id': currentUser, 'email': 'test@example.com'},
          },
          '/functions/v1/get-sync-local-db' => {
            'ok': true,
            'payload_version': 4,
            'schema_mode': 'ledger_only_delta',
            'assets': [
              {'client_id': 'current-asset', 'title': '현재 계정 자산'},
            ],
          },
          '/functions/v1/get-market-news-summary' => {
            'ok': true,
            'category': 'general',
            'found': false,
          },
          '/functions/v1/get-user-company-news-summaries' => {
            'ok': true,
            'items': [],
          },
          '/functions/v1/get-portfolio-snapshots' => {
            'ok': true,
            'user_id': currentUser,
            'snapshots': [],
          },
          _ => throw StateError('Unexpected request: $path'),
        };
        return http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final db = AppDatabase.instance;
    addTearDown(() async {
      AppDataLifecycleService.resetForTesting();
      await supabase.dispose();
      await db.close();
      messenger.setMockMethodCallHandler(pathProvider, null);
      messenger.setMockMessageHandler('flutter/assets', null);
      directory.deleteSync(recursive: true);
    });
    await AuthService.initialize();
    await tester.runAsync(() async {
      await db.replaceLocalSyncData({
        'assets': [
          {'client_id': 'previous-asset', 'title': '이전 계정 자산'},
        ],
      }, ownerId: previousUser);
      await db.customStatement(
        "INSERT INTO daily_investment_reviews (review_date, status, mode, created_at, updated_at) VALUES ('2026-11-15', 'draft', 'manual', 'now', 'now')",
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push<void>(MaterialPageRoute(builder: (_) => const LoginPage())),
            child: const Text('로그인 화면 열기'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('로그인 화면 열기'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'test@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'test-password');
    final loginPage = find.byType(LoginPage);
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(AppPrimaryButton, '로그인'));
      for (
        var attempt = 0;
        attempt < 100 && loginPage.evaluate().isNotEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
        await tester.pump(const Duration(milliseconds: 20));
      }

      expect(loginPage, findsNothing);
      expect(coreRequests, 1);
      expect(await db.localDataOwner(), currentUser);
      expect((await db.select(db.assets).get()).single.title, '현재 계정 자산');
      expect(await db.select(db.dailyInvestmentReviews).get(), isEmpty);
      expect(
        await db
            .customSelect('SELECT owner FROM local_review_archives')
            .getSingle()
            .then((row) => row.read<String>('owner')),
        previousUser,
      );

      await db.assignLocalDataOwner(previousUser);
      await db.customStatement('UPDATE assets SET dirty = 1');
      expect(
        await SyncService.instance.pullRemoteCoreData(
          allowSafeAccountSwitch: true,
        ),
        isFalse,
      );
      expect(coreRequests, 1);
      expect(await db.localDataOwner(), previousUser);
      expect(await db.hasPendingSyncChanges(), isTrue);
    });
  });
}

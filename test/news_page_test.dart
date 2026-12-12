import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moneyfy/features/analysis/screens/news_page.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';

import 'package:moneyfy/features/auth/services/app_data_lifecycle_service.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  testWidgets(
    'news loads on demand, filters holdings and retries only failed reports',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const url = 'https://moneyfy.test';
      const currentUser = 'current-user';

      const codec = StringCodec();
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final directory = Directory.systemTemp.createTempSync('moneyfy_news_');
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
      var failMarket = true;
      final requests = <String>[];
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
          requests.add(path);

          final body = switch (path) {
            '/auth/v1/token' => {
              'access_token': 'e30.e30.test',
              'refresh_token': 'test-refresh-token',
              'token_type': 'bearer',
              'user': {'id': currentUser, 'email': 'test@example.com'},
            },
            '/functions/v1/get-market-news-summary' => {
              'ok': !failMarket,
              'found': true,
              'news_count': 3,
              'summary': {'market_summary': '시장 요약 본문'},
            },
            '/functions/v1/get-user-company-news-summaries' => {
              'ok': true,
              'items': [
                for (final symbol in ['AAA', 'BBB', 'HIDDEN', 'SOLD', 'OTHER'])
                  {
                    'symbol': symbol,
                    'asset_type': '주식',
                    'found': true,
                    'news_count': 1,
                    'summary_date': '2026-12-12',
                    'summary': {'company_summary': '소식 $symbol'},
                  },
              ],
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

      Future<void> waitFor(String text) async {
        for (var i = 0; i < 100 && find.text(text).evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
          await tester.pump(const Duration(milliseconds: 30));
        }
        expect(find.text(text), findsWidgets);
      }

      await tester.runAsync(() async {
        await AuthService.signIn(
          email: 'test@example.com',
          password: 'test-password',
        );
        await db.assignLocalDataOwner(currentUser);
        final id = await db.createAsset(
          assetType: '주식',
          title: '주식',
          alias: '주식',
          hidden: false,
          currencyCode: 'KRW',
          value: '0',
          change: '0',
          icon: Icons.wallet,
          quantityLabel: '',
          quantityValue: '',
          averageLabel: '',
          averageValue: '',
          note: '',
        );
        for (final symbol in ['AAA', 'BBB', 'HIDDEN', 'SOLD']) {
          final holdingId = await db.createHolding(
            assetId: id,
            currencyCode: 'KRW',
            exchangeCode: '',
            name: symbol,
            symbol: symbol,
            quantity: symbol == 'SOLD' ? 0 : 1,
            averagePrice: 10,
            currentPrice: 10,
            note: '',
          );
          if (symbol == 'HIDDEN') await db.updateHoldingHidden(holdingId, true);
        }
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: const Scaffold(
              body: Column(
                children: [
                  NewsEntry(),
                  NewsEntry(symbol: 'AAA'),
                ],
              ),
            ),
          ),
        );
        expect(requests.where((p) => p.contains('news')), isEmpty);
        await tester.tap(find.text('뉴스'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await waitFor('소식 AAA');
        expect(find.text('소식 BBB'), findsOneWidget);
        for (final s in ['HIDDEN', 'SOLD', 'OTHER']) {
          expect(find.text('소식 $s'), findsNothing);
        }
        await waitFor('다시 시도');
        failMarket = false;
        await tester.tap(find.text('다시 시도'));
        await waitFor('시장 요약 본문');
        expect(requests.where((p) => p.contains('company-news')), hasLength(1));
        await tester.tap(find.byTooltip('뒤로'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('종목 뉴스'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await waitFor('소식 AAA');
        expect(find.text('소식 BBB'), findsNothing);
        expect(requests.where((p) => p.contains('market-news')), hasLength(2));
        AppDataLifecycleService.beginReplacement(message: '사용자 변경');
        await tester.pump();
        expect(find.text('소식 AAA'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );
}

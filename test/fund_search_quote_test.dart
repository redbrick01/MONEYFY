import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/forms/market_search_field.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/screens/asset_detail_page.dart';
import 'package:moneyfy/features/portfolio/screens/forms/holding_form_page.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';
import 'package:moneyfy/features/portfolio/services/market_instrument_search.dart';
import 'package:moneyfy/features/transactions/screens/forms/transaction_form_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  testWidgets(
    'market quotes support off-hours stock valuations and fund search',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const url = 'https://moneyfy.test';
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final directory = Directory.systemTemp.createTempSync(
        'fund_search_quote_',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        const codec = StringCodec();
        return switch (codec.decodeMessage(message)) {
          'assets/config.json' => codec.encodeMessage(
            '{"SUPABASE_URL":"$url","SUPABASE_ANON_KEY":"test-key"}',
          ),
          'assets/market_catalog.json' => codec.encodeMessage(
            '[["KOSPI","069500","KODEX 200","","펀드"]]',
          ),
          _ => null,
        };
      });
      final db = AppDatabase.instance;
      addTearDown(() async {
        await db.close();
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMessageHandler('flutter/assets', null);
        directory.deleteSync(recursive: true);
      });

      await tester.runAsync(() async {
        var measureRecovery = false;
        var closeRequests = 0;
        final syncedPrices = <num>[];
        final supabase = await Supabase.initialize(
          url: url,
          anonKey: 'test-key',
          authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage(),
          ),
          httpClient: MockClient((request) async {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            if (request.url.path == '/functions/v1/sync-local-db') {
              for (final row in (body['holdings'] as List).whereType<Map>()) {
                syncedPrices.add(row['current_price'] as num);
              }
              return http.Response(
                jsonEncode({
                  'ok': true,
                  'accepted_client_ids': {
                    for (final entry in body.entries)
                      if (entry.value is List)
                        entry.key: (entry.value as List)
                            .whereType<Map>()
                            .map(
                              (row) =>
                                  row[entry.key == 'snapshot_notes'
                                      ? 'snapshot_date'
                                      : 'client_id'],
                            )
                            .toList(),
                  },
                }),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            expect(request.url.path, '/functions/v1/update-holding-prices');
            final mode = body['mode'];
            if (measureRecovery && mode == 'stock_details') {
              await Future<void>.delayed(const Duration(milliseconds: 300));
            }
            if (mode == 'stock_details' && body['symbols'] is List) {
              return http.Response(jsonEncode({
                'ok': true,
                'quotes': {
                  for (final code in body['symbols'] as List)
                    if (code == '222222' || code == '333333')
                      code: {'stck_prpr': '2000'},
                },
              }), 200, headers: {'content-type': 'application/json'});
            }
            if (mode == 'daily_closes') closeRequests++;
            final payload = switch ((mode, body['symbol'])) {
              ('fund_nav', '069500') => {
                'ok': true,
                'output': {'stck_prpr': '105', 'nav': '100'},
              },
              ('stock_details', '005930') => {
                'ok': true,
                'output': {'stck_prpr': '0', 'stck_prdy_clpr': '950'},
              },
              ('stock_details', '222222' || '333333') => {
                'ok': true, 'output': {'stck_prpr': '2000'},
              },
              ('stock_details', '000660') => {'ok': true, 'output': {}},
              ('daily_closes', '005930') => {
                'ok': true,
                'output2': [
                  {'stck_bsop_date': body['through'], 'stck_clpr': '1100'},
                  {'stck_bsop_date': body['from'], 'stck_clpr': '0'},
                ],
              },
              ('daily_closes', '000660') => {'ok': true, 'output2': []},
              _ => throw StateError('Unexpected market request: $body'),
            };
            return http.Response(
              jsonEncode(payload),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        addTearDown(supabase.dispose);
        await AuthService.initialize();
        await supabase.client.auth.recoverSession(
          '{"access_token":"e30.e30.test","token_type":"bearer",'
          '"user":{"id":"fund-search-user"}}',
        );
        await db.assignLocalDataOwner('fund-search-user');

        HoldingItem stock(String symbol, double storedPrice) => HoldingItem(
          id: 1,
          name: '테스트 주식',
          symbol: symbol,
          assetType: '주식',
          quantity: 1,
          averagePrice: 0,
          currentPrice: storedPrice,
          note: '',
          transactions: const [],
        );
        final market = MarketDataService.instance;
        final retained = await market.fetchSnapshot(stock('005930', 1000));
        expect(retained.currentPriceValue, 1000);
        expect(retained.isFallback, isTrue);
        expect(closeRequests, 0);
        final close = await market.fetchSnapshot(stock('005930', 0));
        expect(close.currentPriceValue, 1100);
        expect(close.isFallback, isTrue);
        final unavailable = await market.fetchSnapshot(stock('000660', 0));
        expect(unavailable.currentPrice, '-');
        expect(unavailable.hasPrice, isFalse);
        expect(closeRequests, 2);
        final result = await verifyMarketSymbol(
          primaryAssetType: '주식',
          searchableAssetTypes: const {'주식'},
          query: '005930',
          localResults: const [],
        );
        expect(result?.currentPrice, 1100);

        final stockAssetId = await db.createAsset(
          assetType: '주식',
          title: '주식 계좌',
          alias: '',
          hidden: false,
          currencyCode: 'KRW',
          value: '',
          change: '',
          icon: Icons.wallet,
          quantityLabel: '',
          quantityValue: '',
          averageLabel: '',
          averageValue: '',
          note: '',
        );
        final samsungId = await db.createHolding(
          assetId: stockAssetId,
          currencyCode: 'KRW',
          exchangeCode: '',
          name: '삼성전자',
          symbol: '005930',
          quantity: 10,
          averagePrice: 1000,
          currentPrice: 0,
          note: '',
        );
        for (final symbol in ['222222', '333333']) {
          await db.createHolding(
            assetId: stockAssetId, currencyCode: 'KRW', exchangeCode: '',
            name: symbol, symbol: symbol, quantity: 1, averagePrice: 1000,
            currentPrice: 0, note: '',
          );
        }
        final stockRow = find.byKey(ValueKey('holding-slide-$samsungId'));
        final valuation = find.descendant(
          of: stockRow,
          matching: find.text('₩11,000'),
        );
        measureRecovery = true;
        final watch = Stopwatch()..start();
        int? firstScreen, firstPrice;
        var sawProvisional = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: AssetDetailPage(assetId: stockAssetId),
          ),
        );
        final otherPrices = find.text('₩2,000');
        while (watch.elapsedMilliseconds < 6000) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
          if (stockRow.evaluate().isNotEmpty) firstScreen ??= watch.elapsedMilliseconds;
          sawProvisional |= find.textContaining('잠정 평가액').evaluate().isNotEmpty;
          final recovered = otherPrices.evaluate().length + valuation.evaluate().length;
          if (recovered > 0) firstPrice ??= watch.elapsedMilliseconds;
          if (recovered >= 3) break;
        }
        final complete = watch.elapsedMilliseconds;
        debugPrint('asset recovery ms: first=$firstScreen price=$firstPrice complete=$complete');
        expect(sawProvisional, isTrue);
        expect(firstScreen!, lessThan(firstPrice!));
        expect(firstPrice, lessThan(complete));
        expect(find.textContaining('잠정 평가액'), findsNothing);
        expect(otherPrices, findsNWidgets(2));
        measureRecovery = false;
        expect(valuation, findsOneWidget);
        final savedQuote = (await db.fetchHoldingById(samsungId))!;
        expect(savedQuote.currentPrice, 1100);
        expect(savedQuote.marketUpdatedAt, isNull);
        expect(syncedPrices, contains(1100));
        expect(
          find.descendant(of: stockRow, matching: find.text('₩0')),
          findsNothing,
        );
        await tester.pumpWidget(const SizedBox.shrink());

        final assetId = await db.createAsset(
          assetType: '펀드',
          title: '펀드 계좌',
          alias: '',
          hidden: false,
          currencyCode: 'KRW',
          value: '',
          change: '',
          icon: Icons.wallet,
          quantityLabel: '',
          quantityValue: '',
          averageLabel: '',
          averageValue: '',
          note: '',
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: HoldingFormPage(assetId: assetId),
          ),
        );
        final searchField = find.widgetWithText(TextField, '종목명 또는 티커');
        for (var i = 0; i < 100 && searchField.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
        await tester.ensureVisible(searchField);
        await tester.tap(searchField);
        await tester.pumpAndSettle();
        await tester.enterText(searchField, '069500');
        await tester.pump(const Duration(milliseconds: 350));
        final price = find.text('₩105');
        for (var i = 0; i < 100 && price.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(find.text('KODEX 200'), findsOneWidget);
        expect(price, findsOneWidget);
        expect(find.text('시세 미제공'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());

        await db.createCashAccount(
          assetId: assetId,
          currencyCode: 'KRW',
          name: '원화',
          note: '',
          balance: 10000,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => TransactionFormPage(
                      assetId: assetId,
                      holdingId: null,
                      assetBuyMode: true,
                    ),
                  ),
                ),
                child: const Text('매수 열기'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('매수 열기'));
        await tester.pumpAndSettle();
        tester
            .widget<MarketSearchField<MarketSearchResult>>(
              find.byType(MarketSearchField<MarketSearchResult>),
            )
            .onSelected(
              const MarketSearchResult(
                name: '삼성전자',
                symbol: '005930',
                assetType: '주식',
                currencyCode: 'KRW',
                exchangeCode: '',
                currentPrice: 0,
                sourceLabel: '종목 목록',
              ),
            );
        Finder field(String label) => find.descendant(
          of: find.widgetWithText(MoneyfyFormField, label),
          matching: find.byType(TextField),
        );
        final priceField = field('매수 단가');
        for (var i = 0; i < 100; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
          if (priceField.evaluate().isNotEmpty &&
              tester.widget<TextField>(priceField).controller?.text ==
                  '1,100') {
            break;
          }
        }
        expect(tester.widget<TextField>(priceField).controller?.text, '1,100');
        await tester.ensureVisible(priceField);
        await tester.enterText(priceField, '1000');
        final quantityField = field('매수 수량');
        await tester.ensureVisible(quantityField);
        await tester.enterText(quantityField, '1');
        await tester.tap(find.widgetWithText(AppPrimaryButton, '매수 기록 저장'));
        final buyForm = find.byType(TransactionFormPage);
        for (var i = 0; i < 100 && buyForm.evaluate().isNotEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(buyForm, findsNothing);
        final bought = (await db.fetchAssetById(
          assetId,
        ))!.holdings.singleWhere((holding) => holding.symbol == '005930');
        expect(bought.currentPrice, 1100);
        expect(bought.averagePrice, 1000);
      });
    },
  );
}

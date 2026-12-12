import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/forms/market_search_field.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/portfolio/screens/asset_detail_page.dart';
import 'package:moneyfy/features/portfolio/screens/holding_detail_page.dart';
import 'package:moneyfy/features/portfolio/services/market_instrument_search.dart';
import 'package:moneyfy/features/portfolio/widgets/portfolio_instrument_search.dart';
import 'package:moneyfy/features/transactions/screens/forms/cash_transaction_form_page.dart';
import 'package:moneyfy/features/transactions/screens/forms/transaction_form_page.dart';

void main() {
  testWidgets(
    'funded investment groups support instrument search before the first buy',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final directory = Directory.systemTemp.createTempSync(
        'moneyfy_coin_search_',
      );
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final path = const StringCodec().decodeMessage(message);
        if (path == 'assets/config.json') {
          return const StringCodec().encodeMessage('{}');
        }
        if (path == 'assets/market_catalog.json') {
          return ByteData.sublistView(File(path!).readAsBytesSync());
        }
        return null;
      });
      final db = AppDatabase.instance;
      addTearDown(() async {
        await db.close();
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMessageHandler('flutter/assets', null);
        directory.deleteSync(recursive: true);
      });
      Future<void> pumpUntilVisible(Finder finder) async {
        for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(finder, findsOneWidget);
      }

      Finder formField(String label) => find.descendant(
        of: find.widgetWithText(MoneyfyFormField, label),
        matching: find.byType(TextField),
      );

      for (final (assetType, symbol) in [
        ('주식', '005930'),
        ('코인', 'BTC'),
        ('펀드', '005930'),
      ]) {
        final assetId = (await tester.runAsync(() {
          return db.createAsset(
            assetType: assetType,
            title: '테스트 계좌',
            alias: '',
            hidden: false,
            currencyCode: 'KRW',
            value: '0',
            change: '',
            icon: Icons.wallet,
            quantityLabel: '',
            quantityValue: '',
            averageLabel: '',
            averageValue: '',
            note: '',
          );
        }))!;

        await tester.runAsync(() async {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light,
              home: AssetDetailPage(assetId: assetId),
            ),
          );
          await pumpUntilVisible(find.text('종목 검색'));
        });
        final searchField = find.byType(MarketSearchField<MarketSearchResult>);
        expect(searchField.hitTestable(), findsOneWidget);
        expect(find.text('등록된 현금 계좌가 없어요'), findsOneWidget);
        expect(find.text('+ 버튼을 눌러 현금 계좌를 추가하세요.'), findsOneWidget);
        expect(find.text('현금 계좌 추가'), findsNothing);
        final addCashAccount = find.byTooltip('현금 계좌 추가');
        await tester.ensureVisible(addCashAccount);
        await tester.tap(addCashAccount);
        await tester.pumpAndSettle();
        await tester.enterText(formField('이름'), '원화');
        await tester.enterText(
          formField('초기 잔고'),
          assetType == '주식' ? '0' : '1000',
        );
        final cashAccount = find.descendant(
          of: find.byType(AssetDetailPage),
          matching: find.text('원화'),
        );
        await tester.runAsync(() async {
          await tester.tap(find.text('저장'));
          await pumpUntilVisible(cashAccount);
        });
        await tester.pumpAndSettle();
        if (assetType == '주식') {
          await tester.ensureVisible(cashAccount);
          await tester.runAsync(() async {
            await tester.tap(cashAccount);
            await pumpUntilVisible(find.text('거래 내역'));
          });
          await tester.pumpAndSettle();
          final addTransaction = find.widgetWithText(TextButton, '추가');
          await tester.ensureVisible(addTransaction);
          await tester.tap(addTransaction);
          await tester.pumpAndSettle();
          final amount = formField('입금 금액');
          await tester.scrollUntilVisible(
            amount,
            150,
            scrollable: find
                .descendant(
                  of: find.byType(CashTransactionFormPage),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.enterText(amount, '1000');
          await tester.runAsync(() async {
            await tester.tap(find.text('저장'));
            await pumpUntilVisible(find.text('거래 내역'));
          });
          final savedCashAccount = (await tester.runAsync(
            () => db.fetchAssetById(assetId),
          ))!.holdings.single;
          expect(savedCashAccount.quantity, 1000);
          expect(
            savedCashAccount.transactions.single.name,
            savedCashAccount.name,
          );
          await tester.runAsync(() async {
            final back = find.byIcon(Icons.arrow_back_rounded);
            await tester.ensureVisible(back);
            await tester.tap(back);
            await pumpUntilVisible(searchField.hitTestable());
          });
          await tester.pumpAndSettle();
        }
        expect(searchField.hitTestable(), findsOneWidget);
        expect(find.text('종목 검색'), findsOneWidget);
        expect(find.text('등록된 보유 종목이 없어요'), findsOneWidget);
        expect(find.text('종목을 검색하고 매수하세요.'), findsOneWidget);
        expect(find.text('종목 매수'), findsNothing);
        expect(find.text('현금 계좌'), findsOneWidget);
        final search = tester.widget<MarketSearchField<MarketSearchResult>>(
          searchField,
        );
        final results = (await tester.runAsync(
          () async => search.localSearch(symbol),
        ))!;
        expect(results.any((result) => result.symbol == symbol), isTrue);
        final instrument = results.firstWhere(
          (result) => result.symbol == symbol,
        );
        if (assetType == '펀드') {
          expect(instrument.assetType, '주식');
          final funds = (await tester.runAsync(
            () async => search.localSearch('KODEX 200'),
          ))!;
          expect(funds.any((result) => result.assetType == '펀드'), isTrue);
        }
        search.onSelected(instrument);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();

        final details = find.byType(HoldingDetailPage);
        expect(
          tester.widget<HoldingDetailPage>(details).preferredAssetId,
          assetId,
        );
        final detailSearch = find.descendant(
          of: details,
          matching: find.byType(PortfolioInstrumentSearch),
        );
        if (assetType == '코인') {
          expect(
            tester.widget<PortfolioInstrumentSearch>(detailSearch).assetType,
            assetType,
          );
        } else {
          expect(find.text('매수'), findsOneWidget);
        }
        if (assetType == '펀드') {
          final buy = find.text('매수');
          final tradeForm = find.byType(TransactionFormPage);
          final accountTitle = find.text('테스트 계좌 · ${instrument.name}');
          await tester.ensureVisible(buy);
          await tester.runAsync(() async {
            await tester.tap(buy);
            await pumpUntilVisible(accountTitle);
          });
          await tester.pumpAndSettle();
          expect(
            tester.widget<TransactionFormPage>(tradeForm).assetId,
            assetId,
          );
          expect(accountTitle, findsOneWidget);
          expect(find.text('거래할 자산군'), findsNothing);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    },
  );
}

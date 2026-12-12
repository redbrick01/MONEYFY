import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/forms/market_search_field.dart';
import 'package:moneyfy/components/icons/app_icon_button.dart';
import 'package:moneyfy/components/panels/app_inner_panel.dart';
import 'package:moneyfy/components/separators/app_divider.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/features/portfolio/screens/asset_detail_page.dart';
import 'package:moneyfy/features/portfolio/services/market_instrument_search.dart';
import 'package:moneyfy/features/transactions/screens/forms/transaction_form_page.dart';

void main() {
  testWidgets(
    'first-buy guide starts with a deposit into an automatically created account',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'moneyfy_stock_detail_',
      );
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
      final db = AppDatabase.instance;
      addTearDown(() async {
        await db.close();
        messenger.setMockMethodCallHandler(channel, null);
        directory.deleteSync(recursive: true);
        await tester.binding.setSurfaceSize(null);
      });

      await tester.binding.setSurfaceSize(const Size(800, 1200));
      final search = find.text('종목 검색');
      final holdings = find.text('보유 정보');
      final buy = find.widgetWithText(AppPrimaryButton, '종목 매수');

      await tester.runAsync(() async {
        final assetId = await db.createAsset(
          assetType: '주식',
          title: '증권 계좌',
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
          defaultCashCurrencies: const {'KRW', 'USD'},
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: AssetDetailPage(assetId: assetId),
          ),
        );
        for (var i = 0; i < 100 && search.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });

      expect(search, findsOneWidget);
      expect(holdings, findsOneWidget);
      final hero = find.widgetWithText(AppInnerPanel, '평가 손익');
      final toggle = find.descendant(
        of: hero,
        matching: find.byType(AppExpandIconButton),
      );
      final divider = find.descendant(
        of: hero,
        matching: find.byType(AppDivider),
      );
      expect(tester.widget<AppExpandIconButton>(toggle).expanded, isFalse);
      expect(
        tester.getCenter(toggle).dx,
        closeTo(tester.getCenter(hero).dx, 1),
      );
      expect(tester.getTopLeft(toggle).dy, tester.getBottomLeft(divider).dy);
      expect(
        tester.getBottomLeft(hero).dy - tester.getBottomLeft(toggle).dy,
        inInclusiveRange(4, 6),
      );
      expect(find.text('전일 대비 증감'), findsNothing);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<AppExpandIconButton>(toggle).expanded, isTrue);
      expect(find.text('전월 대비 증감'), findsOneWidget);
      expect(find.text('전일 대비 증감'), findsOneWidget);

      await tester.fling(hero, const Offset(0, -60), 500);
      await tester.pumpAndSettle();
      expect(tester.widget<AppExpandIconButton>(toggle).expanded, isFalse);
      expect(find.text('전일 대비 증감'), findsNothing);

      final sortButton = find.byTooltip('정렬');
      final addButton = find.byTooltip('종목 추가');
      for (final width in [430.0, 390.0, 360.0]) {
        await tester.binding.setSurfaceSize(Size(width, 800));
        await tester.pumpAndSettle();
        await tester.ensureVisible(sortButton);
        expect(find.text('정렬'), findsNothing);
        for (final (button, glyph) in [
          (sortButton, VisualSpec.icon.sort),
          (addButton, VisualSpec.icon.add),
        ]) {
          final icon = find.descendant(
            of: button,
            matching: find.byIcon(glyph),
          );
          expect(tester.widget<Icon>(icon).size, VisualSpec.icon.sizeSmall);
          expect(
            tester.getSize(button).shortestSide,
            greaterThanOrEqualTo(VisualSpec.icon.minTapTarget),
          );
        }
        expect(tester.getCenter(sortButton).dy, tester.getCenter(addButton).dy);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(sortButton);
      await tester.pumpAndSettle();
      expect(find.text('수익률 높은순'), findsOneWidget);
      await tester.tap(find.text('수익률 높은순'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      await tester.pumpAndSettle();

      expect(buy, findsNothing);
      expect(find.text('등록된 현금 계좌가 없어요'), findsNothing);
      expect(find.widgetWithText(AppPrimaryButton, '현금 계좌 추가'), findsNothing);
      expect(find.text('첫 매수 가이드'), findsOneWidget);
      expect(find.text('현금 계좌 만들기'), findsNothing);
      expect(find.text('달러 입금 기록하기'), findsOneWidget);

      Finder field(String label) => find.descendant(
        of: find.widgetWithText(MoneyfyFormField, label),
        matching: find.byType(TextField),
      );
      final deposit = find.widgetWithText(AppPrimaryButton, '원화 입금 기록하기');
      expect(find.text('매수할 돈 준비하기'), findsOneWidget);
      await tester.ensureVisible(deposit);
      final depositForm = find.widgetWithText(AppBar, '입금 추가');
      await tester.runAsync(() async {
        await tester.tap(deposit);
        for (var i = 0; i < 100 && depositForm.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 20));
        }
      });
      expect(depositForm, findsOneWidget);
      await tester.pumpAndSettle();
      await tester.ensureVisible(field('입금 금액'));
      await tester.enterText(field('입금 금액'), '10000');

      final chooseInstrument = find.widgetWithText(
        AppPrimaryButton,
        '매수 종목 선택',
      );
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(AppPrimaryButton, '저장'));
        for (var i = 0; i < 100 && chooseInstrument.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 20));
        }
      });

      expect(search, findsOneWidget);
      expect(holdings, findsOneWidget);
      expect(buy, findsNothing);
      expect(find.text('첫 매수 기록하기'), findsOneWidget);
      expect(deposit, findsNothing);
      await tester.ensureVisible(chooseInstrument);
      await tester.tap(chooseInstrument);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '종목 매수'), findsOneWidget);

      final buyForm = find.byType(TransactionFormPage);
      final marketSearch = tester.widget<MarketSearchField<MarketSearchResult>>(
        find.descendant(
          of: buyForm,
          matching: find.byType(MarketSearchField<MarketSearchResult>),
        ),
      );
      marketSearch.onSelected(
        const MarketSearchResult(
          name: '삼성전자',
          symbol: '005930',
          assetType: '주식',
          currencyCode: 'KRW',
          exchangeCode: '',
          currentPrice: 1000,
          sourceLabel: '테스트',
        ),
      );
      await tester.pumpAndSettle();
      for (final (label, value) in [('매수 단가', '1000'), ('매수 수량', '1')]) {
        await tester.ensureVisible(field(label));
        await tester.enterText(field(label), value);
      }
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(AppPrimaryButton, '매수 기록 저장'));
        for (
          var i = 0;
          i < 100 &&
              (buyForm.evaluate().isNotEmpty ||
                  find.text('삼성전자').evaluate().isEmpty);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 20));
        }
      });
      expect(buyForm, findsNothing);
      expect(find.text('삼성전자'), findsOneWidget);
      expect(find.text('첫 매수 가이드'), findsNothing);
    },
  );
}

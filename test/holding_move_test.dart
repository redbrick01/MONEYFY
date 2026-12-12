import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/panels/app_sheet_surface.dart';
import 'package:moneyfy/components/rows/transaction_history_row.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/portfolio/screens/holding_detail_page.dart';
import 'package:moneyfy/features/transactions/screens/transactions_page.dart';

void main() {
  testWidgets('moves whole and partial holdings while preserving history', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('moneyfy_move_');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      pathProvider,
      (_) async => directory.path,
    );
    final db = AppDatabase.instance;
    addTearDown(() async {
      await db.close();
      messenger.setMockMethodCallHandler(pathProvider, null);
      directory.deleteSync(recursive: true);
    });

    Future<int> createGroup(String title, {String type = '주식'}) =>
        db.createAsset(
          assetType: type,
          title: title,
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

    Future<int> createHolding(int assetId) => db.createHolding(
      assetId: assetId,
      currencyCode: 'KRW',
      exchangeCode: '',
      name: '테스트 종목',
      symbol: '',
      quantity: 0,
      averagePrice: 0,
      currentPrice: 150,
      note: '보유 메모',
    );

    await tester.runAsync(() async {
      final source = await createGroup('미국주식');
      final destination = await createGroup('장기투자', type: '기타');
      final duplicate = await createGroup('중복 보유');
      await createGroup('디지털자산', type: '코인');
      final cashGroup = await createGroup('현금 전용', type: '현금');
      final holdingId = await createHolding(source);
      await createHolding(duplicate);
      final cashId = await db.createCashAccount(
        assetId: source,
        currencyCode: 'KRW',
        name: '결제 계좌',
        note: '',
        balance: 1000,
      );
      final today = DateTime.now().toIso8601String().substring(0, 10);
      for (final (type, amount, quantity) in [
        ('매수', '100', '5'),
        ('매도', '150', '1'),
        ('배당', '20', ''),
      ]) {
        await db.createTransaction(
          assetId: source,
          holdingId: holdingId,
          date: today,
          type: type,
          name: '테스트 종목',
          amount: amount,
          quantity: quantity,
          incomeCashAccountId: type == '배당' ? cashId.abs() : null,
        );
      }

      final before = (await db.fetchHoldingById(holdingId))!;
      final beforeCash = (await db.fetchHoldingById(cashId))!.quantity;
      for (final invalid in [source, duplicate, cashGroup]) {
        await expectLater(
          db.moveHolding(
            holdingId: holdingId,
            sourceAssetId: source,
            destinationAssetId: invalid,
          ),
          throwsStateError,
        );
      }
      expect((await db.fetchHoldingById(holdingId))!.assetId, source);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HoldingDetailPage(holdingId: holdingId),
        ),
      );
      final menu = find.byTooltip('종목 메뉴');
      Future<void> waitFor(Finder finder) async {
        for (
          var attempt = 0;
          attempt < 40 && finder.evaluate().isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await tester.pump();
        }
        expect(finder, findsOneWidget);
      }

      final moveButton = find.widgetWithText(AppSecondaryButton, '이동');
      final dividendButton = find.widgetWithText(AppSecondaryButton, '배당');
      final confirmMove = find.widgetWithText(AppPrimaryButton, '이동 기록 저장');
      final quantityField = find.descendant(
        of: find.widgetWithText(MoneyfyFormField, '이동 수량'),
        matching: find.byType(TextField),
      );
      Future<void> openDestinations() async {
        final picker = find.text('자산군 선택');
        await waitFor(picker);
        await tester.pumpAndSettle();
        expect(find.byType(MoneyfyFormScaffold), findsOneWidget);
        expect(tester.widget<AppPrimaryButton>(confirmMove).onPressed, isNull);
        await tester.tap(picker);
        await tester.pumpAndSettle();
      }

      Future<void> selectDestination(String title) async {
        final option = find.text(title);
        await tester.scrollUntilVisible(
          option,
          100,
          scrollable: find.descendant(
            of: find.byType(AppSheetSurface),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.tap(option);
        await tester.pumpAndSettle();
      }

      await waitFor(moveButton);
      expect(
        tester.getCenter(moveButton).dy,
        tester.getCenter(dividendButton).dy,
      );
      expect(
        tester.getCenter(moveButton).dx,
        greaterThan(tester.getCenter(dividendButton).dx),
      );
      await tester.ensureVisible(moveButton);
      await tester.tap(moveButton);
      await openDestinations();
      final options = tester
          .widget<MoneyfySelectionField<int>>(
            find.byType(MoneyfySelectionField<int>),
          )
          .options
          .map((option) => option.title);
      expect(options, contains('디지털자산'));
      expect(options, isNot(contains('현금 전용')));
      await selectDestination('장기투자');
      final flow = find.byType(MoneyfyFlowRow);
      final arrow = find.descendant(
        of: flow,
        matching: find.byIcon(Icons.arrow_forward_rounded),
      );
      final sourceTitle = find.descendant(
        of: flow,
        matching: find.byWidgetPredicate(
          (widget) => widget is MoneyfyAssetTitle && widget.assetName == '미국주식',
        ),
      );
      final destinationTitle = find.descendant(
        of: flow,
        matching: find.text('장기투자'),
      );
      expect(
        tester.getCenter(sourceTitle).dx,
        lessThan(tester.getCenter(arrow).dx),
      );
      expect(
        tester.getCenter(destinationTitle).dx,
        greaterThan(tester.getCenter(arrow).dx),
      );
      await tester.tap(confirmMove);

      final history = find.byWidgetPredicate(
        (widget) => widget is TransactionHistoryRow && widget.typeLabel == '이동',
      );
      await waitFor(history);
      final historyRow = tester.widget<TransactionHistoryRow>(history);
      expect(historyRow.description, '미국주식 → 장기투자');
      expect(historyRow.onEdit, isNull);
      expect(historyRow.onDelete, isNull);

      final moved = (await db.fetchHoldingById(holdingId))!;
      expect(moved.clientId, before.clientId);
      expect(moved.assetId, destination);
      expect(moved.assetType, '주식');
      expect(
        (await db.fetchHoldingsForMarketRefresh(
          clientId: moved.clientId,
        )).single.assetType,
        '주식',
      );
      expect(moved.quantity, before.quantity);
      expect(moved.averagePrice, before.averagePrice);
      expect(moved.note, before.note);
      expect((await db.fetchHoldingById(cashId))!.quantity, beforeCash);
      final originalTransactions = moved.transactions.where(
        (item) => !item.isHoldingMove,
      );
      expect(
        originalTransactions.map((item) => item.ledgerEventId),
        before.transactions.map((item) => item.ledgerEventId),
      );
      expect(
        originalTransactions.map((item) => item.type),
        containsAll(['매수', '매도', '배당']),
      );
      expect(
        originalTransactions.every((item) => item.assetId == source),
        isTrue,
      );
      final move = moved.transactions.singleWhere((item) => item.isHoldingMove);
      await db.deleteLedgerTransactionItem(move);
      expect(
        (await db.fetchHoldingById(
          holdingId,
        ))!.transactions.any((item) => item.isHoldingMove),
        isTrue,
      );

      final sellButton = find.widgetWithText(AppSecondaryButton, '매도');
      await tester.ensureVisible(sellButton);
      await tester.tap(sellButton);
      final sellableQuantity = find.text('매도 가능 수량 4');
      await waitFor(sellableQuantity);
      Navigator.of(tester.element(sellableQuantity)).pop();
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.light, home: const TransactionsPage()),
      );
      await waitFor(history);
      expect(
        tester.widget<TransactionHistoryRow>(history).description,
        '테스트 종목 · 미국주식 → 장기투자',
      );

      final sourceHistory = await db.fetchAssetHistory(source);
      expect(
        sourceHistory.map((item) => item.type),
        containsAll(['매수', '매도', '배당']),
      );
      await expectLater(db.deleteAssetItem(source), throwsStateError);
      // A legacy device could already have deleted the source before this rule.
      await db.customStatement(
        'UPDATE assets SET deleted_at = ?, dirty = 1 WHERE id = ?',
        [DateTime.now().toIso8601String(), source],
      );
      final afterDeletion = (await db.fetchHoldingById(holdingId))!;
      expect(
        afterDeletion.transactions.map((item) => item.type),
        containsAll(['매수', '매도', '배당', '이동']),
      );
      expect(
        afterDeletion.transactions
            .where((item) => !item.isHoldingMove)
            .every((item) => item.assetTitle == '미국주식'),
        isTrue,
      );

      final payload = await db.buildDirtySyncPayload();
      final assetRows = (payload['assets'] as List)
          .cast<Map<String, Object?>>();
      await db.replaceLocalSyncData({
        ...payload,
        'assets': assetRows.where((row) => row['deleted_at'] == null).toList(),
        'historical_assets': assetRows
            .where((row) => row['deleted_at'] != null)
            .toList(),
        'cash_accounts': (payload['cash_accounts'] as List)
            .cast<Map<String, Object?>>()
            .where((row) => row['deleted_at'] == null)
            .toList(),
      });
      final restoredHolding = (await db.fetchHoldingByClientId(
        moved.clientId!,
      ))!;
      expect(restoredHolding.assetTitle, '장기투자');
      expect(restoredHolding.assetType, '주식');
      expect(
        (await db.fetchAssets()).map((asset) => asset.title),
        isNot(contains('미국주식')),
      );
      expect(
        restoredHolding.transactions
            .where((item) => !item.isHoldingMove)
            .map((item) => item.assetTitle),
        everyElement('미국주식'),
      );

      final partialSource = await createGroup('분할 출발');
      final partialDestination = await createGroup('분할 도착', type: '코인');
      final usdCash = await db.createCashAccount(
        assetId: partialSource,
        currencyCode: 'USD',
        name: '달러 예수금',
        note: '',
        balance: 1000,
      );
      final usdHolding = await db.createHolding(
        assetId: partialSource,
        currencyCode: 'USD',
        exchangeCode: '',
        name: '달러 종목',
        symbol: '',
        quantity: 0,
        averagePrice: 0,
        currentPrice: 40,
        note: '',
      );
      for (final (units, price, fx) in [
        ('4', '20', 1300.0),
        ('6', '40', 1400.0),
      ]) {
        await db.createTransaction(
          assetId: partialSource,
          holdingId: usdHolding,
          date: today,
          type: '매수',
          name: '달러 종목',
          amount: price,
          quantity: units,
          tradeFxRate: fx,
        );
      }
      final unsplit = (await db.fetchHoldingById(usdHolding))!;
      final usdBalance = (await db.fetchHoldingById(usdCash))!.quantity;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HoldingDetailPage(
            key: ValueKey(usdHolding),
            holdingId: usdHolding,
          ),
        ),
      );
      await waitFor(menu);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('자산군 이동'));
      await openDestinations();
      await selectDestination('분할 도착');
      expect(tester.widget<TextField>(quantityField).controller!.text, '10');
      await tester.enterText(quantityField, '10.01');
      await tester.pumpAndSettle();
      expect(find.text('보유 수량 이하로 입력해 주세요.'), findsOneWidget);
      expect(tester.widget<AppPrimaryButton>(confirmMove).onPressed, isNull);
      await tester.enterText(quantityField, '2.5');
      await tester.pumpAndSettle();
      await tester.tap(confirmMove);
      await waitFor(history);
      expect(
        tester.widget<TransactionHistoryRow>(history).description,
        '분할 출발 → 분할 도착 · 수량 2.5',
      );

      final remaining = (await db.fetchHoldingById(usdHolding))!;
      final incoming = (await db.fetchAssetById(
        partialDestination,
      ))!.holdings.single;
      expect(remaining.quantity, 7.5);
      expect(incoming.quantity, 2.5);
      expect(incoming.assetType, '주식');
      expect(remaining.purchaseAmount, closeTo(330000, 0.0001));
      expect(incoming.purchaseAmount, closeTo(110000, 0.0001));
      expect(remaining.averagePriceSource, closeTo(32, 0.0001));
      expect(incoming.averagePriceSource, closeTo(32, 0.0001));
      expect((await db.fetchHoldingById(usdCash))!.quantity, usdBalance);
      expect(
        remaining.transactions
            .where((row) => !row.isHoldingMove)
            .map((row) => row.ledgerEventId),
        unsplit.transactions.map((row) => row.ledgerEventId),
      );
      expect(
        incoming.transactions.single.ledgerEventId,
        remaining.transactions
            .singleWhere((row) => row.isHoldingMove)
            .ledgerEventId,
      );
      await expectLater(
        db.moveHolding(
          holdingId: usdHolding,
          sourceAssetId: partialSource,
          destinationAssetId: partialDestination,
          quantity: 1,
        ),
        throwsStateError,
      );
      await db.createTransaction(
        assetId: partialSource,
        holdingId: usdHolding,
        date: today,
        type: '매도',
        name: '달러 종목',
        amount: '40',
        quantity: '5',
      );
      await expectLater(
        db.deleteLedgerTransactionItem(unsplit.transactions.first),
        throwsStateError,
      );
      expect((await db.fetchHoldingById(usdHolding))!.quantity, 2.5);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HoldingDetailPage(
            key: ValueKey(incoming.id),
            holdingId: incoming.id!,
          ),
        ),
      );
      await waitFor(history);
      expect(
        tester.widget<TransactionHistoryRow>(history).description,
        '분할 출발 → 분할 도착 · 수량 2.5',
      );
      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.light, home: const TransactionsPage()),
      );
      await waitFor(
        find.byWidgetPredicate(
          (widget) =>
              widget is TransactionHistoryRow &&
              widget.description == '달러 종목 · 분할 출발 → 분할 도착 · 수량 2.5',
        ),
      );
    });
  });
}

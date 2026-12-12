import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/chips/moneyfy_pill.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/panels/app_detail_section.dart';
import 'package:moneyfy/components/transaction_history_list.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/screens/forms/holding_form_page.dart';
import 'package:moneyfy/features/portfolio/screens/holding_detail_page.dart';
import 'package:moneyfy/features/transactions/screens/forms/cash_transaction_form_page.dart';
import 'package:moneyfy/features/transactions/screens/forms/transaction_form_page.dart';
import 'package:moneyfy/navigation/moneyfy_router.dart';
import 'package:moneyfy/navigation/moneyfy_routes.dart';

void main() {
  testWidgets('52-week price marker follows the unrounded price ratio', (
    tester,
  ) async {
    Finder dots({required bool isMarker}) => find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).shape == BoxShape.circle &&
          ((widget.decoration as BoxDecoration).color ==
                  VisualSpec.brand.primary) ==
              isMarker,
    );

    for (final (price, position) in [
      (1.001, 0.0),
      (1.002, 0.25),
      (1.005, 1.0),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Center(
            child: SizedBox(
              width: 280,
              child: WeekRangeBar(
                lowLabel: r'$1.00',
                highLabel: r'$1.01',
                currentLabel: r'$1.00',
                lowPrice: 1.001,
                highPrice: 1.005,
                currentPrice: price,
              ),
            ),
          ),
        ),
      );

      final endpoints = dots(isMarker: false);
      expect(endpoints, findsNWidgets(2));
      final low = tester.getCenter(endpoints.first);
      final high = tester.getCenter(endpoints.last);
      final marker = tester.getCenter(dots(isMarker: true));
      expect(marker.dx, closeTo(low.dx + (high.dx - low.dx) * position, 0.01));
      expect(marker.dy, low.dy);
      expect(marker.dy, high.dy);
    }
  });

  testWidgets('holding and cash history show recent transactions', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('moneyfy_history_');
    const pathProviderChannel = MethodChannel(
      'plugins.flutter.io/path_provider',
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      pathProviderChannel,
      (call) async => directory.path,
    );
    final db = AppDatabase.instance;
    addTearDown(() async {
      await db.close();
      messenger.setMockMethodCallHandler(pathProviderChannel, null);
      directory.deleteSync(recursive: true);
    });

    await tester.runAsync(() async {
      final assetId = await db.createAsset(
        assetType: '주식',
        title: '투자 계좌',
        alias: '',
        hidden: false,
        currencyCode: 'KRW',
        value: '0',
        change: '',
        icon: Icons.account_balance_wallet_rounded,
        quantityLabel: '항목',
        quantityValue: '0개',
        averageLabel: '수익률',
        averageValue: '',
        note: '',
      );
      await db.createCashAccount(
        assetId: assetId,
        currencyCode: 'KRW',
        name: '결제 계좌',
        note: '',
        balance: 10000,
      );
      final holdingId = await db.createHolding(
        assetId: assetId,
        currencyCode: 'KRW',
        exchangeCode: '',
        name: '테스트 종목',
        symbol: '',
        quantity: 0,
        averagePrice: 0,
        currentPrice: 0,
        note: '',
      );
      for (final (day, type) in [
        (1, '배당'),
        (6, '매도'),
        (3, '매수'),
        (5, '배당'),
        (2, '배당'),
        (4, '배당'),
      ]) {
        final name = switch (day) {
          5 => '테스트 종목 분배금',
          4 => '테스트 종목',
          3 => '테스트 종목 매수',
          _ => '테스트 거래 $day',
        };
        await db.createTransaction(
          assetId: assetId,
          holdingId: holdingId,
          date: '2026.02.0$day',
          type: type,
          name: name,
          amount: '${1000 * day}',
          quantity: type == '배당' ? '' : '2',
          includeInCalculations: type != '매도',
        );
      }

      final holdingRouter = buildMoneyfyRouter(
        initialLocation: MoneyfyRoutePaths.holdingDetail(holdingId),
        useStartupGate: false,
      );
      addTearDown(holdingRouter.dispose);
      await tester.pumpWidget(
        MaterialApp.router(theme: AppTheme.light, routerConfig: holdingRouter),
      );
      final history = find.byType(TransactionHistoryList);
      for (
        var attempt = 0;
        attempt < 40 && history.evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
      expect(history, findsOneWidget);
      final rangeCard = find.byWidgetPredicate(
        (widget) => widget is AppDetailSection && widget.title == '52주 범위',
      );
      expect(rangeCard, findsOneWidget);
      final rangeDecorations = tester
          .widgetList<DecoratedBox>(
            find.descendant(of: rangeCard, matching: find.byType(DecoratedBox)),
          )
          .map((box) => box.decoration)
          .whereType<BoxDecoration>()
          .where((decoration) => decoration.color == VisualSpec.brand.primary);
      expect(
        rangeDecorations.map((decoration) => decoration.shape),
        unorderedEquals([BoxShape.rectangle, BoxShape.circle]),
      );
      final section = tester.widget<AppDetailSection>(
        find.ancestor(of: history, matching: find.byType(AppDetailSection)),
      );
      final historyText = tester
          .widgetList<Text>(
            find.descendant(of: history, matching: find.byType(Text)),
          )
          .map((text) => text.data ?? text.textSpan?.toPlainText())
          .toList();
      expect(
        historyText.where((label) => label?.startsWith('2026-02-') ?? false),
        ['2026-02-06', '2026-02-05', '2026-02-04', '2026-02-03', '2026-02-02'],
      );
      expect(
        historyText,
        containsAll([
          '기록전용',
          '₩12,000',
          '2주 × ₩6,000',
          '₩6,000',
          '2주 × ₩3,000',
          '₩5,000',
        ]),
      );
      expect(
        historyText.where((label) => label?.contains(' × ') ?? false),
        hasLength(2),
      );
      expect(find.textContaining('테스트 거래'), findsNothing);
      expect(find.text('거래명'), findsNothing);
      expect(
        historyText,
        isNot(contains(anyOf('테스트 종목', '테스트 종목 분배금', '테스트 종목 매수'))),
      );
      expect(
        historyText.where((label) => label?.contains('라인') ?? false),
        isEmpty,
      );
      expect(find.widgetWithText(TextButton, '추가'), findsOneWidget);
      expect(find.text('거래 금액'), findsOneWidget);
      expect(find.text('수량 × 단가'), findsOneWidget);
      _expectNeutralTradeBadges(tester);
      final latestDate = tester.getCenter(find.text('2026-02-06'));
      final latestDetail = tester.getCenter(find.text('2주 × ₩6,000'));
      final latestAmount = tester.getCenter(find.text('₩12,000'));
      expect(latestDetail.dx, greaterThan(latestDate.dx));
      expect(latestDetail.dx, lessThan(latestAmount.dx));
      expect(latestAmount.dy, closeTo(latestDate.dy, 1));
      expect(
        tester.getCenter(find.byTooltip('거래 옵션').first).dy,
        closeTo(latestDate.dy, 1),
      );
      expect(tester.takeException(), isNull);

      final addHoldingTransaction = find.widgetWithText(TextButton, '추가');
      await tester.ensureVisible(addHoldingTransaction);
      await tester.tap(addHoldingTransaction);
      await tester.pumpAndSettle();
      final addForm = find.byType(TransactionFormPage);
      expect(find.widgetWithText(AppBar, '거래 추가'), findsOneWidget);
      expect(tester.widget<TransactionFormPage>(addForm).holdingId, holdingId);
      expect(find.widgetWithText(MoneyfyFormField, '이름'), findsNothing);
      expect(find.text('거래 설정'), findsOneWidget);
      expect(find.text('거래 유형'), findsNothing);
      expect(
        tester
            .widget<MoneyfyChoiceWrap<String>>(
              find.byType(MoneyfyChoiceWrap<String>),
            )
            .options,
        ['매수', '매도', '배당'],
      );
      final selectedInstrument = find.byWidgetPredicate(
        (widget) => widget is MoneyfyAssetTitle && widget.name == '테스트 종목',
      );
      for (
        var attempt = 0;
        attempt < 40 && selectedInstrument.evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
      expect(selectedInstrument, findsOneWidget);
      expect(find.text('새 종목 검색'), findsNothing);
      expect(find.byType(MoneyfySelectionField<int>), findsNothing);

      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(selectedInstrument, findsOneWidget);
      expect(find.byType(MoneyfySelectionField<int>), findsNothing);
      holdingRouter.pop();
      await tester.pumpAndSettle();

      final dividendButton = find.widgetWithText(AppSecondaryButton, '배당');
      final buyButton = find.widgetWithText(AppPrimaryButton, '매수');
      expect(
        tester.getTopLeft(dividendButton).dy,
        greaterThan(tester.getTopLeft(buyButton).dy),
      );
      await tester.ensureVisible(dividendButton);
      await tester.tap(dividendButton);
      await tester.pumpAndSettle();
      final dividendForm = find.byType(TransactionFormPage);
      expect(
        tester.widget<TransactionFormPage>(dividendForm).holdingId,
        holdingId,
      );
      expect(find.widgetWithText(AppBar, '배당 추가'), findsOneWidget);
      expect(find.text('배당 기록 저장'), findsOneWidget);
      expect(find.text('거래 유형'), findsNothing);
      expect(find.text('거래 설정'), findsNothing);
      expect(find.byType(MoneyfyChoiceWrap<String>), findsNothing);
      expect(find.byType(SwitchListTile), findsNothing);
      holdingRouter.pop();
      await tester.pumpAndSettle();

      final latestOptions = find.byTooltip('거래 옵션').first;
      await tester.ensureVisible(latestOptions);
      await tester.tap(latestOptions);
      await tester.pumpAndSettle();
      await tester.tap(find.text('삭제'));
      await tester.pumpAndSettle();
      expect(find.text('2026-02-06 매도 내역을 삭제하시겠습니까?'), findsOneWidget);
      await tester.tap(find.text('취소'));
      await tester.pumpAndSettle();

      await tester.tap(latestOptions);
      await tester.pumpAndSettle();
      await tester.tap(find.text('수정'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final form = tester.widget<TransactionFormPage>(
        find.byType(TransactionFormPage),
      );
      expect(form.item?.name, '테스트 거래 6');
      expect(form.item?.includeInCalculations, isFalse);
      expect(find.widgetWithText(AppBar, '매도 수정'), findsOneWidget);
      expect(find.widgetWithText(MoneyfyFormField, '이름'), findsNothing);
      expect(find.byType(MoneyfyChoiceWrap<String>), findsNothing);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('standalone-history'),
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: ThemeMode.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: context.contentHorizontalPadding,
                ),
                child: section,
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull, reason: '360 dp');
      _expectNeutralTradeBadges(tester);
      expect(find.text('거래 금액'), findsNothing);
      final compactAmount = tester.widget<Text>(find.text('₩12,000'));
      expect(compactAmount.semanticsLabel, '총액 ₩12,000');
      expect(compactAmount.softWrap, isFalse);
      for (final width in [390.0, 430.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pump();
        expect(tester.takeException(), isNull, reason: '$width dp');
      }
      await tester.pumpWidget(const SizedBox.shrink());

      final cashId = await db.createCashAccount(
        assetId: assetId,
        currencyCode: 'KRW',
        name: '테스트 현금 계좌',
        note: '',
      );
      for (final day in [2, 6, 1, 4, 3, 5]) {
        await db.createTransaction(
          assetId: assetId,
          holdingId: cashId,
          date: '2026.02.0$day',
          type: '입금',
          name: '테스트 입금 $day',
          amount: '1000',
          quantity: '',
        );
      }
      tester.view.physicalSize = const Size(800, 900);
      final router = buildMoneyfyRouter(
        initialLocation: MoneyfyRoutePaths.cashAccountDetail(cashId),
        useStartupGate: false,
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        MaterialApp.router(
          theme: AppTheme.light,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: MediaQuery.sizeOf(context).width <= 360
                  ? const TextScaler.linear(1.3)
                  : TextScaler.noScaling,
            ),
            child: child!,
          ),
        ),
      );
      for (
        var attempt = 0;
        attempt < 40 && history.evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
      expect(history, findsOneWidget);
      final cashDates = tester
          .widgetList<Text>(
            find.descendant(of: history, matching: find.byType(Text)),
          )
          .map((text) => text.data)
          .whereType<String>()
          .where((text) => text.startsWith('2026-02-'));
      expect(cashDates, [
        '2026-02-06',
        '2026-02-05',
        '2026-02-04',
        '2026-02-03',
        '2026-02-02',
      ]);
      expect(find.textContaining('테스트 입금'), findsNothing);
      expect(find.widgetWithText(TextButton, '추가'), findsOneWidget);
      expect(find.text('거래 금액'), findsOneWidget);
      expect(find.text('수량 × 단가'), findsNothing);
      expect(find.byTooltip('거래 옵션'), findsNWidgets(5));

      tester.view.physicalSize = const Size(360, 800);
      await tester.pump();
      for (final type in ['입금', '출금', '이체', '환전']) {
        final button = find.widgetWithText(FilledButton, type);
        expect(button.hitTestable(), findsOneWidget);
        await tester.tap(button);
        await tester.pumpAndSettle();
        final form = tester.widget<CashTransactionFormPage>(
          find.byType(CashTransactionFormPage),
        );
        expect(form.holdingId, cashId);
        expect(form.assetId, assetId);
        expect(find.widgetWithText(AppBar, '$type 추가'), findsOneWidget);
        expect(find.byType(MoneyfyChoiceWrap<String>), findsNothing);
        expect(find.text('거래 설정'), findsNothing);
        expect(find.text('포트폴리오 계산에 반영'), findsOneWidget);
        final sourceAccount = find.descendant(
          of: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.label == '원천 현금 계좌',
          ),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                (widget.data == '테스트 현금 계좌' ||
                    widget.textSpan?.toPlainText().endsWith(' · 테스트 현금 계좌') ==
                        true),
          ),
        );
        for (
          var attempt = 0;
          attempt < 40 && sourceAccount.evaluate().isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await tester.pump();
        }
        expect(sourceAccount, findsOneWidget);
        expect(
          find.byType(MoneyfySelectionField<int>),
          type == '이체' ? findsOneWidget : findsNothing,
        );
        expect(
          find.byWidgetPredicate(
            (widget) => widget is MoneyfyFormField && widget.label == '환율',
          ),
          type == '환전' ? findsOneWidget : findsNothing,
        );
        router.pop();
        await tester.pumpAndSettle();
      }

      final addCashTransaction = find.widgetWithText(TextButton, '추가');
      await tester.ensureVisible(addCashTransaction);
      await tester.tap(addCashTransaction);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '현금 거래 추가'), findsOneWidget);
      expect(find.widgetWithText(MoneyfyFormField, '이름'), findsNothing);
      expect(find.text('거래 설정'), findsOneWidget);
      expect(find.text('거래 유형'), findsNothing);
      expect(find.byType(MoneyfyChoiceWrap<String>), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();

      final usdId = await db.createCashAccount(
        assetId: assetId,
        currencyCode: 'USD',
        name: '달러 잔액',
        note: '',
        balance: 10,
      );
      final exchangeId = await db.createCashExchange(
        assetId: assetId,
        sourceHoldingId: cashId,
        targetHoldingId: usdId,
        date: '2026.02.06',
        name: '잔액 미리보기 환전',
        amount: '1500',
        exchangeRate: 1500,
      );
      final incoming = (await db.fetchHoldingById(usdId))!.transactions
          .singleWhere((item) => item.ledgerEventId == exchangeId.abs());
      tester.view.physicalSize = const Size(800, 1200);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: CashTransactionFormPage(
            assetId: assetId,
            holdingId: usdId,
            item: incoming,
          ),
        ),
      );
      final unchangedBalance = find.text('= ₩4,500');
      for (
        var attempt = 0;
        attempt < 40 && unchangedBalance.evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
      _expectEquation('₩6,000', '-', '₩1,500', '₩4,500');
      expect(find.widgetWithText(AppBar, '환전 수정'), findsOneWidget);
      expect(find.byType(MoneyfyChoiceWrap<String>), findsNothing);
      _expectEquation(r'$10', '+', r'$1', r'$11');
      final exchangeAmount = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.hintText == '환전할 원천 금액',
      );
      await tester.scrollUntilVisible(
        exchangeAmount,
        140,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(exchangeAmount, '3000');
      await tester.pumpAndSettle();
      _expectEquation('₩6,000', '-', '₩3,000', '₩3,000');
      _expectEquation(r'$10', '+', r'$2', r'$12');

      final buy = (await db.fetchHoldingById(
        holdingId,
      ))!.transactions.singleWhere((item) => item.ledgerAction == 'buy');
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: TransactionFormPage(
            assetId: assetId,
            holdingId: holdingId,
            item: buy,
          ),
        ),
      );
      final tradeBalance = find.text('= ₩4,000');
      for (
        var attempt = 0;
        attempt < 40 && tradeBalance.evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
      _expectEquation('₩10,000', '-', '₩6,000', '₩4,000');
      expect(find.widgetWithText(AppBar, '매수 수정'), findsOneWidget);
      expect(find.byType(MoneyfyChoiceWrap<String>), findsNothing);
      _expectEquation('0', '+', '2', '2');
      final buyQuantity = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.hintText == '매수 수량',
      );
      await tester.scrollUntilVisible(
        buyQuantity,
        140,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(buyQuantity, '1');
      await tester.pumpAndSettle();
      _expectEquation('₩10,000', '-', '₩3,000', '₩7,000');
      _expectEquation('0', '+', '1', '1');

      final holding = (await db.fetchHoldingById(holdingId))!;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HoldingFormPage(assetId: assetId, item: holding),
        ),
      );
      final assetLoader = tester.widget<FutureBuilder<AssetItem?>>(
        find.byType(FutureBuilder<AssetItem?>),
      );
      await assetLoader.future;
      await tester.pumpAndSettle();
      final quantity = find.byWidgetPredicate(
        (widget) => widget is TextField && widget.decoration?.hintText == '수량',
      );
      await tester.enterText(quantity, '1234.0500');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(quantity).controller!.text, '1,234.0500');
      expect(tester.takeException(), isNull);

      final dividendAccountId = await db.createCashAccount(
        assetId: assetId,
        currencyCode: 'KRW',
        name: '배당 계좌',
        note: '',
        balance: 20000,
      );
      final dividendId = await db.createTransaction(
        assetId: assetId,
        holdingId: holdingId,
        incomeCashAccountId: dividendAccountId.abs(),
        date: '2026.02.07',
        type: '배당',
        name: '연결된 배당',
        amount: '1000',
        quantity: '',
      );
      final dividend = (await db.fetchHoldingById(holdingId))!.transactions
          .singleWhere((item) => item.ledgerEventId == dividendId.abs());
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: TransactionFormPage(
            assetId: assetId,
            holdingId: holdingId,
            item: dividend,
          ),
        ),
      );
      final dividendResult = find.text('= ₩21,000');
      for (
        var attempt = 0;
        attempt < 40 && dividendResult.evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
      _expectEquation('₩20,000', '+', '₩1,000', '₩21,000');
      final dividendAmount = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.hintText == '배당 금액',
      );
      await tester.ensureVisible(dividendAmount);
      await tester.enterText(dividendAmount, '2500');
      await tester.pumpAndSettle();
      _expectEquation('₩20,000', '+', '₩2,500', '₩22,500');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

void _expectEquation(
  String balance,
  String operator,
  String amount,
  String result,
) {
  final inline = find.text('$balance $operator $amount');
  if (inline.evaluate().isEmpty) {
    expect(find.text(balance), findsWidgets);
    expect(find.text('$operator$amount'), findsOneWidget);
  } else {
    expect(inline, findsOneWidget);
  }
  expect(find.text('= $result'), findsOneWidget);
}

void _expectNeutralTradeBadges(WidgetTester tester) {
  for (final label in ['매수', '매도', '배당']) {
    final finder = find.widgetWithText(MoneyfyBadge, label).first;
    final badgeContext = tester.element(finder);
    final container = tester.widget<Container>(
      find.descendant(of: finder, matching: find.byType(Container)).first,
    );
    final decoration = container.decoration! as BoxDecoration;
    final renderedText = tester.widget<Text>(
      find.descendant(of: finder, matching: find.text(label)),
    );
    expect(decoration.color, badgeContext.surfaces.surfaceRaised);
    expect(renderedText.style!.color, badgeContext.colors.neutralText);
  }
}

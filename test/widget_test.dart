import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/components/chips/moneyfy_pill.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/rows/transaction_history_row.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/services/market_instrument_search.dart';
import 'package:moneyfy/navigation/moneyfy_router.dart';
import 'package:moneyfy/features/transactions/screens/forms/cash_transaction_form_page.dart';
import 'package:moneyfy/features/transactions/screens/forms/transaction_form_page.dart';
import 'package:moneyfy/features/transactions/screens/transactions_page.dart';
import 'package:moneyfy/features/analysis/screens/investment_performance_page.dart';
import 'package:moneyfy/features/portfolio/widgets/portfolio_transaction_history_card.dart';
import 'package:moneyfy/utils/input_validators.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> expectCompactSearchAtNarrowWidths(WidgetTester tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final width in [360.0, 390.0, 430.0]) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      await tester.pumpAndSettle();
      for (final glyph in [VisualSpec.icon.search, VisualSpec.icon.filter]) {
        expect(
          tester.widget<Icon>(find.byIcon(glyph)).size,
          VisualSpec.icon.sizeSmall,
        );
      }
      expect(tester.takeException(), isNull);
    }
    await tester.binding.setSurfaceSize(null);
    await tester.pumpAndSettle();
  }

  Finder balanceEquation(String expression) {
    final [operands, result] = expression.split(' = ');
    final [_, operator, magnitude] = operands.split(' ');
    return find.descendant(
      of: find.ancestor(
        of: find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              (widget.data == operands || widget.data == '$operator$magnitude'),
        ),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is MoneyfyBalanceEquation || widget is MoneyfyFlowRow,
        ),
      ),
      matching: find.text('= $result'),
    );
  }

  Text equationResult(WidgetTester tester, String expression) {
    return tester.widget<Text>(balanceEquation(expression));
  }

  testWidgets('long flow calculations split both columns on a narrow screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(330, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 900,
              child: MoneyfyFlowRow(
                source: (
                  summary: MoneyfyAssetTitle(name: '예수금', assetName: '주식'),
                  equation: MoneyfyBalanceEquation(
                    balance: 96100000,
                    change: -179500000,
                    currency: 'KRW',
                  ),
                ),
                target: (
                  summary: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      MoneyfyAssetTitle(name: '삼성전자', assetName: '주식'),
                      Text('005930 · KRX\n주식', textAlign: TextAlign.right),
                    ],
                  ),
                  equation: MoneyfyBalanceEquation(
                    balance: 10,
                    change: 1000,
                    alignment: Alignment.centerRight,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final sourceBalance = find.text('₩96,100,000');
    final targetBalance = find.text('10');
    final operation = find.text('-₩179,500,000');
    final result = find.text('= -₩83,400,000');
    final targetOperation = find.text('+1,000');
    final targetResult = find.text('= 1,010');
    expect(
      tester.getTopLeft(sourceBalance).dy,
      tester.getTopLeft(targetBalance).dy,
    );
    expect(
      tester.getTopLeft(operation).dy,
      tester.getTopLeft(targetOperation).dy,
    );
    expect(
      tester.getTopLeft(operation).dy,
      tester.getBottomLeft(sourceBalance).dy,
    );
    expect(tester.getTopLeft(result).dy, tester.getTopLeft(targetResult).dy);
    expect(tester.getTopLeft(result).dy, tester.getBottomLeft(operation).dy);
    expect(tester.widget<Text>(result).style?.fontWeight, FontWeight.bold);
    expect(
      tester.widget<Text>(operation).style?.fontSize,
      tester.widget<Text>(result).style?.fontSize,
    );
    expect(
      tester.getTopLeft(find.text('주식 · 예수금')).dy,
      tester.getTopLeft(find.text('주식 · 삼성전자')).dy,
    );
    expect(find.byType(FittedBox), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.binding.setSurfaceSize(const Size(900, 600));
    await tester.pumpAndSettle();
    expect(operation, findsNothing);
    expect(targetOperation, findsNothing);
    expect(find.text('₩96,100,000 - ₩179,500,000'), findsOneWidget);
    expect(find.text('10 + 1,000'), findsOneWidget);
    expect(tester.getTopLeft(result).dy, tester.getTopLeft(targetResult).dy);
  });

  test('period unrealized profit subtracts baseline snapshot profit', () {
    expect(
      calculatePeriodUnrealizedProfit(
        currentUnrealizedProfit: 5600000,
        baselineUnrealizedProfit: 2500000,
      ),
      3100000,
    );
    expect(
      calculatePeriodUnrealizedProfit(
        currentUnrealizedProfit: 5600000,
        baselineUnrealizedProfit: 0,
      ),
      5600000,
    );
  });

  test(
    'manual realized profit validator allows losses only when requested',
    () {
      final defaultValidation = MoneyfyInputValidators.decimal(
        '-1200',
        fieldName: '실현손익',
      );
      final realizedProfitValidation = MoneyfyInputValidators.decimal(
        '-1200',
        fieldName: '실현손익',
        allowNegative: true,
      );

      expect(defaultValidation.isValid, isFalse);
      expect(realizedProfitValidation.isValid, isTrue);
      expect(realizedProfitValidation.value, -1200);
    },
  );

  test('performance rate uses buy amount as basis', () {
    expect(calculatePerformanceRate(250000, 1000000), 25);
    expect(calculatePerformanceRate(-50000, 1000000), -5);
    expect(calculatePerformanceRate(250000, 0), isNull);
  });

  testWidgets('transactions page reveals older 20-day periods with load more', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final asset = AssetItem(
      id: 1,
      assetType: '주식',
      title: '주식',
      alias: '',
      value: '0',
      change: '+0.0%',
      icon: Icons.trending_up_rounded,
      quantityLabel: '종목',
      quantityValue: '1개',
      averageLabel: '수익률',
      averageValue: '+0.0%',
      note: '',
      holdings: [
        HoldingItem(
          id: 10,
          assetId: 1,
          assetTitle: '주식',
          assetType: '주식',
          name: '테스트 보유',
          symbol: 'TST',
          quantity: 1,
          averagePrice: 1000,
          currentPrice: 1000,
          note: '',
          transactions: const [
            TransactionItem(
              id: 1,
              assetId: 1,
              holdingId: 10,
              date: '2026-07-31',
              type: '매수',
              name: '현재 기간 첫 거래',
              amount: '1000',
              quantity: '1',
            ),
            TransactionItem(
              id: 2,
              assetId: 1,
              holdingId: 10,
              date: '2026-07-01',
              type: '매수',
              name: '현재 기간 마지막 거래',
              amount: '1000',
              quantity: '1',
            ),
            TransactionItem(
              id: 3,
              assetId: 1,
              holdingId: 10,
              date: '2026-06-30',
              type: '매수',
              name: '이전 기간 첫 거래',
              amount: '1000',
              quantity: '1',
            ),
            TransactionItem(
              id: 4,
              assetId: 1,
              holdingId: 10,
              date: '2026-06-01',
              type: '매수',
              name: '이전 기간 마지막 거래',
              amount: '1000',
              quantity: '1',
            ),
            TransactionItem(
              id: 5,
              assetId: 1,
              holdingId: 10,
              date: '2026-05-31',
              type: '매수',
              name: '더 이전 기간 거래',
              amount: '1000',
              quantity: '1',
            ),
          ],
        ),
      ],
      transactions: const [],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: TransactionsPage(assetsFutureForTesting: Future.value([asset])),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('표시 2건 · 전체 5건'), findsOneWidget);
    expect(find.text('2026년 7월 1일 ~ 7월 31일'), findsOneWidget);
    expect(find.text('2026-07-31'), findsOneWidget);
    expect(find.text('2026-07-01'), findsOneWidget);
    expect(find.text('2026-06-30'), findsNothing);
    expect(find.text('이전 기간 더 보기'), findsOneWidget);

    await tester.ensureVisible(find.text('이전 기간 더 보기'));
    await tester.tap(find.text('이전 기간 더 보기'));
    await tester.pumpAndSettle();

    expect(find.text('표시 4건 · 전체 5건'), findsOneWidget);
    expect(find.text('2026년 6월 1일 ~ 6월 30일'), findsOneWidget);
    expect(find.text('2026-06-30'), findsOneWidget);
    expect(find.text('2026-06-01'), findsOneWidget);
    expect(find.text('2026-05-31'), findsNothing);
    expect(find.text('이전 기간 더 보기'), findsOneWidget);
  });

  testWidgets('transactions exclude hidden assets and their settlements', (
    tester,
  ) async {
    HoldingItem holding(
      int assetId,
      int id,
      String name, {
      bool hidden = false,
      int? eventId,
      String? action,
    }) => HoldingItem(
      id: id,
      assetId: assetId,
      isHidden: hidden,
      name: '계좌 $id',
      symbol: '',
      quantity: 1,
      averagePrice: 1000,
      currentPrice: 1000,
      note: '',
      transactions: [
        TransactionItem(
          id: id,
          date: '2026-11-03',
          type: id < 0 ? '입금' : '매수',
          name: name,
          amount: '1000',
          quantity: id < 0 ? '' : '1',
          ledgerEventId: eventId,
          ledgerAction: action,
        ),
      ],
    );

    AssetItem asset(
      int id,
      List<HoldingItem> holdings, {
      bool hidden = false,
    }) => AssetItem(
      id: id,
      assetType: '주식',
      title: '자산군 $id',
      alias: '',
      isHidden: hidden,
      value: '0',
      change: '',
      icon: Icons.wallet,
      quantityLabel: '',
      quantityValue: '',
      averageLabel: '',
      averageValue: '',
      note: '',
      holdings: holdings,
      transactions: const [],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: TransactionsPage(
          assetsFutureForTesting: Future.value([
            asset(1, [
              holding(1, 10, '표시할 투자 거래'),
              holding(1, -10, '표시할 현금 거래'),
              holding(1, 11, '숨긴 종목 거래', hidden: true, eventId: 3),
              holding(1, -11, '숨긴 현금 거래', hidden: true),
              holding(1, -12, '숨긴 종목 정산', eventId: 3, action: 'settlement'),
            ]),
            asset(2, [holding(2, 20, '숨긴 자산군 거래')], hidden: true),
          ]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('표시 2건 · 전체 2건'), findsOneWidget);
    expect(find.textContaining('계좌 10'), findsOneWidget);
    expect(find.textContaining('계좌 -10'), findsOneWidget);
    expect(find.textContaining('표시할'), findsNothing);
    expect(find.textContaining('숨긴'), findsNothing);
    await tester.enterText(find.byType(TextField), '숨긴');
    await tester.pumpAndSettle();
    expect(find.text('표시 0건 · 조건 일치 0건'), findsOneWidget);
  });

  testWidgets(
    'a closed asset keeps readable transactions and cannot add trades',
    (tester) async {
      const record = TransactionItem(
        id: 1,
        date: '2026-11-03',
        type: '매도',
        name: '종료 전 기록',
        amount: '1000',
        quantity: '1',
        ledgerEventId: 1,
      );
      final asset = AssetItem(
        id: 1,
        assetType: '주식',
        title: '종료된 자산',
        alias: '',
        isHidden: true,
        closedAt: DateTime.utc(2026, 12, 2),
        value: '0',
        change: '',
        icon: Icons.wallet,
        quantityLabel: '',
        quantityValue: '',
        averageLabel: '',
        averageValue: '',
        note: '',
        holdings: const [
          HoldingItem(
            id: 1,
            assetId: 1,
            isHidden: true,
            name: '종료된 종목',
            symbol: '',
            quantity: 0,
            averagePrice: 0,
            currentPrice: 1000,
            note: '',
            transactions: [record],
          ),
        ],
        transactions: const [],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: TransactionsPage(assetsFutureForTesting: Future.value([asset])),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('종료된 종목'), findsOneWidget);
      final row = tester.widget<TransactionHistoryRow>(
        find.byType(TransactionHistoryRow),
      );
      expect(row.onEdit, isNull);
      expect(row.onDelete, isNull);
      final addButton = tester.widget<IconButton>(
        find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == '거래 추가',
        ),
      );
      expect(addButton.onPressed, isNull);
    },
  );

  testWidgets('transactions filter and search cash distributions by source', (
    tester,
  ) async {
    const transactions = [
      TransactionItem(
        date: '2026-11-03',
        type: '입금',
        name: '입금 · 분배금',
        memo: '나스닥100',
        amount: '4118',
        quantity: '',
        ledgerAction: 'deposit',
      ),
      TransactionItem(
        date: '2026-11-03',
        type: '입금',
        name: '정기 입금',
        amount: '1000',
        quantity: '',
        ledgerAction: 'deposit',
      ),
      TransactionItem(
        date: '2026-11-03',
        type: '배당',
        name: '배당',
        amount: '100',
        quantity: '',
        ledgerAction: 'dividend',
      ),
    ];
    final asset = AssetItem(
      id: 1,
      assetType: '주식',
      title: 'ISA',
      alias: '',
      value: '0',
      change: '',
      icon: Icons.wallet,
      quantityLabel: '',
      quantityValue: '',
      averageLabel: '',
      averageValue: '',
      note: '',
      holdings: [
        HoldingItem(
          id: -10,
          assetId: 1,
          assetTitle: 'ISA',
          assetType: '주식',
          name: '예수금',
          symbol: '',
          quantity: 0,
          averagePrice: 0,
          currentPrice: 0,
          note: '',
          transactions: transactions,
        ),
      ],
      transactions: const [],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: TransactionsPage(assetsFutureForTesting: Future.value([asset])),
      ),
    );
    await tester.pumpAndSettle();

    await expectCompactSearchAtNarrowWidths(tester);
    await tester.tap(find.text('배당·분배금'));
    await tester.pumpAndSettle();
    expect(find.text('표시 2건 · 조건 일치 2건'), findsOneWidget);
    expect(find.text('2026-11-03'), findsNWidgets(2));
    expect(find.text('예수금 · 나스닥100 · ISA'), findsOneWidget);
    expect(find.textContaining('입금 · 분배금'), findsNothing);
    expect(find.textContaining('정기 입금'), findsNothing);

    await tester.enterText(find.byType(TextField), '나스닥100');
    await tester.pumpAndSettle();
    expect(find.text('표시 1건 · 조건 일치 1건'), findsOneWidget);
    expect(find.text('예수금 · 나스닥100 · ISA'), findsOneWidget);
  });

  testWidgets('transactions distinguish trades, transfers and deposits', (
    tester,
  ) async {
    TransactionItem line(
      int event,
      String type,
      String action,
      String name,
      String amount, {
      String flow = TransactionFlowCategory.internal,
      String quantity = '',
    }) => TransactionItem(
      date: '2026-11-10',
      type: type,
      name: name,
      amount: amount,
      quantity: quantity,
      ledgerEventId: event,
      ledgerAction: action,
      flowCategory: flow,
    );

    AssetItem asset(
      int id,
      String title,
      Map<String, List<TransactionItem>> rows,
    ) {
      return AssetItem(
        id: id,
        assetType: '주식',
        title: title,
        alias: '',
        value: '0',
        change: '',
        icon: Icons.wallet,
        quantityLabel: '',
        quantityValue: '',
        averageLabel: '',
        averageValue: '',
        note: '',
        holdings: [
          for (final row in rows.entries)
            HoldingItem(
              id: row.key == '테스트 ETF' ? 10 : -id,
              assetId: id,
              assetTitle: title,
              assetType: '주식',
              name: row.key,
              symbol: '',
              quantity: 0,
              averagePrice: 0,
              currentPrice: 0,
              note: '',
              transactions: row.value,
            ),
        ],
        transactions: const [],
      );
    }

    final assets = Future.value([
      asset(1, 'ISA', {
        '테스트 ETF': [
          line(1, '매수', 'buy', '매수', '49350', quantity: '2'),
          line(4, '매도', 'sell', '매도', '120000'),
        ],
        '예수금': [
          line(1, '매수', 'settlement', '매수', '-98700'),
          line(2, '이체', 'transfer_in', '현금 원화 → ISA 예수금 이체', '200000'),
          line(
            3,
            '입금',
            'deposit',
            '정기 투자금',
            '4118',
            flow: TransactionFlowCategory.externalDeposit,
          ),
          line(
            5,
            '출금',
            'withdrawal',
            '생활비',
            '2000',
            flow: TransactionFlowCategory.externalWithdrawal,
          ),
          line(6, '환전', 'fx_out', '달러 환전', '5000'),
          line(7, '배당', 'dividend', '배당 정산', '1000'),
        ],
      }),
      asset(2, '현금', {
        '원화': [line(2, '이체', 'transfer_out', '현금 원화 → ISA 예수금 이체', '-200000')],
      }),
    ]);

    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    for (final (theme, compact) in [
      (AppTheme.light, false),
      (AppTheme.dark, true),
    ]) {
      tester.view.physicalSize = Size(compact ? 360 : 900, 800);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: TransactionsPage(assetsFutureForTesting: assets),
        ),
      );
      await tester.pumpAndSettle();

      final rows = tester.widgetList<TransactionHistoryRow>(
        find.byType(TransactionHistoryRow),
      );
      expect(rows, hasLength(7));
      expect(find.text('거래 내역'), findsOneWidget);
      expect(
        find.byType(TransactionHistoryHeader),
        compact ? findsNothing : findsOneWidget,
      );
      expect(find.byTooltip('거래 옵션'), findsNWidgets(7));
      expect(tester.takeException(), isNull);
      final buy = rows.singleWhere((row) => row.typeLabel == '매수');
      expect(buy.description, '테스트 ETF · ISA');
      expect(buy.date, '2026-11-10');
      expect(buy.priceDetail, '2주 × ₩49,350');
      expect(buy.amountText, '-₩98,700');
      final transfer = rows.singleWhere((row) => row.typeLabel == '이체');
      expect(transfer.description, '현금 원화 → ISA 예수금');
      expect(transfer.date, '2026-11-10');
      expect(transfer.amountText, '₩200,000');
      expect(transfer.amountColor, theme.colorScheme.onSurface);
      expect(find.textContaining('외 1개'), findsNothing);
      final deposit = rows.singleWhere((row) => row.typeLabel == '입금');
      expect(deposit.amountText, '+₩4,118');
      expect(deposit.amountColor, VisualSpec.brand.seedColor);

      final badges = find.descendant(
        of: find.byType(TransactionHistoryRow),
        matching: find.byType(MoneyfyBadge),
      );
      expect(badges, findsNWidgets(7));
      final palette = tester.element(badges.first).colors;
      final withdrawal = rows.singleWhere((row) => row.typeLabel == '출금');
      expect(deposit.amountColor, palette.positiveOn);
      expect(withdrawal.amountColor, palette.negativeOn);

      for (var index = 0; index < 7; index++) {
        final badge = badges.at(index);
        final label = tester.widget<MoneyfyBadge>(badge).label;
        final container = tester.widget<Container>(
          find.descendant(of: badge, matching: find.byType(Container)).first,
        );
        final renderedText = tester.widget<Text>(
          find.descendant(of: badge, matching: find.text(label)),
        );
        final decoration = container.decoration! as BoxDecoration;
        expect(decoration.color, tester.element(badge).surfaces.surfaceRaised);
        expect(renderedText.style!.color, palette.neutralText);
      }
    }
  });

  HoldingItem holding({
    required int id,
    required String name,
    required double quantity,
    double currentPrice = 110,
    List<TransactionItem> transactions = const [],
  }) {
    return HoldingItem(
      id: id,
      assetId: 1,
      assetType: '가상화폐',
      currencyCode: 'KRW',
      name: name,
      symbol: name.toUpperCase(),
      quantity: quantity,
      averagePrice: 100,
      currentPrice: currentPrice,
      note: '',
      transactions: transactions,
    );
  }

  AssetItem assetWithHoldings(
    List<HoldingItem> holdings, {
    String assetType = '가상화폐',
    int id = 1,
    String title = '가상화폐',
  }) {
    return AssetItem(
      id: id,
      assetType: assetType,
      title: title,
      alias: title,
      currencyCode: 'KRW',
      value: '0',
      change: '0%',
      icon: Icons.currency_bitcoin_rounded,
      quantityLabel: '항목',
      quantityValue: '${holdings.length}개',
      averageLabel: '수익률',
      averageValue: '0%',
      note: '',
      holdings: holdings,
      transactions: const [],
    );
  }

  testWidgets('transaction history stays newest first by day and time', (
    tester,
  ) async {
    const transactions = [
      TransactionItem(
        id: 9,
        date: '2026-07-30',
        lastModifiedAt: '2026-07-31T23:00:00',
        type: '매수',
        name: '이전 날짜',
        amount: '900',
        quantity: '1',
      ),
      TransactionItem(
        id: 8,
        date: '2026.07.31',
        lastModifiedAt: '2026-07-31T09:00:00+00:00',
        type: '매수',
        name: '오전 거래',
        amount: '800',
        quantity: '1',
      ),
      TransactionItem(
        id: 3,
        date: '2026.07.31T18:00:00.250',
        type: '매수',
        name: '저녁 거래',
        amount: '300',
        quantity: '1',
      ),
      TransactionItem(
        id: 2,
        date: '2026-07-31',
        lastModifiedAt: '2026-07-31T12:00:00',
        type: '매수',
        name: '정오 거래',
        amount: '200',
        quantity: '1',
      ),
    ];
    const expected = ['저녁 거래', '정오 거래', '오전 거래', '이전 날짜'];
    final asset = assetWithHoldings([
      holding(id: 1, name: '테스트 종목', quantity: 4, transactions: transactions),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: TransactionsPage(assetsFutureForTesting: Future.value([asset])),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<TransactionHistoryRow>(find.byType(TransactionHistoryRow))
          .map((row) => row.amountText),
      ['-₩300', '-₩200', '-₩800', '-₩900'],
    );
    await tester.tap(find.text('필터'));
    await tester.pumpAndSettle();
    expect(find.text('거래 유형'), findsOneWidget);
    expect(find.text('오래된순'), findsNothing);
    expect(find.text('금액 큰순'), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        key: const ValueKey('portfolio-transaction-history'),
        theme: AppTheme.light,
        home: Scaffold(
          body: PortfolioTransactionHistoryCard(
            transactions: transactions,
            onAdd: () {},
            rowBuilder: (context, transaction, showColumns) =>
                Text(transaction.name),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<Text>(find.byType(Text))
          .map((text) => text.data)
          .where(expected.contains),
      expected,
    );
  });

  HoldingItem cashHolding({
    required int id,
    required String name,
    required double balance,
    String currencyCode = 'KRW',
    int assetId = 1,
  }) {
    return HoldingItem(
      id: id,
      assetId: assetId,
      assetType: '가상화폐',
      currencyCode: currencyCode,
      name: name,
      symbol: '',
      quantity: balance,
      averagePrice: 1,
      currentPrice: 1,
      note: '',
      transactions: const [],
    );
  }

  Future<void> pumpTransactionForm(
    WidgetTester tester, {
    required List<HoldingItem> holdings,
    int? holdingId = 1,
    TransactionItem? item,
    bool assetBuyMode = false,
    List<AssetItem> otherAssets = const [],
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: TransactionFormPage(
          assetId: 1,
          holdingId: holdingId,
          item: item,
          assetBuyMode: assetBuyMode,
          buyFxRateLoaderForTesting: () async => null,
          assetsFutureForTesting: Future.value([
            ...otherAssets,
            assetWithHoldings(holdings),
          ]),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpCashTransactionForm(
    WidgetTester tester, {
    required List<HoldingItem> holdings,
    int holdingId = -1,
    TransactionItem? item,
    String? defaultType,
    Future<double?> Function()? exchangeRateLoader,
    List<AssetItem> otherAssets = const [],
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: CashTransactionFormPage(
          assetId: 1,
          holdingId: holdingId,
          item: item,
          defaultType: defaultType,
          assetsFutureForTesting: Future.value([
            ...otherAssets,
            assetWithHoldings(holdings),
          ]),
          exchangeRateLoaderForTesting: exchangeRateLoader ?? () async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  TextField amountTextField(WidgetTester tester, String hintText) {
    return tester.widget<TextField>(
      find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.hintText == hintText,
      ),
    );
  }

  Finder amountTextFieldFinder(String hintText) {
    return find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == hintText,
    );
  }

  Future<void> ensureTextFieldVisible(
    WidgetTester tester,
    String hintText,
  ) async {
    await tester.scrollUntilVisible(
      amountTextFieldFinder(hintText),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpUsStockTrade(
    WidgetTester tester,
    Future<double?> Function() loadRate, {
    List<AssetItem> assets = const [],
    InstrumentTradeSide side = InstrumentTradeSide.buy,
    int? holdingId,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: TransactionFormPage.forInstrument(
          instrument: MarketSearchResult.fromCatalog([
            'NASDAQ',
            'AAPL',
            '애플',
            'Apple',
            '주식',
          ]),
          side: side,
          holdingId: holdingId,
          assetsFutureForTesting: Future.value(assets),
          buyFxRateLoaderForTesting: loadRate,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('first USD buy prefills the latest available exchange rate', (
    tester,
  ) async {
    await pumpUsStockTrade(tester, () async => 1450.25);

    final field = amountTextField(tester, '매수 환율');
    expect(field.controller!.text, '1,450.25');

    await tester.enterText(amountTextFieldFinder('매수 환율'), '');
    await tester.pumpAndSettle();
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('a late exchange rate does not overwrite manual USD buy input', (
    tester,
  ) async {
    final rate = Completer<double?>();
    await pumpUsStockTrade(tester, () => rate.future);

    await tester.enterText(amountTextFieldFinder('매수 환율'), '1420');
    rate.complete(1450.25);
    await tester.pumpAndSettle();

    expect(amountTextField(tester, '매수 환율').controller!.text, '1,420');
  });

  testWidgets('USD buy previews the dollar settlement balance in red', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpUsStockTrade(
      tester,
      () async => 1450.25,
      assets: [
        assetWithHoldings(
          [
            cashHolding(id: -1, name: '원화 예수금', balance: 3000),
            cashHolding(
              id: -2,
              name: '달러 예수금',
              balance: 1000,
              currencyCode: 'USD',
            ),
          ],
          assetType: '주식',
          title: '미국 주식',
        ),
      ],
    );

    expect(find.text('매수 단가 (USD)'), findsOneWidget);
    expect(find.text('매수 환율 (원/USD)'), findsOneWidget);
    expect(find.text('AAPL · NASDAQ'), findsOneWidget);
    expect(find.text('AAPL · NASDAQ · 주식'), findsNothing);
    expect(find.text(r'USD · $1,000'), findsOneWidget);
    await tester.tap(find.text('매수 기록 저장'));
    await tester.pumpAndSettle();

    final amount = amountTextField(tester, '매수 단가');
    expect(amount.decoration!.errorText, '단가를 입력해 주세요.');
    expect(amount.focusNode!.hasFocus, isTrue);
    expect(
      amountTextField(tester, '매수 수량').decoration!.errorText,
      '수량을 입력해 주세요.',
    );
    expect(find.byType(SnackBar), findsNothing);

    await tester.enterText(amountTextFieldFinder('매수 단가'), '200');
    await tester.enterText(amountTextFieldFinder('매수 수량'), '3');
    await tester.pumpAndSettle();
    for (final title in ['미국 주식 · 애플', '미국 주식 · 달러 예수금']) {
      final text = tester.widget<Text>(find.text(title));
      final assetPrefix = (text.textSpan! as TextSpan).children!.first;
      expect(assetPrefix.style?.color, VisualSpec.brand.primary);
      expect(assetPrefix.style?.fontWeight, FontWeight.bold);
      expect(assetPrefix.style?.fontSize, isNull);
    }
    final arrow = find.byIcon(Icons.arrow_forward_rounded);
    expect(tester.widget<Icon>(arrow).color, VisualSpec.brand.primary);
    expect(
      find.ancestor(of: arrow, matching: find.byType(SectionCard)),
      findsOneWidget,
    );
    expect(
      tester.getCenter(find.text('미국 주식 · 달러 예수금')).dx,
      lessThan(tester.getCenter(arrow).dx),
    );
    expect(
      tester.getCenter(find.text('미국 주식 · 애플')).dx,
      greaterThan(tester.getCenter(arrow).dx),
    );
    final balance = equationResult(tester, r'$1,000 - $600 = $400');
    expect(tester.widget<Text>(find.text('USD')).textAlign, TextAlign.left);
    expect(balance.style?.fontWeight, FontWeight.bold);
    expect(balance.style?.color, VisualSpec.brand.brandRed);
    expect(
      find.descendant(
        of: find.widgetWithText(MoneyfyFormSection, '거래 종목'),
        matching: balanceEquation('0 + 3 = 3'),
      ),
      findsOneWidget,
    );
    expect(find.text('원화 매입금액'), findsNothing);
    expect(find.text('사용 가능 잔액'), findsNothing);
    expect(find.byKey(const ValueKey('buy-cash-shortcut-100')), findsNothing);
    expect(amountTextField(tester, '매수 수량').decoration!.errorText, isNull);

    final fxField = amountTextFieldFinder('매수 환율');
    await tester.enterText(fxField, '0');
    await tester.pumpAndSettle();
    await tester.tap(find.text('매수 기록 저장'));
    await tester.pumpAndSettle();
    expect(amountTextField(tester, '매수 환율').decoration!.errorText, isNotNull);

    await tester.enterText(fxField, '1400');
    await tester.pumpAndSettle();
    expect(amountTextField(tester, '매수 환율').decoration!.errorText, isNull);
    expect(balanceEquation(r'$1,000 - $600 = $400'), findsOneWidget);
  });

  testWidgets(
    'USD sell previews the dollar settlement balance in blue and validates inputs',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpUsStockTrade(
        tester,
        () async => null,
        side: InstrumentTradeSide.sell,
        holdingId: 1,
        assets: [
          assetWithHoldings([
            const HoldingItem(
              id: 1,
              assetId: 1,
              currencyCode: 'USD',
              name: '애플',
              symbol: 'AAPL',
              quantity: 5,
              averagePrice: 275500,
              averagePriceSource: 190,
              currentPrice: 200,
              note: '',
              transactions: [],
            ),
            cashHolding(
              id: -2,
              name: '달러 예수금',
              balance: 1000,
              currencyCode: 'USD',
            ),
          ], assetType: '주식'),
        ],
      );

      expect(find.text('매도 단가 (USD)'), findsOneWidget);
      expect(find.text('AAPL · NASDAQ'), findsOneWidget);
      expect(find.text('AAPL · NASDAQ · 주식'), findsNothing);
      final arrow = find.byIcon(Icons.arrow_forward_rounded);
      expect(tester.widget<Icon>(arrow).color, VisualSpec.brand.primary);
      expect(
        tester.getCenter(find.text('가상화폐 · 애플')).dx,
        lessThan(tester.getCenter(arrow).dx),
      );
      expect(
        tester.getCenter(find.text('가상화폐 · 달러 예수금')).dx,
        greaterThan(tester.getCenter(arrow).dx),
      );
      expect(amountTextField(tester, '매도 단가').controller!.text, '200');
      expect(find.text('매도 가능 수량 5'), findsOneWidget);
      final save = find.text('매도 기록 저장');
      await tester.enterText(amountTextFieldFinder('매도 단가'), '200');
      await tester.enterText(amountTextFieldFinder('매도 수량'), '6');
      await tester.pumpAndSettle();
      expect(find.text('매도 가능 수량을 초과했습니다 (최대 5).'), findsOneWidget);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(amountTextField(tester, '매도 수량').focusNode!.hasFocus, isTrue);
      expect(find.byType(SnackBar), findsNothing);

      await tester.enterText(amountTextFieldFinder('매도 수량'), '2.5');
      await tester.pumpAndSettle();
      final balance = equationResult(tester, r'$1,000 + $500 = $1,500');
      expect(tester.widget<Text>(find.text('USD')).textAlign, TextAlign.right);
      expect(balance.style?.fontWeight, FontWeight.bold);
      expect(balance.style?.color, VisualSpec.brand.primary);
      expect(find.text('예상 실현손익'), findsNothing);
      expect(
        find.byKey(const ValueKey('sell-quantity-shortcut-100')),
        findsNothing,
      );

      expect(find.text('직접 입력'), findsNothing);
      expect(amountTextFieldFinder('실현손익 금액'), findsNothing);
      expect(balanceEquation(r'$1,000 + $500 = $1,500'), findsOneWidget);
      expect(find.textContaining('실현손익 = '), findsNothing);
    },
  );

  Finder incomeAccountField() => find.byWidgetPredicate(
    (widget) =>
        widget is MoneyfySelectionField<int> && widget.label == '수입 입금 계좌',
  );

  for (final type in ['배당', '이자']) {
    testWidgets('investment $type defaults to its own cash account', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpTransactionForm(
        tester,
        otherAssets: [
          assetWithHoldings(
            [
              cashHolding(
                id: -3,
                assetId: 2,
                name: '다른 달러 계좌',
                balance: 1000,
                currencyCode: 'USD',
              ),
            ],
            id: 2,
            title: '다른 자산군',
          ),
        ],
        holdings: [
          const HoldingItem(
            id: 1,
            assetId: 1,
            name: '애플',
            symbol: 'AAPL',
            currencyCode: 'USD',
            exchangeCode: 'NASDAQ',
            quantity: 5,
            averagePrice: 100,
            currentPrice: 200,
            note: '',
            transactions: [],
          ),
          cashHolding(id: -1, name: '원화 예수금', balance: 5000),
          cashHolding(
            id: -2,
            name: '달러 예수금',
            balance: 1000,
            currencyCode: 'USD',
          ),
        ],
      );
      await tester.tap(find.text(type));
      await tester.pumpAndSettle();
      expect(find.text('$type 기록 저장'), findsOneWidget);
      if (type == '배당') {
        expect(find.text('AAPL · NASDAQ'), findsOneWidget);
        expect(find.text('AAPL · NASDAQ · 주식'), findsNothing);
      }

      await ensureTextFieldVisible(tester, '$type 금액');
      expect(find.text('$type 금액 (USD)'), findsOneWidget);
      await tester.enterText(amountTextFieldFinder('$type 금액'), '12.50');
      await tester.pumpAndSettle();
      if (type == '배당') {
        expect(find.text('새 종목 검색'), findsNothing);
        expect(incomeAccountField(), findsOneWidget);
        expect(find.text('가상화폐 · 달러 예수금'), findsOneWidget);
        const expression = r'$1,000 + $12.50 = $1,012.50';
        expect(
          equationResult(tester, expression).style?.color,
          VisualSpec.brand.primary,
        );
        await tester.enterText(amountTextFieldFinder('$type 금액'), '');
        await tester.pumpAndSettle();
        expect(balanceEquation(expression), findsNothing);
      }
      expect(
        tester.widget<MoneyfySelectionField<int>>(incomeAccountField()).value,
        2,
      );
      expect(find.text('실제 입금액'), findsNothing);

      final defaultAccount = find.descendant(
        of: incomeAccountField(),
        matching: find.text('가상화폐 · 달러 예수금'),
      );
      final incomeArrow = find.byIcon(Icons.arrow_forward_rounded);
      expect(
        find.ancestor(of: incomeArrow, matching: find.byType(SectionCard)),
        findsOneWidget,
      );
      expect(
        tester.getCenter(defaultAccount).dx,
        greaterThan(tester.getCenter(incomeArrow).dx),
      );
      final accountTitle = tester.widget<Text>(defaultAccount);
      final assetPrefix = (accountTitle.textSpan! as TextSpan).children!.first;
      expect(assetPrefix.toPlainText(), '가상화폐');
      expect(assetPrefix.style?.color, VisualSpec.brand.primary);
      expect(assetPrefix.style?.fontWeight, FontWeight.bold);
      expect(assetPrefix.style?.fontSize, isNull);

      Future<void> chooseRecordOnly() async {
        await tester.scrollUntilVisible(
          defaultAccount,
          -150,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(
          tester.element(defaultAccount),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await tester.tap(defaultAccount);
        await tester.pumpAndSettle();
        expect(find.textContaining('원화 예수금'), findsNothing);
        await tester.tap(find.text('수입만 기록'));
        await tester.pumpAndSettle();
      }

      await chooseRecordOnly();
      await tester.tap(find.text('취소'));
      await tester.pumpAndSettle();
      await ensureTextFieldVisible(tester, '$type 금액');
      expect(
        tester.widget<MoneyfySelectionField<int>>(incomeAccountField()).value,
        2,
      );

      await chooseRecordOnly();
      await tester.tap(find.text('이미 기록했어요'));
      await tester.pumpAndSettle();
      await ensureTextFieldVisible(tester, '$type 금액');
      expect(
        tester.widget<MoneyfySelectionField<int>>(incomeAccountField()).value,
        0,
      );
    });
  }

  testWidgets('editing an unlinked dividend preserves its lack of deposit', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpTransactionForm(
      tester,
      holdings: [
        holding(id: 1, name: '배당주', quantity: 2),
        cashHolding(id: -1, name: '원화 예수금', balance: 5000),
      ],
      item: const TransactionItem(
        id: 3,
        holdingId: 1,
        date: '2026.11.29',
        type: '배당',
        name: '배당',
        amount: '500',
        quantity: '',
      ),
    );
    await ensureTextFieldVisible(tester, '배당 금액');
    expect(find.widgetWithText(AppBar, '배당 수정'), findsOneWidget);
    expect(find.text('거래 유형'), findsNothing);
    expect(find.byType(MoneyfyChoiceWrap<String>), findsNothing);
    expect(incomeAccountField(), findsOneWidget);
    expect(find.text('수입만 기록'), findsOneWidget);
    expect(find.byType(MoneyfyFlowRow), findsNothing);
    expect(find.text('실제 입금액'), findsNothing);
  });

  testWidgets(
    'editing cash interest validates its amount without a preview card',
    (tester) async {
      await pumpCashTransactionForm(
        tester,
        holdings: [
          cashHolding(
            id: -1,
            name: '달러 예수금',
            balance: 1000,
            currencyCode: 'USD',
          ),
        ],
        item: const TransactionItem(
          holdingId: -1,
          date: '2026.11.29',
          type: '이자',
          name: '달러 이자',
          amount: '',
          quantity: '',
        ),
      );
      expect(find.text('이자'), findsOneWidget);
      await ensureTextFieldVisible(tester, '이자 금액');
      expect(find.text('이자 금액 (USD)'), findsOneWidget);
      await tester.tap(find.text('이자 기록 저장'));
      await tester.pumpAndSettle();
      expect(
        amountTextField(tester, '이자 금액').decoration!.errorText,
        '금액을 입력해 주세요.',
      );
      await tester.enterText(amountTextFieldFinder('이자 금액'), '4.50');
      await tester.pumpAndSettle();
      expect(amountTextField(tester, '이자 금액').controller!.text, '4.50');
      expect(find.text('실제 입금액'), findsNothing);
    },
  );

  testWidgets('Moneyfy app renders shell smoke test', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp.router(
        theme: AppTheme.light,
        routerConfig: buildMoneyfyRouter(useStartupGate: false),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(
      find.byKey(const ValueKey('bottom-tab-홈')).evaluate().isNotEmpty ||
          find.text('Moneyfy').evaluate().isNotEmpty,
      isTrue,
    );
  });

  testWidgets('asset buy mode opens without an existing holding', (
    tester,
  ) async {
    await pumpTransactionForm(
      tester,
      holdings: const [],
      holdingId: null,
      assetBuyMode: true,
    );

    expect(find.text('종목 매수'), findsOneWidget);
    expect(find.text('거래 추가'), findsNothing);
    expect(find.text('매수할 기존 종목을 선택하거나 새 종목을 검색해 주세요.'), findsOneWidget);
    expect(find.text('새 종목 검색'), findsOneWidget);
    expect(find.text('매도'), findsNothing);
    expect(find.text('배당'), findsNothing);
    expect(find.text('이자'), findsNothing);
  });

  testWidgets('buy and sell default to the recent holding price', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpTransactionForm(
      tester,
      holdings: [holding(id: 1, name: 'btc', quantity: 2)],
    );
    expect(amountTextField(tester, '매수 단가').controller!.text, '110');

    await tester.tap(find.text('배당'));
    await tester.pumpAndSettle();
    expect(amountTextField(tester, '배당 금액').controller!.text, isEmpty);

    await tester.tap(find.text('매도'));
    await tester.pumpAndSettle();
    final sellPrice = amountTextFieldFinder('매도 단가');
    expect(amountTextField(tester, '매도 단가').controller!.text, '110');
    await ensureTextFieldVisible(tester, '매도 단가');
    await tester.enterText(sellPrice, '115.5');
    await tester.pumpAndSettle();
    expect(amountTextField(tester, '매도 단가').controller!.text, '115.5');
    await tester.enterText(sellPrice, '');
    await tester.pumpAndSettle();
    expect(amountTextField(tester, '매도 단가').controller!.text, isEmpty);
  });

  for (final (type, expression) in [
    ('매수', '2,500.25 + 1,234.5000 = 3,734.75'),
    ('매도', '2,500.25 - 1,234.5000 = 1,265.75'),
  ]) {
    testWidgets('$type groups quantity and previews the holding change', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpTransactionForm(
        tester,
        holdings: [holding(id: 1, name: '테스트 종목', quantity: 2500.25)],
      );
      if (type == '매도') {
        await tester.tap(find.text(type));
        await tester.pumpAndSettle();
      }

      await ensureTextFieldVisible(tester, '$type 수량');
      await tester.enterText(amountTextFieldFinder('$type 수량'), '1234.5000');
      await tester.pumpAndSettle();
      expect(
        amountTextField(tester, '$type 수량').controller!.text,
        '1,234.5000',
      );
      expect(find.text('보유 수량'), findsNothing);
      final equation = find.descendant(
        of: find.widgetWithText(MoneyfyFormSection, '대상 보유'),
        matching: balanceEquation(expression),
      );
      expect(equation, findsOneWidget);
    });
  }

  testWidgets(
    'editing a legacy manual sale exposes quantity but no profit input',
    (tester) async {
      await pumpTransactionForm(
        tester,
        holdings: [holding(id: 1, name: 'btc', quantity: 0.07345678)],
        item: const TransactionItem(
          id: 10,
          assetId: 1,
          holdingId: 1,
          date: '2026.05.28',
          type: '매도',
          name: '기존 매도',
          amount: '120',
          quantity: '0.05',
          grossAmount: 6,
          realizedProfitAmount: 2,
          realizedProfitSource: 'manual',
          ledgerAction: 'sell',
        ),
      );

      await ensureTextFieldVisible(tester, '매도 수량');
      expect(find.text('매도 가능 수량 0.12345678'), findsOneWidget);
      expect(amountTextField(tester, '매도 수량').controller!.text, '0.05');

      expect(amountTextFieldFinder('실현손익 금액'), findsNothing);
      expect(find.text('자동 계산으로 되돌리기'), findsNothing);
    },
  );

  testWidgets('sell form shows available quantity for the selected holding', (
    tester,
  ) async {
    await pumpTransactionForm(
      tester,
      holdingId: 2,
      holdings: [
        holding(id: 1, name: 'new coin', quantity: 0.2),
        holding(id: 2, name: 'old coin', quantity: 0.07345678),
      ],
      item: const TransactionItem(
        id: 10,
        assetId: 1,
        holdingId: 2,
        date: '2026.05.28',
        type: '매도',
        name: '기존 매도',
        amount: '100',
        quantity: '0.05',
      ),
    );

    await tester.tap(find.text('가상화폐 · old coin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('new coin').last);
    await tester.pumpAndSettle();
    expect(find.text('가상화폐 · new coin'), findsOneWidget);
    await ensureTextFieldVisible(tester, '매도 수량');
    expect(find.text('매도 가능 수량 0.2'), findsOneWidget);
  });

  for (final type in ['입금', '이체']) {
    testWidgets('cash $type edit keeps its original type', (tester) async {
      await pumpCashTransactionForm(
        tester,
        holdings: [cashHolding(id: -1, name: '원화 계좌', balance: 1000)],
        item: TransactionItem(
          assetId: 1,
          holdingId: -1,
          date: '2026.05.28',
          type: type,
          name: '기존 거래',
          amount: '200',
          quantity: '',
        ),
      );
      expect(find.widgetWithText(AppBar, '$type 수정'), findsOneWidget);
      expect(find.byType(MoneyfyChoiceWrap<String>), findsNothing);
    });
  }

  testWidgets('cash withdrawal edit restores the starting balance', (
    tester,
  ) async {
    await pumpCashTransactionForm(
      tester,
      holdings: [cashHolding(id: -1, name: 'KRW cash', balance: 800)],
      item: const TransactionItem(
        id: -10,
        assetId: 1,
        holdingId: -1,
        date: '2026.05.28',
        type: '출금',
        name: '기존 출금',
        amount: '200',
        quantity: '',
      ),
    );

    expect(find.widgetWithText(AppBar, '출금 수정'), findsOneWidget);
    expect(find.byType(MoneyfyChoiceWrap<String>), findsNothing);
    expect(balanceEquation('₩1,000 - ₩200 = ₩800'), findsOneWidget);
  });

  testWidgets('record-only cash withdrawal edit has no balance equation', (
    tester,
  ) async {
    await pumpCashTransactionForm(
      tester,
      holdings: [cashHolding(id: -1, name: 'KRW cash', balance: 1000)],
      item: const TransactionItem(
        id: -10,
        assetId: 1,
        holdingId: -1,
        date: '2026.05.28',
        type: '출금',
        name: '기록용 출금',
        amount: '200',
        quantity: '',
        includeInCalculations: false,
      ),
    );

    expect(find.text('₩1,000'), findsOneWidget);
    expect(balanceEquation('₩1,000 - ₩200 = ₩800'), findsNothing);
  });

  testWidgets('cash transfer previews both balances in its account card', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpCashTransactionForm(
      tester,
      holdings: [
        cashHolding(id: -1, name: 'source', balance: 1000),
        cashHolding(id: -2, name: 'target', balance: 0),
        cashHolding(id: -3, name: 'other target', balance: 200),
      ],
    );

    await tester.tap(find.text('이체'));
    await tester.pumpAndSettle();

    final targetField = find.byType(MoneyfySelectionField<int>);
    final sourceName = find.byWidgetPredicate(
      (widget) =>
          widget is Text && widget.textSpan?.toPlainText() == '가상화폐 · source',
    );
    expect(find.text('원천 현금 계좌'), findsNothing);
    expect(find.text('대상 현금 계좌'), findsNothing);
    await tester.ensureVisible(sourceName);
    await tester.tap(sourceName);
    await tester.pumpAndSettle();
    expect(find.text('가상화폐 · target'), findsNothing);

    final targetPlaceholder = find.descendant(
      of: targetField,
      matching: find.text('이체 대상 선택'),
    );
    await tester.ensureVisible(targetPlaceholder);
    await tester.tap(targetPlaceholder);
    await tester.pumpAndSettle();
    await tester.tap(find.text('가상화폐 · target'));
    await tester.pumpAndSettle();
    expect(tester.widget<MoneyfySelectionField<int>>(targetField).value, -2);
    final selectedTarget = find.descendant(
      of: targetField,
      matching: find.text('가상화폐 · target'),
    );
    final arrow = find.byIcon(Icons.arrow_forward_rounded);
    expect(
      find.ancestor(of: arrow, matching: find.byType(SectionCard)),
      findsOneWidget,
    );
    final accountRow = find
        .ancestor(of: arrow, matching: find.byType(MoneyfyFlowRow))
        .first;
    expect(tester.widget<Icon>(arrow).color, VisualSpec.brand.primary);
    expect(tester.getCenter(arrow), tester.getCenter(accountRow));
    expect(
      tester.getCenter(sourceName).dx,
      lessThan(tester.getCenter(arrow).dx),
    );
    expect(
      tester.getCenter(arrow).dx,
      lessThan(tester.getCenter(targetField).dx),
    );
    final targetDetails = find.descendant(
      of: targetField,
      matching: find.text('₩0'),
    );
    final targetTitle = tester.widget<Text>(selectedTarget);
    final assetLabel =
        (targetTitle.textSpan! as TextSpan).children!.first as TextSpan;
    expect(targetTitle.textAlign, TextAlign.right);
    expect(assetLabel.style?.color, VisualSpec.brand.primary);
    expect(assetLabel.style?.fontWeight, FontWeight.bold);
    expect(assetLabel.style?.fontSize, isNull);
    expect(tester.widget<Text>(targetDetails).textAlign, TextAlign.right);
    expect(
      tester.getTopRight(selectedTarget).dx,
      tester.getTopRight(targetDetails).dx,
    );

    await Scrollable.ensureVisible(
      tester.element(selectedTarget),
      alignment: 0.4,
    );
    await tester.pumpAndSettle();
    await tester.tap(selectedTarget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('가상화폐 · other target'));
    await tester.pumpAndSettle();
    expect(tester.widget<MoneyfySelectionField<int>>(targetField).value, -3);
    expect(
      find.descendant(of: targetField, matching: find.text('₩200')),
      findsOneWidget,
    );

    await ensureTextFieldVisible(tester, '이체 금액');
    await tester.enterText(amountTextFieldFinder('이체 금액'), '500');
    await tester.pumpAndSettle();

    expect(amountTextField(tester, '이체 금액').controller!.text, '500');
    await tester.scrollUntilVisible(
      sourceName,
      -140,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final sourceBalance = equationResult(tester, '₩1,000 - ₩500 = ₩500');
    final destinationBalance = equationResult(tester, '₩200 + ₩500 = ₩700');
    expect(sourceBalance.style?.color, VisualSpec.brand.brandRed);
    expect(destinationBalance.style?.color, VisualSpec.brand.primary);
    expect(sourceBalance.style?.fontWeight, FontWeight.bold);
    expect(destinationBalance.style?.fontWeight, FontWeight.bold);
    expect(find.text('거래금액'), findsNothing);
    expect(find.byKey(const ValueKey('cash-amount-shortcut-50')), findsNothing);
    expect(
      find.descendant(
        of: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.label == '원천 현금 계좌',
        ),
        matching: find.text('₩1,000'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: targetField, matching: find.text('₩200')),
      findsNothing,
    );
  });

  testWidgets('cash exchange prefills the rate below the source amount', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpCashTransactionForm(
      tester,
      holdings: [
        cashHolding(
          id: -1,
          name: 'USD cash',
          balance: 1000,
          currencyCode: 'USD',
        ),
        cashHolding(id: -2, name: '같은 자산군 원화 계좌', balance: 1200),
      ],
      otherAssets: [
        assetWithHoldings(
          [cashHolding(id: -3, name: '다른 자산군 원화 계좌', balance: 999, assetId: 2)],
          id: 2,
          title: '주식',
        ),
      ],
      exchangeRateLoader: () async => 1450.25,
    );

    await tester.tap(find.text('환전'));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.textSpan?.toPlainText() == '가상화폐 · USD cash',
      ),
      findsOneWidget,
    );
    expect(find.text(r'$1,000'), findsOneWidget);
    expect(find.byType(MoneyfySelectionField<int>), findsNothing);
    final targetName = find.text('가상화폐 · 같은 자산군 원화 계좌');
    final targetDetails = find.text('₩1,200');
    expect(tester.widget<Text>(targetName).textAlign, TextAlign.right);
    expect(tester.widget<Text>(targetDetails).textAlign, TextAlign.right);
    expect(
      tester.getTopRight(targetName).dx,
      tester.getTopRight(targetDetails).dx,
    );
    expect(find.text('원천 현금 계좌'), findsNothing);
    expect(find.text('대상 현금 계좌'), findsNothing);
    expect(find.text('다른 자산군 원화 계좌'), findsNothing);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.arrow_forward_rounded)).color,
      VisualSpec.brand.primary,
    );
    final arrow = find.byIcon(Icons.arrow_forward_rounded);
    final accountRow = find
        .ancestor(of: arrow, matching: find.byType(MoneyfyFlowRow))
        .first;
    expect(tester.getCenter(arrow), tester.getCenter(accountRow));

    await ensureTextFieldVisible(tester, '환전할 원천 금액');
    await tester.enterText(amountTextFieldFinder('환전할 원천 금액'), '750');
    await tester.pumpAndSettle();

    expect(amountTextField(tester, '환전할 원천 금액').controller!.text, '750');
    expect(amountTextField(tester, '환율').controller!.text, '1,450.25');
    expect(balanceEquation('₩1,200 + ₩1,087,688 = ₩1,088,888'), findsOneWidget);
    expect(
      tester.getTopLeft(amountTextFieldFinder('환율')).dy,
      greaterThan(tester.getBottomLeft(amountTextFieldFinder('환전할 원천 금액')).dy),
    );
  });

  testWidgets(
    'cash exchange can change between eligible destination accounts',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpCashTransactionForm(
        tester,
        defaultType: '환전',
        holdings: [
          cashHolding(id: -1, name: '원화 출금', balance: 100000),
          cashHolding(
            id: -2,
            name: '달러 계좌 A',
            balance: 100,
            currencyCode: 'USD',
          ),
          cashHolding(
            id: -3,
            name: '달러 계좌 B',
            balance: 200,
            currencyCode: 'USD',
          ),
          cashHolding(id: -4, name: '다른 원화 계좌', balance: 1000),
        ],
        otherAssets: [
          assetWithHoldings(
            [
              cashHolding(
                id: -5,
                name: '다른 자산군 달러 계좌',
                balance: 100,
                currencyCode: 'USD',
                assetId: 2,
              ),
            ],
            id: 2,
            title: '주식',
          ),
        ],
      );

      final destination = find.byType(MoneyfySelectionField<int>);
      final field = tester.widget<MoneyfySelectionField<int>>(destination);
      expect(field.options.map((option) => option.value), [-2, -3]);
      expect(field.value, -2);
      final account = find.descendant(
        of: destination,
        matching: find.text('가상화폐 · 달러 계좌 A'),
      );
      await tester.ensureVisible(account);
      await tester.tap(account);
      await tester.pumpAndSettle();
      await tester.tap(find.text('가상화폐 · 달러 계좌 B'));
      await tester.pumpAndSettle();
      expect(tester.widget<MoneyfySelectionField<int>>(destination).value, -3);
      expect(find.text('가상화폐 · 달러 계좌 B'), findsOneWidget);
      expect(find.text(r'$200'), findsOneWidget);
      await ensureTextFieldVisible(tester, '환전할 원천 금액');
      await tester.enterText(amountTextFieldFinder('환전할 원천 금액'), '15,000');
      await ensureTextFieldVisible(tester, '환율');
      await tester.enterText(amountTextFieldFinder('환율'), '1,500');
      await tester.pumpAndSettle();
      expect(balanceEquation('\$200 + \$10 = \$210'), findsOneWidget);
      expect(find.text(r'$200'), findsNothing);
    },
  );

  for (final type in ['입금', '출금']) {
    testWidgets('cash $type shows the account and previews its balance', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpCashTransactionForm(
        tester,
        holdings: [
          cashHolding(id: -1, name: '원화 예수금', balance: 1000),
          cashHolding(id: -2, name: '다른 계좌', balance: 2000),
        ],
        defaultType: type,
      );
      final title = tester.widget<Text>(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.textSpan?.toPlainText() == '가상화폐 · 원화 예수금',
        ),
      );
      final assetName =
          (title.textSpan! as TextSpan).children!.first as TextSpan;
      expect(assetName.style?.color, VisualSpec.brand.primary);
      expect(assetName.style?.fontWeight, FontWeight.bold);
      expect(assetName.style?.fontSize, isNull);
      expect(find.text('₩1,000'), findsOneWidget);
      expect(find.text('가상화폐 · KRW · ₩1,000'), findsNothing);
      expect(find.text('원천 현금 계좌'), findsNothing);
      expect(find.text('이자'), findsNothing);
      expect(find.byType(MoneyfySelectionField<int>), findsNothing);

      await ensureTextFieldVisible(tester, '$type 금액');
      await tester.enterText(amountTextFieldFinder('$type 금액'), '250');
      await tester.pumpAndSettle();
      final expression = type == '입금'
          ? '₩1,000 + ₩250 = ₩1,250'
          : '₩1,000 - ₩250 = ₩750';
      final balance = equationResult(tester, expression);
      expect(balance.style?.fontWeight, FontWeight.bold);
      expect(
        balance.style?.color,
        type == '입금' ? VisualSpec.brand.primary : VisualSpec.brand.brandRed,
      );
      expect(find.text('₩1,000'), findsNothing);

      expect(find.text('포트폴리오 계산에 반영'), findsNothing);
    });
  }

  testWidgets('cash exchange deposit preview updates with both KRW inputs', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpCashTransactionForm(
      tester,
      holdings: [cashHolding(id: -1, name: 'KRW cash', balance: 100000)],
      defaultType: '환전',
    );

    expect(find.text('가상화폐 · USD 현금 계좌'), findsOneWidget);
    expect(find.text('저장 시 생성'), findsOneWidget);
    final amountField = amountTextFieldFinder('환전할 원천 금액');
    final rateField = amountTextFieldFinder('환율');
    await ensureTextFieldVisible(tester, '환전할 원천 금액');
    await tester.enterText(amountField, '15000');
    await ensureTextFieldVisible(tester, '환율');
    await tester.enterText(rateField, '1500');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(amountField).controller!.text, '15,000');
    expect(tester.widget<TextField>(rateField).controller!.text, '1,500');
    expect(find.text('입금 예정 금액'), findsNothing);
    expect(balanceEquation('₩100,000 - ₩15,000 = ₩85,000'), findsOneWidget);
    expect(balanceEquation('\$0 + \$10 = \$10'), findsOneWidget);

    await tester.enterText(rateField, '1,200');
    await tester.pumpAndSettle();
    expect(balanceEquation('\$0 + \$12.50 = \$12.50'), findsOneWidget);

    await tester.enterText(amountField, '30,000');
    await tester.pumpAndSettle();
    expect(balanceEquation('\$0 + \$25 = \$25'), findsOneWidget);
    expect(balanceEquation('₩100,000 - ₩30,000 = ₩70,000'), findsOneWidget);

    await tester.enterText(rateField, '0');
    await tester.pumpAndSettle();
    expect(balanceEquation('\$0 + \$25 = \$25'), findsNothing);
  });

  testWidgets('a late rate does not overwrite cash exchange input', (
    tester,
  ) async {
    final rate = Completer<double?>();
    await pumpCashTransactionForm(
      tester,
      holdings: [cashHolding(id: -1, name: 'USD cash', balance: 1000)],
      defaultType: '환전',
      exchangeRateLoader: () => rate.future,
    );

    await ensureTextFieldVisible(tester, '환율');
    await tester.enterText(amountTextFieldFinder('환율'), '1420');
    rate.complete(1450.25);
    await tester.pumpAndSettle();

    expect(amountTextField(tester, '환율').controller!.text, '1,420');
  });

  testWidgets('sell uses automatic calculation without manual controls', (
    tester,
  ) async {
    await pumpTransactionForm(
      tester,
      holdings: [holding(id: 1, name: 'btc', quantity: 5)],
    );

    await tester.tap(find.text('매도'));
    await tester.pumpAndSettle();
    expect(find.text('포트폴리오 계산에 반영'), findsNothing);
    expect(find.text('직접 입력'), findsNothing);
    expect(amountTextFieldFinder('실현손익 금액'), findsNothing);
  });
}

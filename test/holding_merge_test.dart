import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/forms/form_design.dart';
import 'package:moneyfy/components/rows/transaction_history_row.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/portfolio/screens/holding_detail_page.dart';
import 'package:moneyfy/features/transactions/screens/transactions_page.dart';

void main() {
  testWidgets(
    'merges partial and full moves and opens the closed source history',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync('moneyfy_merge_');
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      const preferences = MethodChannel(
        'plugins.flutter.io/shared_preferences',
      );
      const appLinks = MethodChannel('com.llfbandit.app_links/events');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        preferences,
        (call) async => call.method == 'getAll' ? <String, Object>{} : true,
      );
      messenger.setMockMethodCallHandler(appLinks, (_) async => null);
      messenger.setMockMethodCallHandler(
        pathProvider,
        (_) async => directory.path,
      );
      final db = AppDatabase.instance;
      addTearDown(() async {
        await db.close();
        messenger.setMockMethodCallHandler(pathProvider, null);
        messenger.setMockMethodCallHandler(preferences, null);
        messenger.setMockMethodCallHandler(appLinks, null);
        directory.deleteSync(recursive: true);
      });

      Future<(int, int)> position(
        String group,
        int units,
        int price, {
        String assetType = '주식',
      }) async {
        final groupId = await db.createAsset(
          assetType: assetType,
          title: group,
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
        await db.createCashAccount(
          assetId: groupId,
          currencyCode: 'KRW',
          name: '예수금',
          note: '',
          balance: 1000000,
        );
        final holdingId = await db.createHolding(
          assetId: groupId,
          currencyCode: 'KRW',
          exchangeCode: '',
          name: '합치기 종목',
          symbol: '999999',
          quantity: 0,
          averagePrice: 0,
          currentPrice: 65000,
          note: '',
        );
        await db.createTransaction(
          assetId: groupId,
          holdingId: holdingId,
          date: '2026-11-20',
          type: '매수',
          name: '합치기 종목',
          amount: '$price',
          quantity: '$units',
        );
        await db.createTransaction(
          assetId: groupId,
          holdingId: holdingId,
          date: '2026-11-21',
          type: '배당',
          name: '$group 배당 기록',
          amount: '1000',
          quantity: '',
        );
        return (groupId, holdingId);
      }

      await tester.runAsync(() async {
        final (sourceGroup, sourceId) = await position('출발 보유', 4, 60000);
        final (destinationGroup, destinationId) = await position(
          '도착 보유',
          6,
          50000,
          assetType: '펀드',
        );
        final originalSource = (await db.fetchHoldingById(sourceId))!;
        final originalDestination = (await db.fetchHoldingById(destinationId))!;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: HoldingDetailPage(holdingId: sourceId),
          ),
        );

        Future<void> waitFor(Finder finder) async {
          for (
            var attempt = 0;
            attempt < 50 && finder.evaluate().isEmpty;
            attempt++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
            await tester.pump();
          }
          expect(finder, findsOneWidget);
        }

        Future<void> openConfirmation() async {
          final menu = find.byTooltip('종목 메뉴');
          await waitFor(menu);
          await tester.tap(menu);
          await tester.pumpAndSettle();
          await tester.tap(find.text('자산군 이동'));
          final picker = find.text('자산군 선택');
          await waitFor(picker);
          await tester.pumpAndSettle();
          await tester.tap(picker);
          await tester.pumpAndSettle();
          await tester.tap(find.text('도착 보유'));
          await tester.pumpAndSettle();
          expect(find.text('기존 보유분에 합치기'), findsOneWidget);
        }

        final submit = find.widgetWithText(AppPrimaryButton, '합치기 기록 저장');
        final merges = find.byWidgetPredicate(
          (widget) =>
              widget is TransactionHistoryRow && widget.typeLabel == '합치기',
        );
        await openConfirmation();
        expect(find.text('합친 뒤 수량 10'), findsOneWidget);
        expect(find.text('가중평균단가 ₩54,000'), findsOneWidget);
        await tester.enterText(
          find.descendant(
            of: find.widgetWithText(MoneyfyFormField, '이동 수량'),
            matching: find.byType(TextField),
          ),
          '2',
        );
        await tester.pumpAndSettle();
        expect(find.text('합친 뒤 수량 8'), findsOneWidget);
        expect(find.text('가중평균단가 ₩52,500'), findsOneWidget);
        await tester.tap(submit);
        await waitFor(merges);

        final remaining = (await db.fetchHoldingById(sourceId))!;
        final combined = (await db.fetchHoldingById(destinationId))!;
        expect(remaining.quantity, 2);
        expect(remaining.averagePrice, 60000);
        expect(combined.quantity, 8);
        expect(combined.averagePrice, 52500);
        expect(
          (await db.fetchAssetById(
            destinationGroup,
          ))!.holdings.where((holding) => !holding.isCashLike).length,
          1,
        );
        expect(
          remaining.transactions
              .singleWhere((item) => item.isHoldingMove)
              .ledgerEventId,
          combined.transactions
              .singleWhere((item) => item.isHoldingMove)
              .ledgerEventId,
        );
        await expectLater(
          db.moveHolding(
            holdingId: sourceId,
            sourceAssetId: sourceGroup,
            destinationAssetId: destinationGroup,
            quantity: 2,
            expectedSource: remaining,
            expectedMergeTarget: originalDestination,
          ),
          throwsA(isA<HoldingMoveChangedError>()),
        );

        await openConfirmation();
        expect(find.text('합친 뒤 수량 10'), findsOneWidget);
        expect(find.text('가중평균단가 ₩54,000'), findsOneWidget);
        await tester.tap(submit);
        for (
          var attempt = 0;
          attempt < 40 && merges.evaluate().length != 2;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await tester.pump();
        }
        expect(merges, findsNWidgets(2));

        final closedSource = (await db.fetchHoldingById(sourceId))!;
        final combinedAll = (await db.fetchHoldingById(destinationId))!;
        expect(closedSource.quantity, 0);
        expect(closedSource.purchaseAmount, 0);
        expect(combinedAll.quantity, 10);
        expect(combinedAll.purchaseAmount, 540000);
        expect(combinedAll.clientId, originalDestination.clientId);
        expect(closedSource.clientId, originalSource.clientId);
        for (final (before, after) in [
          (originalSource, closedSource),
          (originalDestination, combinedAll),
        ]) {
          expect(
            after.transactions
                .where((row) => !row.isHoldingMove)
                .map((row) => row.ledgerEventId),
            before.transactions.map((row) => row.ledgerEventId),
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('destination'),
            theme: AppTheme.light,
            home: HoldingDetailPage(holdingId: destinationId),
          ),
        );
        final openSource = find.byTooltip('출발 종목 내역 보기');
        for (
          var attempt = 0;
          attempt < 40 && openSource.evaluate().length != 2;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await tester.pump();
        }
        expect(openSource, findsNWidgets(2));
        await tester.ensureVisible(openSource.first);
        await tester.tap(openSource.first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final focusedSource = find.byWidgetPredicate(
          (widget) =>
              widget is HoldingDetailPage &&
              widget.holdingId == sourceId &&
              widget.focusHistory,
        );
        await waitFor(focusedSource);
        await waitFor(
          find.descendant(
            of: focusedSource,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is TransactionHistoryRow &&
                  widget.typeLabel == '배당' &&
                  widget.date == '2026-11-21',
            ),
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('transactions'),
            theme: AppTheme.light,
            home: const TransactionsPage(),
          ),
        );
        for (
          var attempt = 0;
          attempt < 40 && merges.evaluate().length != 2;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await tester.pump();
        }
        expect(merges, findsNWidgets(2));

        final payload = await db.buildDirtySyncPayload();
        await db.replaceLocalSyncData(Map<String, dynamic>.of(payload));
        final pulledSource = (await db.fetchHoldingByClientId(
          originalSource.clientId!,
        ))!;
        final pulledDestination = (await db.fetchHoldingByClientId(
          originalDestination.clientId!,
        ))!;
        expect(pulledSource.quantity, 0);
        final pulledLinks = pulledDestination.transactions.where(
          (item) => item.isHoldingMove,
        );
        expect(pulledLinks.map((item) => item.moveSourceHoldingId), [
          pulledSource.id,
          pulledSource.id,
        ]);

        final latestMoveMenu = find.descendant(
          of: merges.first,
          matching: find.byTooltip('거래 옵션'),
        );
        await tester.ensureVisible(latestMoveMenu);
        await tester.tap(latestMoveMenu);
        await tester.pumpAndSettle();
        await tester.tap(find.text('이동 되돌리기'));
        final confirmUndo = find.widgetWithText(FilledButton, '이동 취소');
        await waitFor(confirmUndo);
        await tester.pumpAndSettle();
        await tester.tap(confirmUndo);
        for (var attempt = 0; attempt < 40; attempt++) {
          await tester.pump();
          if ((await db.fetchHoldingById(pulledSource.id!))!.quantity == 2) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect((await db.fetchHoldingById(pulledSource.id!))!.quantity, 2);
        final undoRow = find.byWidgetPredicate(
          (widget) =>
              widget is TransactionHistoryRow && widget.typeLabel == '이동 취소',
        );
        await waitFor(undoRow);
        final undoMenu = find.descendant(
          of: undoRow,
          matching: find.byTooltip('거래 옵션'),
        );
        await tester.ensureVisible(undoMenu);
        await tester.tap(undoMenu);
        await tester.pumpAndSettle();
        await tester.tap(find.text('원래 이동 기록 보기'));
        await waitFor(find.text('원래 이동 기록'));
        expect((await db.fetchHoldingById(pulledSource.id!))!.quantity, 2);
        expect((await db.fetchHoldingById(pulledDestination.id!))!.quantity, 8);
      });
    },
  );
}

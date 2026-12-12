import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/portfolio/screens/daily_records_page.dart';
import 'package:moneyfy/features/portfolio/screens/snapshot_detail_page.dart';

void main() {
  testWidgets(
    'daily records page excludes hidden assets and opens older dates',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'moneyfy_dashboard_',
      );
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pathProvider,
        (_) async => directory.path,
      );
      addTearDown(() async {
        await AppDatabase.instance.close();
        messenger.setMockMethodCallHandler(pathProvider, null);
        directory.deleteSync(recursive: true);
      });

      await tester.runAsync(() async {
        final db = AppDatabase.instance;
        Future<int> createAsset() {
          return db.createAsset(
            assetType: '주식',
            title: '주식',
            alias: '주식',
            hidden: false,
            currencyCode: 'KRW',
            value: '0',
            change: '+0.0%',
            icon: Icons.account_balance_wallet_rounded,
            quantityLabel: '항목',
            quantityValue: '0개',
            averageLabel: '수익률',
            averageValue: '+0.0%',
            note: '',
          );
        }

        Future<void> insertSnapshot({
          required String date,
          required double valuation,
        }) async {
          await db.customStatement(
            '''
        INSERT INTO daily_portfolio_snapshots (
          snapshot_date,
          total_purchase_amount,
          total_valuation_amount,
          profit_amount,
          profit_rate,
          exchange_rate,
          created_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
      ''',
            [date, valuation, valuation, 0, 0, 1, '${date}T00:00:00'],
          );
        }

        final shown = await createAsset();
        final hidden = await createAsset();
        await db.updateAssetHidden(hidden, true);
        for (var i = 1; i <= 31; i++) {
          final date = '2026-05-${i.toString().padLeft(2, '0')}';
          await insertSnapshot(date: date, valuation: 1100);
          for (final (id, value) in [(shown, 100), (hidden, 1000)]) {
            await db.customStatement(
              """
          INSERT INTO daily_portfolio_snapshot_items(snapshot_id,asset_id,asset_title,total_purchase_amount,total_valuation_amount,profit_amount,profit_rate,holding_count)
          VALUES ((SELECT id FROM daily_portfolio_snapshots WHERE snapshot_date=?),?, '주식', ?, ?, 0,0,1)
        """,
              [date, id, value, value],
            );
          }
        }

        await db.saveSnapshotNote(
          snapshotDate: '2026-05-01',
          note: '기존 일별 기록 메모',
          markDirty: false,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: const Scaffold(body: DailyRecordsPage()),
          ),
        );
        Future<void> waitFor(Finder finder) async {
          for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          expect(finder, findsWidgets);
        }

        await waitFor(find.text('₩100'));
        expect(find.text('₩1,100'), findsNothing);
        expect(find.text('2026-05-31'), findsOneWidget);
        final first = find.text('2026-05-01');
        expect(first, findsNothing);
        final older = find.text('이전 기록');
        await tester.ensureVisible(older);
        await tester.pump();
        await tester.tap(older);
        await tester.pump();
        await waitFor(first);
        await waitFor(find.text('₩100'));
        await tester.ensureVisible(first);
        await tester.pump();
        await tester.tap(first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await waitFor(find.text('자산군별 구성'));
        expect(find.byType(SnapshotDetailPage), findsOneWidget);
        expect(find.text('기존 일별 기록 메모'), findsNothing);
        expect(find.byTooltip('메모 수정'), findsNothing);
        expect(find.byTooltip('메모 추가'), findsNothing);
        expect(await db.fetchSnapshotNote('2026-05-01'), '기존 일별 기록 메모');
      });
    },
  );
}

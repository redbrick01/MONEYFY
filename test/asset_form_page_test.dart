import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/portfolio/screens/forms/asset_form_page.dart';

void main() {
  testWidgets(
    'asset form creates cash accounts and preserves type when editing',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'moneyfy_asset_form_',
      );
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
      final db = AppDatabase.instance;
      addTearDown(() async {
        await db.close();
        messenger.setMockMethodCallHandler(channel, null);
        directory.deleteSync(recursive: true);
      });

      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          navigatorKey: navigator,
          home: const Scaffold(),
        ),
      );

      const expectedCurrencies = {
        '주식': ['KRW', 'USD'],
        '펀드': ['KRW', 'USD'],
        '코인': ['KRW'],
        '현금': ['KRW', 'USD'],
        '기타': ['KRW', 'USD'],
      };
      for (final entry in expectedCurrencies.entries) {
        await tester.runAsync(() async {
          final result = navigator.currentState!.push<bool>(
            MaterialPageRoute(builder: (_) => const AssetFormPage()),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(InkWell, entry.key));
          await tester.pump();

          await tester.tap(find.text('저장'));
          expect(await result.timeout(const Duration(seconds: 10)), isTrue);

          final asset = (await db.fetchAssets()).singleWhere(
            (asset) => asset.assetType == entry.key,
          );
          expect(
            asset.holdings.map((account) => account.currencyCode),
            entry.value,
          );
          for (final account in asset.holdings) {
            expect(account.isCashLike, isTrue);
            expect(account.quantity, 0);
          }
          await tester.pumpAndSettle();
        });
        expect(tester.takeException(), isNull);
      }

      await tester.runAsync(() async {
        final id = await db.createAsset(
          assetType: '채권',
          title: '기존 자산',
          alias: '기존 자산',
          hidden: false,
          currencyCode: 'USD',
          value: '0',
          change: '0%',
          icon: Icons.wallet,
          quantityLabel: '보유 채권',
          quantityValue: '',
          averageLabel: '수익률',
          averageValue: '',
          note: '',
        );
        final asset = (await db.fetchAssetById(id))!;
        final result = navigator.currentState!.push<bool>(
          MaterialPageRoute(builder: (_) => AssetFormPage(item: asset)),
        );
        await tester.pumpAndSettle();
        expect(find.text('자산 수정'), findsOneWidget);
        expect(find.text('자산군 타입'), findsNothing);
        await tester.enterText(find.byType(TextField).first, '이름 바꾼 자산');
        await tester.tap(find.text('저장'));
        expect(await result.timeout(const Duration(seconds: 10)), isTrue);

        final edited = (await db.fetchAssetById(id))!;
        expect(edited.displayName, '이름 바꾼 자산');
        expect(edited.assetType, '채권');
        expect(edited.currencyCode, 'USD');
        expect(edited.quantityLabel, '보유 채권');
        await tester.pumpAndSettle();
      });
    },
  );
}

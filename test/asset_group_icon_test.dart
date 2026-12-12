import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/portfolio/models/asset_group_icon.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/screens/forms/asset_form_page.dart';

void main() {
  test('all asset group icons survive a sync payload round trip', () async {
    var db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => db.close());
    expect(AssetGroupIcon.values, hasLength(16));
    expect(
      AssetGroupIcon.values.map((option) => option.icon.codePoint).toSet(),
      hasLength(16),
    );
    expect(
      AssetGroupIcon.values.map((option) => option.storageCodePoint).toSet(),
      hasLength(16),
    );
    expect(AssetGroupIcon.fromCodePoint(-1), AssetGroupIcon.other);
    for (final (previous, option) in [
      (Icons.description_rounded, AssetGroupIcon.bond),
      (Icons.flag_rounded, AssetGroupIcon.goal),
      (Icons.view_in_ar_rounded, AssetGroupIcon.digital),
      (Icons.widgets_outlined, AssetGroupIcon.other),
    ]) {
      expect(AssetGroupIcon.fromCodePoint(previous.codePoint), option);
      expect(
        AssetGroupIcon.codePointForStorage(option.icon),
        previous.codePoint,
      );
    }

    for (final option in AssetGroupIcon.values) {
      await db.createAsset(
        assetType: '주식',
        title: option.name,
        alias: '',
        hidden: false,
        currencyCode: 'KRW',
        value: '0',
        change: '',
        icon: option.icon,
        quantityLabel: '',
        quantityValue: '',
        averageLabel: '',
        averageValue: '',
        note: '',
      );
    }

    final payload = await db.buildDirtySyncPayload();
    final storedCodes = {
      for (final row in (payload['assets'] as List).whereType<Map>())
        row['title']: row['icon_code_point'],
    };
    expect(storedCodes, {
      for (final option in AssetGroupIcon.values)
        option.name: option.storageCodePoint,
    });
    await db.close();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.replaceLocalSyncData(Map<String, dynamic>.from(payload));
    final icons = {
      for (final asset in await db.fetchAssets()) asset.title: asset.icon,
    };
    expect(icons, {
      for (final option in AssetGroupIcon.values) option.name: option.icon,
    });
  });

  testWidgets(
    'asset form saves a custom icon and can restore the type default',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'moneyfy_asset_icon_',
      );
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pathProvider,
        (_) async => directory.path,
      );
      final db = AppDatabase.instance;
      var dbClosed = false;
      addTearDown(() async {
        if (!dbClosed) await db.close();
        messenger.setMockMethodCallHandler(pathProvider, null);
        directory.deleteSync(recursive: true);
        await tester.binding.setSurfaceSize(null);
      });

      await tester.binding.setSurfaceSize(const Size(360, 680));
      AssetItem? editing;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => AssetFormPage(item: editing),
                  ),
                ),
                child: const Text('자산 폼 열기'),
              ),
            ),
          ),
        ),
      );

      final open = find.text('자산 폼 열기');
      final picker = find.widgetWithText(OutlinedButton, '아이콘 변경');
      Finder preview(IconData icon) =>
          find.descendant(of: picker, matching: find.byIcon(icon));

      Future<void> saveForm() async {
        await tester.runAsync(() async {
          await tester.tap(find.text('저장'));
          for (
            var attempt = 0;
            attempt < 100 && open.evaluate().isEmpty;
            attempt++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump(const Duration(milliseconds: 20));
          }
        });
        await tester.pumpAndSettle();
        expect(open, findsOneWidget);
      }

      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(preview(AssetGroupIcon.stock.icon), findsOneWidget);
      await tester.ensureVisible(picker);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      final grid = tester.widget<GridView>(find.byType(GridView));
      expect(
        (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        4,
      );
      expect(grid.childrenDelegate.estimatedChildCount, 16);
      await tester.tap(find.text('저금통'));
      await tester.pumpAndSettle();
      expect(preview(AssetGroupIcon.savings.icon), findsOneWidget);

      final fundType = find.text('펀드');
      tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .jumpTo(0);
      await tester.pumpAndSettle();
      await tester.tap(fundType);
      await tester.pumpAndSettle();
      expect(preview(AssetGroupIcon.savings.icon), findsOneWidget);
      expect(tester.takeException(), isNull);
      await saveForm();

      final savedAsset = (await tester.runAsync(
        () async => (await db.fetchAssets()).single,
      ))!;
      editing = savedAsset;
      expect(savedAsset.assetType, '펀드');
      expect(savedAsset.icon, AssetGroupIcon.savings.icon);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(preview(AssetGroupIcon.savings.icon), findsOneWidget);

      await tester.tap(picker);
      await tester.pumpAndSettle();
      final reset = find.text('기본 아이콘으로 되돌리기');
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(preview(AssetGroupIcon.fund.icon), findsOneWidget);
      await saveForm();

      final updated = await tester.runAsync(
        () => db.fetchAssetById(savedAsset.id!),
      );
      expect(updated!.icon, AssetGroupIcon.fund.icon);

      await tester.pumpWidget(const SizedBox.shrink());
      final reopenedIcon = await tester.runAsync(() async {
        await db.close();
        dbClosed = true;
        final reopened = AppDatabase.forTesting(
          NativeDatabase(File('${directory.path}/moneyfy.sqlite')),
        );
        try {
          return (await reopened.fetchAssetById(savedAsset.id!))?.icon;
        } finally {
          await reopened.close();
        }
      });
      expect(reopenedIcon, AssetGroupIcon.fund.icon);
    },
  );
}

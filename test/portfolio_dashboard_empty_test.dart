import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/icons/app_icon.dart';
import 'package:moneyfy/components/panels/app_inner_panel.dart';
import 'package:moneyfy/components/separators/app_divider.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/features/portfolio/screens/portfolio_dashboard_page.dart';

void main() {
  testWidgets('empty dashboard keeps the summary and one add-assets button', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('moneyfy_dashboard_');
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
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: const PortfolioDashboardPage(),
        ),
      );
      final emptyAssets = find.text('자산이 아직 없어요');
      for (
        var attempt = 0;
        attempt < 60 &&
            (emptyAssets.evaluate().isEmpty ||
                find.text('총 자산').evaluate().isEmpty);
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }

      expect(find.text('총 자산'), findsOneWidget);
      expect(find.text('₩0'), findsWidgets);
      expect(emptyAssets, findsOneWidget);
      expect(find.widgetWithText(AppPrimaryButton, '자산 추가'), findsOneWidget);
      expect(find.text('자산을 추가해 시작해요'), findsNothing);
      expect(find.text('정렬'), findsNothing);
      expect(
        find.descendant(
          of: find.byTooltip('정렬'),
          matching: find.byIcon(VisualSpec.icon.sort),
        ),
        findsOneWidget,
      );
    });

    final semantics = tester.ensureSemantics();
    await tester.pump();
    final panel = find.widgetWithText(AppInnerPanel, '평가 손익');
    final divider = find.descendant(
      of: panel,
      matching: find.byType(AppDivider),
    );
    final downIcon = AppIcon.resolve(AppIconName.expandMore);
    final expand = find.descendant(
      of: panel,
      matching: find.widgetWithIcon(IconButton, downIcon),
    );
    final collapse = find.descendant(
      of: panel,
      matching: find.widgetWithIcon(
        IconButton,
        AppIcon.resolve(AppIconName.expandLess),
      ),
    );
    expect(find.text('전월 대비 증감'), findsNothing);
    expect(tester.getCenter(expand).dx, closeTo(tester.getCenter(panel).dx, 1));
    expect(
      tester.getSize(expand).height,
      greaterThanOrEqualTo(VisualSpec.icon.minTapTarget),
    );
    expect(
      tester.getBottomLeft(panel).dy - tester.getBottomLeft(expand).dy,
      inInclusiveRange(4, 6),
    );
    final chevron = find.descendant(
      of: expand,
      matching: find.byIcon(downIcon),
    );
    expect(
      tester.getTopLeft(chevron).dy - tester.getBottomLeft(divider).dy,
      inInclusiveRange(0, 8),
    );
    expect(tester.widget<IconButton>(expand).tooltip, isNull);
    expect(find.bySemanticsLabel('총 자산 상세 펼치기'), findsOneWidget);

    await tester.tap(expand);
    await tester.pumpAndSettle();
    expect(find.text('전월 대비 증감'), findsOneWidget);
    expect(find.text('전일 대비 증감'), findsOneWidget);
    expect(tester.widget<IconButton>(collapse).tooltip, isNull);
    expect(find.bySemanticsLabel('총 자산 상세 접기'), findsOneWidget);
    semantics.dispose();

    await tester.tap(collapse);
    await tester.pumpAndSettle();
    expect(find.text('전월 대비 증감'), findsNothing);
    expect(expand, findsOneWidget);

    await tester.fling(panel, const Offset(0, 60), 500);
    await tester.pumpAndSettle();
    expect(collapse, findsOneWidget);

    await tester.fling(panel, const Offset(0, -60), 500);
    await tester.pumpAndSettle();
    expect(expand, findsOneWidget);

    final sortButton = find.byTooltip('정렬');
    final addButton = find.byTooltip('자산 추가');
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final width in [360.0, 390.0, 430.0]) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      await tester.pumpAndSettle();
      await tester.ensureVisible(sortButton);
      for (final (button, glyph) in [
        (sortButton, VisualSpec.icon.sort),
        (addButton, VisualSpec.icon.add),
      ]) {
        final icon = find.descendant(of: button, matching: find.byIcon(glyph));
        expect(tester.widget<Icon>(icon).size, VisualSpec.icon.sizeSmall);
        expect(
          tester.getSize(button).shortestSide,
          greaterThanOrEqualTo(VisualSpec.icon.minTapTarget),
        );
      }
      expect(tester.getCenter(sortButton).dy, tester.getCenter(addButton).dy);
      expect(tester.takeException(), isNull);
    }
  });
}

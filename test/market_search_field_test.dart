import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/components/forms/market_search_field.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/design_system/spec.dart';

void main() {
  testWidgets(
    'local matches appear first and stale quotes cannot replace a newer search',
    (tester) async {
      final first = Completer<List<String>>();
      final second = Completer<List<String>>();
      final controller = TextEditingController();
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: MarketSearchField<String>(
              controller: controller,
              label: '검색',
              localSearch: (query) => ['local $query'],
              verify: (query, _) => query == 'A' ? first.future : second.future,
              itemBuilder: (_, item) => Text(item),
              onEdited: () {},
              onSelected: (item) => selected = item,
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      final searchIcon = find.byIcon(VisualSpec.icon.search);
      expect(tester.widget<Icon>(searchIcon).size, VisualSpec.icon.sizeSmall);
      expect(find.byTooltip('검색어 지우기'), findsNothing);
      await tester.tap(field);
      await tester.pumpAndSettle();
      for (final query in ['A', 'B']) {
        await tester.enterText(field, query);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump();
        expect(find.text('local $query'), findsOneWidget);
        expect(
          find.descendant(
            of: field,
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
      }
      first.complete(['stale quote']);
      await tester.pump();
      expect(find.text('stale quote'), findsNothing);
      second.complete(['verified B']);
      await tester.pumpAndSettle();
      final clear = find.byTooltip('검색어 지우기');
      final clearIcon = find.descendant(
        of: clear,
        matching: find.byIcon(VisualSpec.icon.close),
      );
      expect(tester.widget<Icon>(clearIcon).size, VisualSpec.icon.sizeSmall);
      expect(
        tester.getSize(clear).shortestSide,
        greaterThanOrEqualTo(VisualSpec.icon.minTapTarget),
      );
      await tester.tap(find.text('verified B'));
      await tester.pumpAndSettle();
      expect(selected, 'verified B');
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets('failed market search can be retried and cleared', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    var attempts = 0;
    var edits = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: MarketSearchField<String>(
            controller: controller,
            label: '종목 검색',
            localSearch: (_) => [],
            verify: (query, _) async {
              if (++attempts == 1) throw StateError('Search unavailable');
              return ['verified $query'];
            },
            itemBuilder: (_, item) => Text(item),
            onEdited: () => edits++,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'AAPL');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    await tester.pumpAndSettle();

    final retry = find.widgetWithText(TextButton, '다시 시도');
    expect(attempts, 1);
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('verified AAPL'), findsOneWidget);
    expect(retry, findsNothing);

    final clear = find.byTooltip('검색어 지우기');
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(edits, 2);
    expect(find.text('verified AAPL'), findsNothing);
    expect(clear, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

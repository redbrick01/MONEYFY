import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/shell/screens/target_allocation_sheet.dart';

void main() {
  testWidgets('target allocation sheet uses compact footer with keyboard', (
    tester,
  ) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);

    Map<int, double>? saved;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () {
                  showTargetAllocationSheet(
                    context: context,
                    entries: const [
                      TargetAllocationEntry(
                        assetId: 1,
                        label: 'ISA',
                        currentRatio: 50,
                      ),
                      TargetAllocationEntry(
                        assetId: 2,
                        label: '코인',
                        currentRatio: 0,
                      ),
                    ],
                    targets: const {},
                    onSave: (ratios) async {
                      saved = ratios;
                    },
                  );
                },
                child: const Text('open'),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('저장'), findsOneWidget);
    expect(find.text('취소'), findsOneWidget);
    expect(find.text('합계가 100%여야 저장할 수 있어요.'), findsNothing);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.first).controller!.text, '0.0');
    await tester.enterText(fields.first, '80');
    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fields.first).controller!.text, '0.0');
    await tester.enterText(fields.first, '80');
    await tester.enterText(fields.last, '20');
    await tester.pumpAndSettle();
    expect(find.text('저장할 수 있어요.'), findsOneWidget);
    await tester.tap(find.text('저장'));
    await tester.pumpAndSettle();
    expect(saved, {1: 80, 2: 20});
  });
}

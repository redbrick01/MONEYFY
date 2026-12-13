import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/feedback/app_snackbar.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/features/demo/demo_session.dart';
import 'package:moneyfy/navigation/moneyfy_routes.dart';

enum _Action { start, reset, exit }

Future<void> _changeDemo(BuildContext context, _Action action) async {
  if (action != _Action.start) {
    final reset = action == _Action.reset;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(reset ? '체험 데이터를 초기화할까요?' : '체험을 종료할까요?'),
        content: Text(
          reset
              ? '체험 중 변경한 내용이 사라지고 처음의 예시 데이터로 돌아갑니다.'
              : '체험 중 변경한 내용은 저장되지 않습니다. 기존 계정의 기록은 그대로 유지됩니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(reset ? '초기화' : '체험 종료'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final router = GoRouter.maybeOf(context);
  final overlay = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(
          action == _Action.exit ? '체험을 종료하고 있어요' : '체험 데이터를 준비하고 있어요',
        ),
        content: const LinearProgressIndicator(),
      ),
    ),
  );
  navigator.push(overlay);
  try {
    if (action == _Action.exit) {
      await DemoSession.end();
    } else {
      await DemoSession.start();
    }
    if (overlay.isActive) navigator.removeRoute(overlay);
    if (router != null) {
      router.go(
        action == _Action.exit ? MoneyfyRoutePaths.my : MoneyfyRoutePaths.home,
      );
    } else if (navigator.mounted) {
      navigator.popUntil((route) => route.isFirst);
    }
  } catch (e) {
    if (overlay.isActive) navigator.removeRoute(overlay);
    if (navigator.mounted) {
      AppSnackBar.showError(navigator.context, '체험 모드를 전환하지 못했어요. 다시 시도해 주세요.');
    }
  }
}

class DemoButton extends StatelessWidget {
  const DemoButton({super.key, this.enabled = true});
  final bool enabled;
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      AppSecondaryButton(
        label: '체험 계정으로 시작하기',
        onPressed: enabled ? () => _changeDemo(context, _Action.start) : null,
      ),
      SizedBox(height: context.spacing.xs),
      Text(
        '회원가입 없이 6개월간의 예시 투자 내역을 둘러보세요.',
        style: context.typography.meta,
        textAlign: TextAlign.center,
      ),
    ],
  );
}

class DemoSettings extends StatelessWidget {
  const DemoSettings({super.key});
  @override
  Widget build(BuildContext context) => SectionCard(
    title: '체험 계정',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '6개월간의 예시 투자 내역입니다. 거래와 목표 비중을 자유롭게 바꿔 보세요.',
          style: context.typography.body,
        ),
        SizedBox(height: context.spacing.sm),
        Text(
          '시세와 뉴스는 예시입니다. 변경사항은 서버에 전송되지 않으며 체험을 종료하거나 앱을 완전히 닫으면 사라져요.',
          style: context.typography.meta,
        ),
        SizedBox(height: context.spacing.md),
        AppSecondaryButton(
          label: '체험 데이터 초기화',
          onPressed: () => _changeDemo(context, _Action.reset),
        ),
        SizedBox(height: context.spacing.sm),
        AppPrimaryButton(
          label: '체험 종료',
          onPressed: () => _changeDemo(context, _Action.exit),
        ),
      ],
    ),
  );
}

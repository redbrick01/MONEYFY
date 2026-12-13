import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/feedback/app_snackbar.dart';
import 'package:moneyfy/db/app_database.dart';
import 'mcp_install_prompt.dart';
import 'mcp_session.dart';
import 'mcp_confirmation_dialog.dart';

class McpSettings extends StatelessWidget {
  const McpSettings({super.key, this.controller});
  final McpSession? controller;
  McpSession get session => controller ?? McpSession.instance;

  Future<void> _copy(BuildContext context) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final demo = AppDatabase.isDemo;
    final db = AppDatabase.instance;
    final prompt = mcpInstallPrompt(demo: demo);
    if (!session.enabled) {
      await session.enable(
        (preview) => confirmMcpTransaction(navigator, preview),
        allowAccess: () => confirmMcpAccess(navigator),
      );
    }
    if (!context.mounted || !identical(db, AppDatabase.instance)) return;
    if (!session.enabled) {
      AppSnackBar.showError(context, session.error ?? '연결을 준비하지 못했어요.');
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: prompt));
    } on PlatformException {
      await session.disable();
      if (context.mounted) {
        AppSnackBar.showError(context, '복사하지 못했어요. 다시 시도해 주세요.');
      }
      return;
    }
    if (!context.mounted) return;
    AppSnackBar.showSuccess(
      context,
      '설치 프롬프트를 복사했어요. 사용하는 AI에 붙여넣으세요.',
      hasFloatingNavInset: true,
      actionLabel: '연동 끄기',
      onAction: session.disable,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => Tooltip(
      message: 'AI에 붙여넣을 MCP 설치 프롬프트를 복사합니다.',
      child: AppSecondaryButton(
        label: 'MCP 연동',
        icon: Icons.copy_rounded,
        onPressed: session.busy ? null : () => _copy(context),
      ),
    ),
  );
}

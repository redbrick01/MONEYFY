import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/demo/demo_session.dart';
import 'package:moneyfy/features/mcp/mcp_session.dart';
import 'package:moneyfy/features/mcp/mcp_install_prompt.dart';
import 'package:moneyfy/features/mcp/mcp_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'MCP prompt contains a portable stdio config even with spaces and quotes',
    () {
      const path = '/Applications/My "Moneyfy".app/Contents';
      final prompt = mcpInstallPrompt(
        demo: false,
        windows: false,
        executable: '$path/MacOS/Moneyfy',
      );
      final config = jsonDecode(
        prompt.split('\n').singleWhere((line) => line.startsWith('{')),
      );
      final server = config['mcpServers']['moneyfy-app'];
      expect(server['command'], 'node');
      expect(server['args'], [
        '$path/Frameworks/App.framework/Resources/flutter_assets/tools/moneyfy-mcp/server.mjs',
        '--app',
      ]);
      expect(prompt, contains('demo=false'));
      expect(prompt, isNot(contains('codex mcp add')));
    },
  );
  test(
    'Windows prompt uses the extracted app folder and preserves Korean paths',
    () {
      const dir = r'C:\Users\홍길동\My Apps\Moneyfy';
      final prompt = mcpInstallPrompt(
        demo: true,
        windows: true,
        executable: dir + r'\moneyfy.exe',
      );
      final config = jsonDecode(
        prompt.split('\n').singleWhere((line) => line.startsWith('{')),
      );
      expect(config['mcpServers']['moneyfy-app']['args'], [
        dir + r'\data\flutter_assets\tools\moneyfy-mcp\server.mjs',
        '--app',
      ]);
      expect(prompt, contains('Windows'));
      expect(prompt, isNot(contains('Mac')));
    },
  );
  testWidgets(
    'a single tap copies a demo setup prompt without the session secret',
    (t) async {
      final messenger = t.binding.defaultBinaryMessenger;
      final session = McpSession();
      String? clipboard;
      String? token;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = call.arguments['text'];
        }
        return null;
      });
      messenger.setMockMethodCallHandler(McpSession.channel, (call) async {
        token = call.arguments == null
            ? null
            : jsonDecode(call.arguments)['token'];
        return null;
      });
      addTearDown(() async {
        await session.disable();
        await DemoSession.end();
        messenger.setMockMethodCallHandler(McpSession.channel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
      await t.runAsync(() async {
        await DemoSession.start();
        await t.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: Scaffold(body: McpSettings(controller: session)),
          ),
        );
        expect(find.byType(Switch), findsNothing);
        await t.tap(find.text('MCP 연동'));
        for (var i = 0; i < 100 && clipboard == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await t.pump();
        }
        await t.pump(const Duration(milliseconds: 400));
        expect(token, isNotNull);
        expect(clipboard, contains('get_status'));
        expect(clipboard, contains('demo=true'));
        expect(clipboard, isNot(contains(token!)));
        expect(clipboard, isNot(contains('생활비 통장')));
        await t.tap(find.text('연동 끄기'));
        await t.pump();
        expect(session.enabled, false);
        await t.pumpWidget(const SizedBox());
      });
    },
  );
}

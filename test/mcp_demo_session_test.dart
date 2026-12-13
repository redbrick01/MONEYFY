import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/demo/demo_session.dart';
import 'package:moneyfy/features/mcp/mcp_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Codex client uses only the enabled demo, confirms writes and revokes on reset',
    () async {
      final home = Directory.systemTemp.createTempSync('moneyfy-mcp-');
      final file = File(
        Platform.isWindows
            ? '${home.path}/MONEYFY/mcp-session.json'
            : '${home.path}/Library/Containers/com.example.moneyfy/Data/Documents/.moneyfy-mcp-session.json',
      );
      file.parent.createSync(recursive: true);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(McpSession.channel, (call) async {
        if (call.arguments == null) {
          if (file.existsSync()) file.deleteSync();
        } else {
          file.writeAsStringSync(call.arguments as String);
        }
        return null;
      });
      final session = McpSession(
        windowsData: Platform.isWindows ? home.path : null,
      );
      addTearDown(() async {
        await session.disable();
        await DemoSession.end();
        messenger.setMockMethodCallHandler(McpSession.channel, null);
        home.deleteSync(recursive: true);
      });
      Future<Map> call(
        String name, [
        Map args = const {},
        bool denied = false,
      ]) async {
        final process = await Process.start(
          'node',
          [
            Platform.environment['MONEYFY_TEST_SERVER'] ??
                'tools/moneyfy-mcp/server.mjs',
            '--app',
          ],
          environment: {
            'HOME': home.path,
            'LOCALAPPDATA': home.path,
            'USERPROFILE': home.path,
          },
        );
        final output = process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .toList();
        final errors = process.stderr.transform(utf8.decoder).join();
        for (final message in [
          {
            'id': 1,
            'method': 'initialize',
            'params': {
              'protocolVersion': '2025-03-26',
              'capabilities': {},
              'clientInfo': {'name': 'test', 'version': '1'},
            },
          },
          {'method': 'notifications/initialized'},
          {
            'id': 2,
            'method': 'tools/call',
            'params': {'name': name, 'arguments': args},
          },
        ]) {
          process.stdin.writeln(jsonEncode({'jsonrpc': '2.0', ...message}));
        }
        await process.stdin.close();
        expect(await process.exitCode, 0, reason: await errors);
        final result = jsonDecode((await output).last)['result'];
        expect(result['isError'] == true, denied, reason: result.toString());
        return denied ? {} : jsonDecode(result['content'][0]['text']) as Map;
      }

      await DemoSession.start();
      expect((await call('get_status'))['bridge_connected'], false);
      bool approve = false;
      int confirmations = 0;
      Future<bool> confirm(Map preview) async {
        expect(preview['demo'], true);
        confirmations++;
        return approve;
      }

      await session.enable(confirm);
      expect(session.enabled, true, reason: session.error);
      final status = await call('get_status');
      expect(status['demo'], true);
      expect(status['logged_in'], false);
      expect(status['data_ready'], true);
      expect((await call('get_portfolio_summary'))['found'], true);
      final db = AppDatabase.instance;
      final account = (await db.select(db.cashAccounts).get()).firstWhere(
        (c) => c.name == '생활비 통장',
      );
      final args = {
        'holding_id': -account.id,
        'request_id': 'demo_test_101',
        'name': '입금 테스트',
        'date': DateTime.now().toIso8601String().substring(0, 10),
        'type': '입금',
        'amount': 10000,
      };
      await call('create_transaction', args, true);
      expect((await db.select(db.transactionEvents).get()).length, 84);
      approve = true;
      final result = await call('create_transaction', args);
      expect(result['status'], 'demo_only');
      expect(result['supabase_synced'], isNull);
      await call('create_transaction', args);
      expect(confirmations, 2);
      expect((await db.select(db.transactionEvents).get()).length, 85);
      await call('retry_sync', {'request_id': 'demo_test_101'}, true);
      final first = file.readAsStringSync();
      await session.enable(confirm);
      final second = file.readAsStringSync();
      expect(jsonDecode(first)['token'] == jsonDecode(second)['token'], false);
      file.writeAsStringSync(first);
      expect((await call('get_status'))['bridge_connected'], false);
      file.writeAsStringSync(second);
      await DemoSession.start();
      expect(session.enabled, false);
      expect((await call('get_status'))['bridge_connected'], false);
      await session.enable(confirm);
      await DemoSession.end();
      expect(session.enabled, false);
      expect((await call('get_status'))['bridge_connected'], false);
    },
  );
}

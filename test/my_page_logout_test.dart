import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/account/screens/my_page.dart';
import 'package:moneyfy/features/auth/screens/login_page.dart';
import 'package:moneyfy/features/auth/services/app_data_lifecycle_service.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';
import 'package:moneyfy/navigation/moneyfy_router.dart';
import 'package:moneyfy/navigation/moneyfy_routes.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  testWidgets('login works as soon as My displays it after logout', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(390, 353));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const url = 'https://moneyfy.test';
    const codec = StringCodec();
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final directory = Directory.systemTemp.createTempSync('moneyfy_logout_');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      pathProvider,
      (_) async => directory.path,
    );
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      return codec.decodeMessage(message) == 'assets/config.json'
          ? codec.encodeMessage(
              '{"SUPABASE_URL":"$url","SUPABASE_ANON_KEY":"test-key"}',
            )
          : null;
    });

    final supabase = await Supabase.initialize(
      url: url,
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        expect(request.url.path, '/auth/v1/logout');
        return http.Response('', 204);
      }),
    );
    addTearDown(() async {
      await supabase.dispose();
      messenger.setMockMessageHandler('flutter/assets', null);
    });
    await AuthService.initialize();
    await supabase.client.auth.recoverSession(
      '{"access_token":"e30.e30.test","token_type":"bearer",'
      '"user":{"id":"logout-test-user","email":"test@example.com"}}',
    );
    await tester.runAsync(AppDatabase.instance.fetchLatestExchangeRate);
    AppDataLifecycleService.beginReplacement(message: '계정 데이터 확인 중');
    final router = buildMoneyfyRouter(
      initialLocation: MoneyfyRoutePaths.my,
      useStartupGate: false,
    );
    addTearDown(() async {
      router.dispose();
      AppDataLifecycleService.resetForTesting();
      await AppDatabase.instance.close();
      messenger.setMockMethodCallHandler(pathProvider, null);
      directory.deleteSync(recursive: true);
    });
    await tester.pumpWidget(
      MaterialApp.router(theme: AppTheme.light, routerConfig: router),
    );

    final logout = find.text('로그아웃');
    final myScroll = find.descendant(
      of: find.byType(MyPage),
      matching: find.byType(Scrollable),
    );
    final scroll = tester.state<ScrollableState>(myScroll).position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pump();
    await tester.tap(logout);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(AppDestructiveButton, '로그아웃'));
    await tester.pump();

    final login = find.widgetWithText(AppPrimaryButton, '로그인');
    for (var frame = 0; frame < 30 && login.evaluate().isEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 16));
    expect(login.hitTestable(), findsOneWidget);
    await tester.tap(login);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(LoginPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

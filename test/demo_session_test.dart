import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/analysis/services/company_news_summary_service.dart';
import 'package:moneyfy/features/analysis/services/market_news_summary_service.dart';
import 'package:moneyfy/features/auth/services/app_data_lifecycle_service.dart';
import 'package:moneyfy/features/demo/demo_session.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'package:moneyfy/navigation/moneyfy_router.dart';
import 'package:moneyfy/navigation/moneyfy_routes.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'guest can try, edit, reset, and leave without changing their own ledger',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final dir = Directory.systemTemp.createTempSync('moneyfy-guest-');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
      SharedPreferences.setMockInitialValues({});
      final personal = AppDatabase.instance;
      final router = buildMoneyfyRouter(
        initialLocation: MoneyfyRoutePaths.home,
        useStartupGate: false,
      );
      addTearDown(() async {
        router.dispose();
        await DemoSession.end();
        await personal.close();
        messenger.setMockMethodCallHandler(channel, null);
        dir.deleteSync(recursive: true);
      });
      await t.runAsync(() async {
        Future<void> waitFor(String label) async {
          for (int i = 0; i < 240 && find.text(label).evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
            await t.pump(const Duration(milliseconds: 50));
          }
          expect(find.text(label), findsWidgets);
          for (int i = 0; i < 6; i++) {
            await t.pump(const Duration(milliseconds: 100));
          }
        }

        Future<void> tap(String label) async {
          await waitFor(label);
          final button = find.text(label).last;
          await t.ensureVisible(button);
          await t.pump();
          await t.tap(button);
          await t.pump();
        }

        await t.pumpWidget(
          MaterialApp.router(theme: AppTheme.light, routerConfig: router),
        );
        await tap('체험 계정으로 시작하기');
        await waitFor('체험 관리');
        final demo = AppDatabase.instance;
        expect(demo, isNot(same(personal)));
        expect(await demo.localDataOwner(), DemoSession.owner);
        expect(SyncService.instance.canSync, isFalse);
        expect(await SyncService.instance.syncNow(), isFalse);
        final days = await demo.fetchAllPortfolioSnapshots();
        expect(days.length, 182);
        expect(
          days.last.snapshotDate,
          DateTime.now().toIso8601String().substring(0, 10),
        );
        expect(days.last.totalValuationAmount, 16160038);
        expect(
          (await demo.fetchAssetAllocationTargets()).values.reduce(
            (a, b) => a + b,
          ),
          100,
        );
        expect((await demo.select(demo.holdings).get()).length, 12);
        expect(await demo.fetchLedgerStateParityIssues(), isEmpty);
        final apple = (await demo.select(demo.holdings).get()).singleWhere(
          (h) => h.symbol == 'AAPL',
        );
        final closes = await MarketDataService.instance.fetchDailyCloses(
          (await demo.fetchHoldingById(apple.id))!,
          from: DateTime.parse(days.first.snapshotDate),
          through: DateTime.parse(days.last.snapshotDate),
        );
        expect(closes.last.price, 200);
        expect((await fetchMarketReport()).found, isTrue);
        expect(
          (await fetchHoldingNews(
            owner: DemoSession.owner,
            symbol: 'AAPL',
          )).single.symbol,
          'AAPL',
        );
        await waitFor('₩16,160,038');
        final cash = (await demo.select(demo.cashAccounts).get()).firstWhere(
          (c) => c.name == '생활비 통장',
        );
        await demo.createTransaction(
          assetId: cash.assetId,
          holdingId: -cash.id,
          date: days.last.snapshotDate,
          type: '입금',
          name: '체험 입금',
          amount: '10000',
          quantity: '',
        );
        expect((await demo.select(demo.transactionEvents).get()).length, 85);
        await tap('체험 관리');
        await tap('체험 데이터 초기화');
        await tap('초기화');
        await waitFor('체험 관리');
        final reset = AppDatabase.instance;
        expect(reset, isNot(same(demo)));
        expect((await reset.select(reset.transactionEvents).get()).length, 84);
        await tap('체험 관리');
        await tap('체험 종료');
        await tap('취소');
        expect(AppDatabase.isDemo, isTrue);
        await tap('체험 종료');
        await tap('체험 종료');
        await waitFor('체험 계정으로 시작하기');
        expect(AppDatabase.instance, same(personal));
        expect(await personal.hasLocalCoreData(), isFalse);
        router.go(MoneyfyRoutePaths.home);
        await waitFor('₩0');
        expect(find.text('₩16,160,038'), findsNothing);
        router.push<void>(MoneyfyRoutePaths.login);
        await waitFor('회원가입');
        await tap('체험 계정으로 시작하기');
        await waitFor('체험 관리');
        expect(find.text('회원가입'), findsNothing);
        await t.pumpWidget(const SizedBox());
        await DemoSession.end();
        await personal.assignLocalDataOwner('private');
        await personal.createAsset(
          assetType: '현금',
          title: '개인 통장',
          alias: '',
          hidden: false,
          currencyCode: 'KRW',
          value: '0',
          change: '',
          icon: Icons.wallet,
          quantityLabel: '',
          quantityValue: '',
          averageLabel: '',
          averageValue: '',
          note: '',
        );
        final before = await personal.buildDirtySyncPayload();
        AppDataLifecycleService.beginReplacement(message: '잠금');
        await DemoSession.start();
        await DemoSession.end();
        expect(AppDataLifecycleService.state.value.message, '잠금');
        expect(await personal.localDataOwner(), 'private');
        expect(await personal.buildDirtySyncPayload(), before);
      });
    },
  );
}

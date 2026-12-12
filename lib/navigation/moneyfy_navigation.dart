import 'package:flutter/material.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';
import 'package:go_router/go_router.dart';

import 'package:moneyfy/features/portfolio/screens/asset_detail_page.dart';
import 'package:moneyfy/features/portfolio/screens/cash_account_detail_page.dart';
import 'package:moneyfy/features/portfolio/screens/forms/asset_form_page.dart';
import 'package:moneyfy/features/portfolio/screens/forms/cash_account_form_page.dart';
import 'package:moneyfy/features/transactions/screens/forms/cash_transaction_form_page.dart';
import 'package:moneyfy/features/transactions/screens/forms/transaction_form_page.dart';
import 'package:moneyfy/features/portfolio/screens/holding_detail_page.dart';
import 'package:moneyfy/features/auth/screens/login_page.dart';
import 'package:moneyfy/features/portfolio/screens/daily_records_page.dart';
import 'package:moneyfy/features/auth/screens/signup_page.dart';
import 'moneyfy_routes.dart';

extension MoneyfyNavigation on BuildContext {
  Future<bool?> openAssetCreate() {
    if (!_hasRouter) {
      return Navigator.of(this).push<bool>(
        MaterialPageRoute(
          settings: const RouteSettings(name: MoneyfyRoutePaths.assetCreate),
          builder: (_) => const AssetFormPage(),
        ),
      );
    }
    return push<bool>(MoneyfyRoutePaths.assetCreate);
  }

  Future<bool?> openAssetBuyCreate({required int assetId}) {
    if (!_hasRouter) {
      return Navigator.of(this).push<bool>(
        MaterialPageRoute(
          settings: RouteSettings(
            name: MoneyfyRoutePaths.assetBuyCreate(assetId),
          ),
          builder: (_) => TransactionFormPage(
            assetId: assetId,
            holdingId: null,
            assetBuyMode: true,
          ),
        ),
      );
    }
    return push<bool>(MoneyfyRoutePaths.assetBuyCreate(assetId));
  }

  Future<bool?> openHoldingCreate({required int assetId}) {
    return openAssetBuyCreate(assetId: assetId);
  }

  Future<bool?> openCashAccountCreate({required int assetId}) {
    if (!_hasRouter) {
      return Navigator.of(this).push<bool>(
        MaterialPageRoute(
          settings: RouteSettings(
            name: MoneyfyRoutePaths.cashAccountCreate(assetId),
          ),
          builder: (_) => CashAccountFormPage(assetId: assetId),
        ),
      );
    }
    return push<bool>(MoneyfyRoutePaths.cashAccountCreate(assetId));
  }

  Future<bool?> openTransactionCreate({
    required int assetId,
    required int holdingId,
    String? holdingClientId,
    String? defaultName,
    String? defaultType,
    bool lockHolding = false,
  }) {
    if (!_hasRouter) {
      return Navigator.of(this).push<bool>(
        MaterialPageRoute(
          settings: RouteSettings(
            name: MoneyfyRoutePaths.transactionCreate(holdingId),
          ),
          builder: (_) => TransactionFormPage(
            assetId: assetId,
            holdingId: holdingId,
            holdingClientId: holdingClientId,
            defaultName: defaultName,
            defaultType: defaultType,
            lockHolding: lockHolding,
          ),
        ),
      );
    }
    return push<bool>(
      MoneyfyRoutePaths.transactionCreateWithArgs(
        assetId: assetId,
        holdingId: holdingId,
        holdingClientId: holdingClientId,
        defaultName: defaultName,
        defaultType: defaultType,
        lockHolding: lockHolding,
      ),
    );
  }

  Future<bool?> openCashTransactionCreate({
    required int assetId,
    required int holdingId,
    String? holdingClientId,
    String? defaultName,
    String? defaultType,
  }) {
    if (!_hasRouter) {
      return Navigator.of(this).push<bool>(
        MaterialPageRoute(
          settings: RouteSettings(
            name: MoneyfyRoutePaths.cashTransactionCreate(holdingId),
          ),
          builder: (_) => CashTransactionFormPage(
            assetId: assetId,
            holdingId: holdingId,
            holdingClientId: holdingClientId,
            defaultName: defaultName,
            defaultType: defaultType,
          ),
        ),
      );
    }
    return push<bool>(
      MoneyfyRoutePaths.cashTransactionCreateWithArgs(
        assetId: assetId,
        holdingId: holdingId,
        holdingClientId: holdingClientId,
        defaultName: defaultName,
        defaultType: defaultType,
      ),
    );
  }

  Future<void> openAssetDetail(AssetDetailRouteArgs args) {
    if (!_hasRouter) {
      return Navigator.of(this).push(
        MaterialPageRoute<void>(
          settings: RouteSettings(
            name: MoneyfyRoutePaths.assetDetail(args.assetId),
            arguments: args,
          ),
          builder: (_) => AssetDetailPage(
            assetId: args.assetId,
            assetClientId: args.assetClientId,
          ),
        ),
      );
    }
    return push<void>(
      MoneyfyRoutePaths.assetDetailWithClientId(
        args.assetId,
        args.assetClientId,
      ),
    );
  }

  Future<void> openHoldingDetail(HoldingDetailRouteArgs args) {
    final holding = args.initialHolding;
    if (holding != null &&
        holding.id == args.holdingId &&
        !args.focusHistory &&
        (args.holdingClientId == null ||
            args.holdingClientId == holding.clientId)) {
      args = HoldingDetailRouteArgs(
        holdingId: args.holdingId,
        holdingClientId: args.holdingClientId,
        initialHolding: holding,
        quoteReads: MarketDataService.instance.startDetailReads(holding),
      );
    }
    if (!_hasRouter) {
      return Navigator.of(this).push(
        MaterialPageRoute<void>(
          settings: RouteSettings(
            name: MoneyfyRoutePaths.holdingDetail(args.holdingId),
            arguments: args,
          ),
          builder: (_) => HoldingDetailPage(
            holdingId: args.holdingId,
            holdingClientId: args.holdingClientId,
            initialHolding: args.initialHolding,
            initialReads: args.quoteReads,
            focusHistory: args.focusHistory,
          ),
        ),
      );
    }
    return push<void>(
      MoneyfyRoutePaths.holdingDetailWithClientId(
        args.holdingId,
        args.holdingClientId,
        focusHistory: args.focusHistory,
      ),
      extra: args,
    );
  }

  Future<void> openCashAccountDetail(CashAccountDetailRouteArgs args) {
    if (!_hasRouter) {
      return Navigator.of(this).push(
        MaterialPageRoute<void>(
          settings: RouteSettings(
            name: MoneyfyRoutePaths.cashAccountDetail(args.holdingId),
            arguments: args,
          ),
          builder: (_) => CashAccountDetailPage(
            holdingId: args.holdingId,
            holdingClientId: args.holdingClientId,
          ),
        ),
      );
    }
    return push<void>(
      MoneyfyRoutePaths.cashAccountDetailWithClientId(
        args.holdingId,
        args.holdingClientId,
      ),
    );
  }

  Future<void> openDailyRecords() {
    if (!_hasRouter) {
      return Navigator.of(this).push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: MoneyfyRoutePaths.dailyRecords),
          builder: (_) => const DailyRecordsPage(),
        ),
      );
    }
    return push<void>(MoneyfyRoutePaths.dailyRecords);
  }

  Future<void> openLogin() {
    if (!_hasRouter) {
      return Navigator.of(this).push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: MoneyfyRoutePaths.login),
          builder: (_) => const LoginPage(),
        ),
      );
    }
    return push<void>(MoneyfyRoutePaths.login);
  }

  Future<void> openSignup() {
    if (!_hasRouter) {
      return Navigator.of(this).push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: MoneyfyRoutePaths.signup),
          builder: (_) => const SignupPage(),
        ),
      );
    }
    return push<void>(MoneyfyRoutePaths.signup);
  }

  bool get _hasRouter => GoRouter.maybeOf(this) != null;
}

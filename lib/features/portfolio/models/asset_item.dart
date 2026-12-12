import 'package:flutter/material.dart';

import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/utils/number_formatters.dart';

class TransactionFlowCategory {
  const TransactionFlowCategory._();

  static const String internal = 'internal';
  static const String externalDeposit = 'external_deposit';
  static const String externalWithdrawal = 'external_withdrawal';

  static String normalize(String? value) {
    return switch (value?.trim()) {
      externalDeposit => externalDeposit,
      externalWithdrawal => externalWithdrawal,
      _ => internal,
    };
  }
}

class TransactionItem {
  const TransactionItem({
    this.id,
    this.clientId,
    this.assetId,
    this.assetTitle,
    this.holdingId,
    required this.date,
    this.lastModifiedAt,
    required this.type,
    required this.name,
    this.memo = '',
    required this.amount,
    required this.quantity,
    this.unitPrice,
    this.quantityValue,
    this.grossAmount,
    this.cashFlowAmount,
    this.realizedProfitAmount,
    this.realizedProfitSource = 'auto',
    this.fxRate,
    this.ledgerEventId,
    this.ledgerLineId,
    this.ledgerKind,
    this.ledgerAction,
    this.legacySourceTable,
    this.legacySourceId,
    this.counterpartyHoldingId,
    this.moveSourceHoldingId,
    this.moveSourceHoldingClientId,
    this.relatedMoveClientId,
    this.moveReversed = false,
    this.includeInCalculations = true,
    this.flowCategory = TransactionFlowCategory.internal,
  });

  final int? id;
  final String? clientId;
  final int? assetId;
  final String? assetTitle;
  final int? holdingId;
  final String date;
  final String? lastModifiedAt;
  final String type;
  final String name;
  final String memo;
  final String amount;
  final String quantity;
  final double? unitPrice;
  final double? quantityValue;
  final double? grossAmount;
  final double? cashFlowAmount;
  final double? realizedProfitAmount;
  final String realizedProfitSource;
  final double? fxRate;
  final int? ledgerEventId;
  final int? ledgerLineId;
  final String? ledgerKind;
  final String? ledgerAction;
  final String? legacySourceTable;
  final int? legacySourceId;
  final int? counterpartyHoldingId;
  final int? moveSourceHoldingId;
  final String? moveSourceHoldingClientId;
  final String? relatedMoveClientId;
  final bool moveReversed;
  final bool includeInCalculations;
  final String flowCategory;

  static final _datePrefix = RegExp(
    r'^(\d{4})[./-](\d{1,2})[./-](\d{1,2})(?=$|[T ])',
  );
  static final _unknownDate = DateTime.utc(0);

  static String _normalizedDate(
    String value,
  ) => value.trim().replaceFirstMapped(
    _datePrefix,
    (match) =>
        '${match[1]}-${match[2]!.padLeft(2, '0')}-${match[3]!.padLeft(2, '0')}',
  );

  static DateTime? parseDay(String date) {
    final match = _datePrefix.firstMatch(date.trim());
    return match == null
        ? null
        : DateTime(
            int.parse(match[1]!),
            int.parse(match[2]!),
            int.parse(match[3]!),
          );
  }

  DateTime? get _historyTime {
    final normalized = _normalizedDate(date);
    final occurredAt = normalized.length > 10
        ? DateTime.tryParse(normalized)
        : null;
    if (occurredAt != null) return occurredAt;

    // Sync serializes local ledger timestamps with a +00:00 suffix.
    final recordedAt = (lastModifiedAt ?? '').replaceFirst(
      RegExp(r'\+00:00$'),
      '',
    );
    return DateTime.tryParse(recordedAt);
  }

  static int compareNewestFirst(TransactionItem a, TransactionItem b) {
    final byDay = (parseDay(b.date) ?? _unknownDate).compareTo(
      parseDay(a.date) ?? _unknownDate,
    );
    if (byDay != 0) return byDay;

    final byTime = (b._historyTime ?? _unknownDate).compareTo(
      a._historyTime ?? _unknownDate,
    );
    if (byTime != 0) return byTime;

    final byEvent = (b.ledgerEventId ?? b.id?.abs() ?? 0).compareTo(
      a.ledgerEventId ?? a.id?.abs() ?? 0,
    );
    if (byEvent != 0) return byEvent;
    return (b.ledgerLineId ?? 0).compareTo(a.ledgerLineId ?? 0);
  }

  double get displayTotalAmount {
    final gross = grossAmount ?? 0;
    if (gross.abs() > 0.0000001) return gross;

    final unitAmount = double.tryParse(amount.replaceAll(',', '').trim()) ?? 0;
    final units = double.tryParse(quantity.replaceAll(',', '').trim()) ?? 0;
    final action = ledgerAction ?? type.trim();
    return switch (action) {
      'buy' ||
      'sell' ||
      'opening_quantity' ||
      '매수' ||
      '매도' ||
      '초기' when units.abs() > 0.0000001 => unitAmount * units,
      _ => unitAmount,
    };
  }

  bool get isLedgerBacked => ledgerEventId != null || ledgerLineId != null;

  bool get isHoldingMove =>
      ledgerKind == 'holding_move' ||
      ledgerKind == 'holding_split' ||
      ledgerKind == 'holding_merge' ||
      ledgerKind == 'holding_reversal' ||
      ledgerKind == 'holding_return';

  bool get canReverseMove =>
      isHoldingMove &&
      clientId != null &&
      relatedMoveClientId == null &&
      !moveReversed;

  bool get isInvestmentLedgerAction {
    return switch (ledgerAction) {
      'opening_quantity' ||
      'buy' ||
      'sell' ||
      'dividend' ||
      'interest' ||
      'fee' ||
      'tax' ||
      'adjustment' => true,
      _ => false,
    };
  }

  bool get isStandaloneCashLedgerAction {
    return switch (ledgerAction) {
      'deposit' ||
      'withdrawal' ||
      'transfer_out' ||
      'transfer_in' ||
      'fx_out' ||
      'fx_in' ||
      'opening_cash' ||
      'adjustment' => true,
      'interest' => (holdingId ?? 0) < 0,
      _ => false,
    };
  }

  bool get canOpenCashFormFromLedger {
    return isStandaloneCashLedgerAction;
  }

  bool get canOpenInvestmentFormFromLedger {
    return switch (ledgerAction) {
      'buy' || 'sell' || 'dividend' || 'interest' => true,
      _ => false,
    };
  }
}

class HoldingItem {
  const HoldingItem({
    this.id,
    this.clientId,
    this.assetId,
    this.assetTitle,
    this.assetType,
    this.isHidden = false,
    this.currencyCode = 'KRW',
    this.exchangeRate = 1,
    this.marketUpdatedAt,
    this.exchangeCode = '',
    required this.name,
    required this.symbol,
    required this.quantity,
    required this.averagePrice,
    this.averagePriceSource,
    required this.currentPrice,
    required this.note,
    required this.transactions,
  });

  final int? id;
  final String? clientId;
  final int? assetId;
  final String? assetTitle;
  final String? assetType;
  final bool isHidden;
  final String currencyCode;
  final double exchangeRate;
  final String? marketUpdatedAt;
  final String exchangeCode;
  final String name;
  final String symbol;
  final double quantity;
  final double averagePrice;
  final double? averagePriceSource;
  final double currentPrice;
  final String note;
  final List<TransactionItem> transactions;

  bool get hasCurrentPrice => currentPrice.isFinite && currentPrice > 0;

  HoldingItem withCurrentPrice(double? price) {
    if (price == null ||
        !price.isFinite ||
        price <= 0 ||
        price == currentPrice) {
      return this;
    }
    return HoldingItem(
      id: id,
      clientId: clientId,
      assetId: assetId,
      assetTitle: assetTitle,
      assetType: assetType,
      isHidden: isHidden,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      marketUpdatedAt: marketUpdatedAt,
      exchangeCode: exchangeCode,
      name: name,
      symbol: symbol,
      quantity: quantity,
      averagePrice: averagePrice,
      averagePriceSource: averagePriceSource,
      currentPrice: price,
      note: note,
      transactions: transactions,
    );
  }

  double get currencyMultiplier => currencyCode == 'USD' ? exchangeRate : 1;

  double? get averagePriceInTradingCurrency {
    if (!quantity.isFinite || quantity <= 0) return null;
    final price = currencyCode.toUpperCase() == 'USD'
        ? averagePriceSource
        : averagePrice;
    return price != null && price.isFinite && price > 0 ? price : null;
  }

  // USD holdings store averagePrice in KRW, while currentPrice is fetched in USD.
  double get purchaseAmount => quantity * averagePrice;

  bool matchesMergeInstrument(HoldingItem other) {
    final ticker = symbol.trim().toUpperCase();
    final currency = currencyCode.trim().toUpperCase();
    final exchange = exchangeCode.trim().toUpperCase();
    return !isCashLike &&
        !other.isCashLike &&
        ticker.isNotEmpty &&
        (assetType == '코인') == (other.assetType == '코인') &&
        ticker == other.symbol.trim().toUpperCase() &&
        currency == other.currencyCode.trim().toUpperCase() &&
        (currency != 'USD' || exchange.isNotEmpty) &&
        exchange == other.exchangeCode.trim().toUpperCase();
  }

  double get valuationAmount => quantity * currentPrice * currencyMultiplier;

  double get profitAmount => valuationAmount - purchaseAmount;

  double get profitRate {
    if (purchaseAmount == 0) return 0;
    return (profitAmount / purchaseAmount) * 100;
  }

  String get quantityText => formatPlainQuantity(quantity);

  String get subtitle =>
      symbol.isEmpty ? quantityText : '$symbol • $quantityText';

  String get value =>
      MoneyfyDisplayCurrencySettings.formatAmountFromKrw(valuationAmount);

  String get change =>
      '${profitRate >= 0 ? '+' : ''}${profitRate.toStringAsFixed(1)}%';

  String get primaryMetricLabel => '시세';

  String get primaryMetricValue => !isCashLike && !hasCurrentPrice
      ? '-'
      : MoneyfyDisplayCurrencySettings.formatAmountFromSource(
          currentPrice,
          sourceCurrency: currencyCode,
          exchangeRate: exchangeRate,
        );

  String get secondaryMetricLabel => '평단';

  String get secondaryMetricValue => currencyCode == 'USD'
      ? MoneyfyDisplayCurrencySettings.formatAmountFromKrw(averagePrice)
      : MoneyfyDisplayCurrencySettings.formatAmountFromSource(
          averagePrice,
          sourceCurrency: currencyCode,
          exchangeRate: exchangeRate,
        );

  bool get isCashLike {
    if (assetType == '현금') return true;
    return id != null && id! < 0;
  }

  bool get isClosedInvestmentPosition => !isCashLike && quantity <= 0;

  String get quantityMetricLabel => isCashLike ? '잔액' : '수량';

  String get quantityMetricValue => isCashLike
      ? MoneyfyDisplayCurrencySettings.formatAmountFromSource(
          quantity,
          sourceCurrency: currencyCode,
          exchangeRate: exchangeRate,
        )
      : quantityText;

  String get purchaseMetricLabel => '매수금액';

  String get purchaseMetricValue =>
      MoneyfyDisplayCurrencySettings.formatAmountFromKrw(purchaseAmount);
}

class AssetItem {
  const AssetItem({
    this.id,
    this.clientId,
    required this.assetType,
    required this.title,
    required this.alias,
    this.isHidden = false,
    this.closedAt,
    this.pendingClosed,
    this.currencyCode = 'KRW',
    required this.value,
    required this.change,
    required this.icon,
    required this.quantityLabel,
    required this.quantityValue,
    required this.averageLabel,
    required this.averageValue,
    required this.note,
    required this.holdings,
    required this.transactions,
  });

  final int? id;
  final String? clientId;
  final String assetType;
  final String title;
  final String alias;
  final bool isHidden;
  final DateTime? closedAt;
  final bool? pendingClosed;

  bool get isClosed => closedAt != null;
  final String currencyCode;
  final String value;
  final String change;
  final IconData icon;
  final String quantityLabel;
  final String quantityValue;
  final String averageLabel;
  final String averageValue;
  final String note;
  final List<HoldingItem> holdings;
  final List<TransactionItem> transactions;

  String get displayName => alias.isEmpty ? title : alias;

  List<HoldingItem> get visibleHoldings {
    return holdings
        .where(
          (holding) => !holding.isHidden && !holding.isClosedInvestmentPosition,
        )
        .toList(growable: false);
  }

  double get totalValuationAmount {
    if (holdings.isNotEmpty) {
      return visibleHoldings.fold<double>(
        0,
        (sum, holding) => sum + holding.valuationAmount,
      );
    }
    return _parseDisplayAmount(value);
  }

  double get totalPurchaseAmount {
    if (holdings.isNotEmpty) {
      return visibleHoldings.fold<double>(
        0,
        (sum, holding) => sum + holding.purchaseAmount,
      );
    }
    return totalValuationAmount;
  }

  double get backendValuationAmount {
    if (holdings.isNotEmpty) {
      return holdings.fold<double>(
        0,
        (sum, holding) => sum + holding.valuationAmount,
      );
    }
    return _parseDisplayAmount(value);
  }

  double get backendPurchaseAmount {
    if (holdings.isNotEmpty) {
      return holdings.fold<double>(
        0,
        (sum, holding) => sum + holding.purchaseAmount,
      );
    }
    return backendValuationAmount;
  }

  double get totalProfitAmount => totalValuationAmount - totalPurchaseAmount;

  double get totalProfitRate {
    if (totalPurchaseAmount == 0) return 0;
    return (totalProfitAmount / totalPurchaseAmount) * 100;
  }

  double _parseDisplayAmount(String text) {
    final normalized = text.replaceAll(RegExp(r'[^0-9.\-]'), '');
    return double.tryParse(normalized) ?? 0;
  }
}

import 'package:moneyfy/utils/display_currency.dart';

import 'asset_item.dart';

typedef HoldingQuoteReads = ({
  Stopwatch watch,
  Future<HoldingMarketSnapshot> stored,
  Future<HoldingMarketSnapshot> latest,
});

class HoldingMarketSnapshot {
  const HoldingMarketSnapshot({
    required this.marketName,
    required this.sectorName,
    required this.currentPrice,
    this.currentPriceValue,
    this.receivedAt,
    this.marketSessionDate,
    required this.dayChange,
    required this.dayChangeRate,
    required this.previousClose,
    required this.openPrice,
    required this.highPrice,
    required this.lowPrice,
    required this.volume,
    required this.turnover,
    required this.per,
    required this.pbr,
    required this.eps,
    required this.bps,
    required this.week52High,
    required this.week52Low,
    this.week52HighValue,
    this.week52LowValue,
    required this.nav,
    required this.navChangeRate,
    required this.trackingError,
    required this.disparityRate,
    required this.netAssets,
    required this.foreignHoldRate,
    required this.dividendCycle,
    required this.etfCategory,
    required this.listingDate,
    required this.quoteCurrency,
    required this.targetCurrency,
    required this.quoteVolume24h,
    required this.targetVolume24h,
    required this.bestAskPrice,
    required this.bestBidPrice,
    required this.bestAskQty,
    required this.bestBidQty,
    this.isFallback = false,
    this.queueBusy = false,
    this.exchangeNotFound = false,
  });

  factory HoldingMarketSnapshot.fallback(
    HoldingItem holding, {
    bool exchangeNotFound = false,
    bool queueBusy = false,
    double? lastClose,
  }) {
    final price =
        lastClose ??
        (holding.currentPrice.isFinite && holding.currentPrice > 0
            ? holding.currentPrice
            : null);
    return HoldingMarketSnapshot(
      isFallback: true,
      queueBusy: queueBusy,
      exchangeNotFound: exchangeNotFound,
      marketName: holding.assetTitle ?? '-',
      sectorName: '-',
      currentPrice: price == null
          ? '-'
          : MoneyfyDisplayCurrencySettings.formatAmountFromSource(
              price,
              sourceCurrency: holding.currencyCode,
              exchangeRate: holding.exchangeRate,
            ),
      currentPriceValue: price,
      dayChange: '-',
      dayChangeRate: '-',
      previousClose: '-',
      openPrice: '-',
      highPrice: '-',
      lowPrice: '-',
      volume: '-',
      turnover: '-',
      per: '-',
      pbr: '-',
      eps: '-',
      bps: '-',
      week52High: '-',
      week52Low: '-',
      nav: '-',
      navChangeRate: '-',
      trackingError: '-',
      disparityRate: '-',
      netAssets: '-',
      foreignHoldRate: '-',
      dividendCycle: '-',
      etfCategory: '-',
      listingDate: '-',
      quoteCurrency: holding.currencyCode,
      targetCurrency: holding.symbol.isEmpty ? '-' : holding.symbol,
      quoteVolume24h: '-',
      targetVolume24h: '-',
      bestAskPrice: '-',
      bestBidPrice: '-',
      bestAskQty: '-',
      bestBidQty: '-',
    );
  }

  final String marketName;
  final String sectorName;
  final String currentPrice;
  final double? currentPriceValue;
  bool get hasPrice => (currentPriceValue ?? 0) > 0;
  final DateTime? receivedAt;
  final DateTime? marketSessionDate;
  final String dayChange;
  final String dayChangeRate;
  final String previousClose;
  final String openPrice;
  final String highPrice;
  final String lowPrice;
  final String volume;
  final String turnover;
  final String per;
  final String pbr;
  final String eps;
  final String bps;
  final String week52High;
  final String week52Low;
  final double? week52HighValue;
  final double? week52LowValue;
  final String nav;
  final String navChangeRate;
  final String trackingError;
  final String disparityRate;
  final String netAssets;
  final String foreignHoldRate;
  final String dividendCycle;
  final String etfCategory;
  final String listingDate;
  final String quoteCurrency;
  final String targetCurrency;
  final String quoteVolume24h;
  final String targetVolume24h;
  final String bestAskPrice;
  final String bestBidPrice;
  final String bestAskQty;
  final String bestBidQty;
  final bool isFallback;
  final bool queueBusy;
  final bool exchangeNotFound;
}

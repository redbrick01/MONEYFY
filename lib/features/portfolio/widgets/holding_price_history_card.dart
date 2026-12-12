import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:moneyfy/components/charts/value_history_card.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';

class HoldingPriceHistoryCard extends StatelessWidget {
  const HoldingPriceHistoryCard({
    super.key,
    required this.holding,
    required this.marketData,
    this.refreshVersion = 0,
    this.showAveragePrice = true,
    this.quoteReceivedAt,
  });

  final HoldingItem holding;
  final MarketDataService marketData;
  final int refreshVersion;
  final bool showAveragePrice;
  final DateTime? quoteReceivedAt;

  @override
  Widget build(BuildContext context) {
    final updatedAt = DateTime.tryParse(
      holding.marketUpdatedAt ?? '',
    )?.toLocal();
    final receivedAt = quoteReceivedAt?.toLocal();
    return ValueHistoryCard(
      title: '시세',
      headerTrailing: Expanded(
        flex: 3,
        child: Text(
          receivedAt != null
              ? '조회 ${DateFormat('MM/dd HH:mm:ss').format(receivedAt)}'
              : updatedAt == null
              ? '시세 갱신 기록 없음'
              : '시세 갱신 ${DateFormat('MM/dd HH:mm').format(updatedAt)}',
          style: context.typography.meta,
          textAlign: TextAlign.right,
        ),
      ),
      valueLabel: '종가',
      chartLabel: '거래일별 종가 차트',
      through: marketData.latestDailyCloseDate(holding),
      sourceKey: (
        marketData,
        refreshVersion,
        holding.symbol,
        holding.exchangeCode,
        holding.currencyCode,
        holding.assetType ?? holding.assetTitle,
      ),
      loadPoints: (from, through, isCancelled) async {
        final closes = await marketData.fetchDailyCloses(
          holding,
          from: from,
          through: through,
          isCancelled: isCancelled,
        );
        return [
          for (final close in closes)
            HistoryPoint(date: close.date, value: close.price),
        ];
      },
      currencyCode: holding.currencyCode,
      transactions: holding.transactions,
      averagePrice: showAveragePrice
          ? holding.averagePriceInTradingCurrency
          : null,
    );
  }
}

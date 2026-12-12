import 'package:flutter/material.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';
import 'package:moneyfy/components/forms/market_search_field.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/screens/holding_detail_page.dart';
import 'package:moneyfy/features/portfolio/services/market_instrument_search.dart';
import 'package:moneyfy/navigation/moneyfy_navigation.dart';
import 'package:moneyfy/navigation/moneyfy_routes.dart';

class PortfolioInstrumentSearch extends StatefulWidget {
  const PortfolioInstrumentSearch({
    super.key,
    required this.assets,
    required this.onHoldingClosed,
    this.assetType,
  });

  final List<AssetItem> assets;
  final String? assetType;
  final VoidCallback onHoldingClosed;

  @override
  State<PortfolioInstrumentSearch> createState() =>
      _PortfolioInstrumentSearchState();
}

class _PortfolioInstrumentSearchState extends State<PortfolioInstrumentSearch> {
  final controller = TextEditingController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  List<({AssetItem asset, HoldingItem holding})> _matches(
    MarketSearchResult result,
  ) => [
    for (final asset in widget.assets)
      if (marketSearchAssetTypes(asset.assetType).contains(result.assetType))
        for (final holding in asset.holdings)
          if (holding.id != null &&
              holding.quantity > 0 &&
              holding.currencyCode == result.currencyCode &&
              holding.symbol.trim().toUpperCase() ==
                  result.symbol.trim().toUpperCase() &&
              (holding.currencyCode != 'USD' ||
                  holding.exchangeCode.isEmpty ||
                  result.exchangeCode.isEmpty ||
                  holding.exchangeCode == result.exchangeCode))
            (asset: asset, holding: holding),
  ];
  String _destination(MarketSearchResult result) {
    final groups = _matches(result).map((match) => match.asset).toSet();
    if (groups.isEmpty) return '시세 보기';
    if (groups.length == 1) return '보유 중 · ${groups.first.displayName}';
    return '${groups.length}개 자산군에 보유';
  }

  Future<void> openResult(MarketSearchResult result) async {
    FocusScope.of(context).unfocus();
    final matches = _matches(result);
    if (matches.isEmpty) {
      final reads = AuthService.currentUser == null ? null :
          MarketDataService.instance.startDetailReads(result.asMarketQuote());
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => HoldingDetailPage.market(
            result: result,
            initialReads: reads,
            preferredAssetId: widget.assetType == null
                ? null
                : widget.assets.singleOrNull?.id,
          ),
        ),
      );
      if (mounted) widget.onHoldingClosed();
      return;
    }
    final holding = matches.length == 1
        ? matches.single.holding
        : await showModalBottomSheet<HoldingItem>(
            context: context,
            builder: (sheetContext) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  const ListTile(title: Text('조회할 계좌 선택')),
                  for (final match in matches)
                    ListTile(
                      title: Text(match.asset.displayName),
                      subtitle: Text(match.holding.name),
                      onTap: () => Navigator.pop(sheetContext, match.holding),
                    ),
                ],
              ),
            ),
          );
    if (!mounted || holding == null) return;
    await context.openHoldingDetail(
      HoldingDetailRouteArgs(
        initialHolding: holding,
        holdingId: holding.id!,
        holdingClientId: holding.clientId,
      ),
    );
    if (mounted) widget.onHoldingClosed();
  }

  @override
  Widget build(BuildContext context) {
    final types = widget.assetType == null
        ? const {'주식', '펀드', '코인'}
        : marketSearchAssetTypes(widget.assetType!);
    return SectionCard(
      child: MarketSearchField<MarketSearchResult>(
        controller: controller,
        label: '종목 검색',
        localSearch: (query) =>
            searchMarketLocally(widget.assets, types, query),
        verify: (query, local) async {
          final verified = await verifyMarketSymbol(
            primaryAssetType: widget.assetType ?? '주식',
            searchableAssetTypes: types,
            query: query,
            localResults: local,
          );
          return verified == null ? local : mergeMarketResults(verified, local);
        },
        itemBuilder: (_, result) => ListTile(
          title: Text(result.name),
          subtitle: Text('${result.marketLabel} · ${_destination(result)}'),
        ),
        onSelected: openResult,
        onEdited: () {},
      ),
    );
  }
}

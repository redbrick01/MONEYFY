import '../widgets/portfolio_instrument_search.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/chips/moneyfy_pill.dart';
import 'package:moneyfy/components/feedback/app_snackbar.dart';
import 'package:moneyfy/components/icons/app_icon.dart';
import 'package:moneyfy/components/panels/app_inner_panel.dart';
import 'package:moneyfy/components/rows/allocation_legend_row.dart';
import 'package:moneyfy/components/rows/rebalance_row.dart';
import 'package:moneyfy/components/separators/app_divider.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/components/states/inline_error.dart';
import 'package:moneyfy/components/states/retry_row.dart';
import 'package:moneyfy/components/states/skeletons.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/navigation/moneyfy_navigation.dart';
import 'package:moneyfy/navigation/moneyfy_routes.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';
import 'package:moneyfy/ui_scaffold/app_page_scaffold.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/features/shell/screens/target_allocation_sheet.dart';

class PortfolioPage extends StatefulWidget {
  const PortfolioPage({
    super.key,
    this.scrollController,
    this.dataRefreshTick = 0,
  });

  final ScrollController? scrollController;
  final int dataRefreshTick;

  @override
  State<PortfolioPage> createState() => _PortfolioPageState();
}

class _PortfolioPageState extends State<PortfolioPage> {
  late Future<_PortfolioPageData> _pageFuture;
  int? _selectedAssetId;
  String? _selectedHoldingKey;

  @override
  void initState() {
    super.initState();
    _pageFuture = _loadPortfolioPageData();
  }

  @override
  void didUpdateWidget(covariant PortfolioPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dataRefreshTick != widget.dataRefreshTick) {
      setState(() {
        _pageFuture = _loadPortfolioPageData();
      });
    }
  }

  Future<void> _refreshPage() async {
    await MarketDataService.instance.refreshAllMarketData();
    if (!mounted) return;
    setState(() {
      _pageFuture = _loadPortfolioPageData();
    });
  }

  Future<void> _openAssetDetail(int assetId) async {
    await context.openAssetDetail(AssetDetailRouteArgs(assetId: assetId));
    if (!mounted) return;
    setState(() {
      _pageFuture = _loadPortfolioPageData();
    });
  }

  Future<void> _openHoldingDetail(HoldingItem holding) async {
    final id = holding.id;
    if (id == null) return;
    if (holding.isCashLike) {
      await context.openCashAccountDetail(
        CashAccountDetailRouteArgs(
          holdingId: id,
          holdingClientId: holding.clientId,
        ),
      );
    } else {
      await context.openHoldingDetail(
        HoldingDetailRouteArgs(
          initialHolding: holding,
          holdingId: id,
          holdingClientId: holding.clientId,
        ),
      );
    }
    if (mounted) setState(() => _pageFuture = _loadPortfolioPageData());
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_PortfolioPageData>(
      future: _pageFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return AppPageScaffold(
            title: '포트폴리오',
            enablePullToRefresh: true,
            onRefresh: _refreshPage,
            hasFloatingNavInset: true,
            scrollController: widget.scrollController,
            body: Column(
              children: [
                const SkeletonPresetCard(preset: SkeletonCardPreset.chartCard),
                SizedBox(height: context.spacing.sectionGap),
                const SkeletonList(
                  rows: 6,
                  rowHeight: 72,
                  hasLeading: true,
                  trailingLines: 2,
                ),
                SizedBox(height: context.spacing.sectionGap),
                const SkeletonCard(height: 190),
              ],
            ),
          );
        }

        if (snapshot.hasError) {
          return AppPageScaffold(
            title: '포트폴리오',
            enablePullToRefresh: true,
            onRefresh: _refreshPage,
            hasFloatingNavInset: true,
            scrollController: widget.scrollController,
            body: Column(
              children: [
                const InlineError(
                  message: '네트워크 문제로 포트폴리오를 불러오지 못했어요.',
                  detail: '다시 시도해 주세요.',
                ),
                SizedBox(height: context.spacing.sm),
                RetryRow(
                  message: '네트워크 상태를 확인한 뒤 다시 시도해 주세요.',
                  onRetry: _refreshPage,
                ),
              ],
            ),
          );
        }

        final data = snapshot.data ?? const _PortfolioPageData.empty();
        final targetItems = _buildAllocations(data.assets, includeZero: true);
        final items = targetItems.where((item) => item.amount > 0).toList();

        if (_selectedAssetId != null &&
            !items.any((element) => element.assetId == _selectedAssetId)) {
          _selectedAssetId = null;
          _selectedHoldingKey = null;
        }

        final targetTotal = targetItems.fold<double>(
          0,
          (sum, item) => sum + (data.targetRatios[item.assetId] ?? 0),
        );
        final hasTargets = (targetTotal - 100).abs() < 0.001;
        final rebalanceEntries = hasTargets
            ? _buildRebalanceEntries(
                items: targetItems,
                targetRatios: data.targetRatios,
              )
            : <_RebalancingEntry>[];
        return AppPageScaffold(
          title: '포트폴리오',
          enablePullToRefresh: true,
          onRefresh: _refreshPage,
          hasFloatingNavInset: true,
          scrollController: widget.scrollController,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PortfolioInstrumentSearch(
                assets: data.assets,
                onHoldingClosed: () {
                  setState(() => _pageFuture = _loadPortfolioPageData());
                },
              ),
              SizedBox(height: context.spacing.sectionGap),
              if (targetItems.isEmpty)
                const _PortfolioSectionBasePlate(
                  child: AppInnerPanel(
                    child: _PortfolioEmptyContent(
                      title: '자산을 추가하면 비중을 볼 수 있어요',
                      description: '홈 탭의 자산 목록에서 + 버튼을 눌러 자산군을 추가해 주세요.',
                      icon: AppIconName.pieChart,
                    ),
                  ),
                )
              else ...[
                if (items.isNotEmpty)
                  _AllocationSectionCard(
                    items: items,
                    selectedAssetId: _selectedAssetId,
                    selectedHoldingKey: _selectedHoldingKey,
                    onSelectAsset: (id) {
                      setState(() {
                        if (_selectedAssetId == id) {
                          _selectedAssetId = null;
                        } else {
                          _selectedAssetId = id;
                        }
                        _selectedHoldingKey = null;
                      });
                    },
                    onSelectHolding: (key) {
                      setState(() {
                        _selectedHoldingKey = _selectedHoldingKey == key
                            ? null
                            : key;
                      });
                    },
                    onOpenAssetDetail: _openAssetDetail,
                    onOpenHoldingDetail: _openHoldingDetail,
                  ),
                for (final asset in data.assets.where(
                  (asset) =>
                      asset.id != null &&
                      !asset.isHidden &&
                      asset.totalValuationAmount <= 0,
                ))
                  SectionCard(
                    title: asset.displayName,
                    child: Wrap(
                      children: [
                        if (asset.assetType != '현금')
                          TextButton(
                            onPressed: () =>
                                _addHolding(asset.id!, cash: false),
                            child: const Text('종목 추가'),
                          ),
                        TextButton(
                          onPressed: () => _addHolding(asset.id!, cash: true),
                          child: const Text('현금 계좌 추가'),
                        ),
                        TextButton(
                          onPressed: () => _openAssetDetail(asset.id!),
                          child: const Text('상세 보기'),
                        ),
                      ],
                    ),
                  ),
                SizedBox(height: context.spacing.sectionGap),
                _RebalancingSectionCard(
                  entries: rebalanceEntries,
                  onOpenTargetSheet: () => _openTargetAllocationSheet(
                    targetItems,
                    data.targetRatios,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _addHolding(int assetId, {required bool cash}) async {
    final changed = cash
        ? await context.openCashAccountCreate(assetId: assetId)
        : await context.openAssetBuyCreate(assetId: assetId);
    if (mounted && changed == true) {
      setState(() => _pageFuture = _loadPortfolioPageData());
    }
  }

  Future<void> _openTargetAllocationSheet(
    List<_AllocationItem> items,
    Map<int, double> targets,
  ) async {
    final entries = items
        .map(
          (item) => TargetAllocationEntry(
            assetId: item.assetId,
            label: item.label,
            currentRatio: item.ratio,
          ),
        )
        .toList(growable: false);

    final saved = await showTargetAllocationSheet(
      context: context,
      entries: entries,
      targets: targets,
      onSave: (ratios) async {
        await AppDatabase.instance.saveAssetAllocationTargets(ratios);
      },
    );

    if (saved == true && mounted) {
      setState(() => _pageFuture = _loadPortfolioPageData());
      AppSnackBar.showSuccess(
        context,
        '목표 비중이 저장됐어요.',
        hasFloatingNavInset: true,
      );
    }
  }
}

class _PortfolioSectionBasePlate extends StatelessWidget {
  const _PortfolioSectionBasePlate({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.surfaces.surfaceRaised,
        borderRadius: BorderRadius.circular(VisualSpec.surface.radiusCard),
        boxShadow: context.shadows.level3,
      ),
      child: Padding(
        padding: EdgeInsets.all(context.cardPadding()),
        child: child,
      ),
    );
  }
}

class _PortfolioEmptyContent extends StatelessWidget {
  const _PortfolioEmptyContent({
    required this.title,
    required this.description,
    required this.icon,
  });

  final String title;
  final String description;
  final AppIconName icon;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: context.spacing.md,
        vertical: context.spacing.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          AppIcon(
            icon,
            size: VisualSpec.icon.iconSizeLarge,
            color: Theme.of(
              context,
            ).colorScheme.onSurfaceVariant.withValues(alpha: 0.85),
          ),
          SizedBox(height: context.spacing.sm),
          Text(
            title,
            textAlign: TextAlign.center,
            style: context.typography.cardTitle.copyWith(
              fontWeight: AppFontWeights.semibold,
            ),
          ),
          SizedBox(height: context.spacing.xs),
          Text(
            description,
            textAlign: TextAlign.center,
            style: context.typography.meta,
          ),
        ],
      ),
    );
  }
}

Future<_PortfolioPageData> _loadPortfolioPageData() async {
  final (:assets, :targetRatios) = await AppDatabase.instance
      .fetchPortfolioAllocations();
  return _PortfolioPageData(assets: assets, targetRatios: targetRatios);
}

class _AllocationItem {
  const _AllocationItem({
    required this.assetId,
    required this.label,
    required this.amount,
    required this.ratio,
    required this.color,
    required this.icon,
    required this.holdings,
    this.holding,
  });

  final HoldingItem? holding;
  String get holdingKey =>
      '${holding?.isCashLike}:${holding?.clientId ?? holding?.id ?? label}';
  final int assetId;
  final String label;
  final double amount;
  final double ratio;
  final Color color;
  final IconData icon;
  final List<HoldingItem> holdings;
}

List<_AllocationItem> _buildAllocations(
  List<AssetItem> assets, {
  bool includeZero = false,
}) {
  final entries = assets
      .where((asset) => !asset.isHidden)
      .where((asset) => asset.id != null)
      .map(
        (asset) =>
            (asset: asset, amount: math.max(0.0, asset.totalValuationAmount)),
      )
      .where((entry) => includeZero || entry.amount > 0)
      .toList();
  final totalValue = entries.fold<double>(
    0,
    (sum, entry) => sum + entry.amount,
  );
  entries.sort((a, b) {
    final amountCompare = b.amount.compareTo(a.amount);
    if (amountCompare != 0) return amountCompare;
    return a.asset.displayName.compareTo(b.asset.displayName);
  });

  return entries
      .asMap()
      .entries
      .map(
        (entry) => _AllocationItem(
          assetId: entry.value.asset.id!,
          label: entry.value.asset.displayName,
          amount: entry.value.amount,
          ratio: totalValue == 0 ? 0 : (entry.value.amount / totalValue) * 100,
          color: _rankedAllocationColor(entry.key),
          icon: entry.value.asset.icon,
          holdings: entry.value.asset.visibleHoldings,
        ),
      )
      .toList();
}

Color _rankedAllocationColor(int rank) {
  final colors = VisualSpec.brand.allocationRankPalette;
  return rank < colors.length ? colors[rank] : VisualSpec.brand.allocationOther;
}

List<_AllocationItem> _groupChartAllocations(List<_AllocationItem> items) {
  final limit = VisualSpec.brand.allocationRankPalette.length;
  if (items.length <= limit) return items;

  final remainder = items.skip(limit);
  return [
    ...items.take(limit),
    _AllocationItem(
      assetId: 0,
      label: '기타',
      amount: remainder.fold(0.0, (sum, item) => sum + item.amount),
      ratio: remainder.fold(0.0, (sum, item) => sum + item.ratio),
      color: VisualSpec.brand.allocationOther,
      icon: VisualSpec.icon.pieChart,
      holdings: const [],
    ),
  ];
}

@visibleForTesting
Widget buildAllocationSectionForTesting(
  List<AssetItem> assets, {
  ValueChanged<String>? onSelectAsset,
  ValueChanged<HoldingItem>? onOpenHoldingDetail,
}) {
  int? assetId;
  String? holdingKey;
  return StatefulBuilder(
    builder: (context, setState) => _AllocationSectionCard(
      items: _buildAllocations(assets),
      selectedAssetId: assetId,
      selectedHoldingKey: holdingKey,
      onSelectAsset: (id) {
        setState(() {
          assetId = assetId == id ? null : id;
          holdingKey = null;
        });
        onSelectAsset?.call(
          assets.firstWhere((asset) => asset.id == id).displayName,
        );
      },
      onSelectHolding: (key) =>
          setState(() => holdingKey = holdingKey == key ? null : key),
      onOpenAssetDetail: (_) {},
      onOpenHoldingDetail: onOpenHoldingDetail ?? (_) {},
    ),
  );
}

class _AllocationSectionCard extends StatelessWidget {
  const _AllocationSectionCard({
    required this.items,
    required this.selectedAssetId,
    required this.selectedHoldingKey,
    required this.onSelectAsset,
    required this.onSelectHolding,
    required this.onOpenAssetDetail,
    required this.onOpenHoldingDetail,
  });

  final List<_AllocationItem> items;
  final int? selectedAssetId;
  final String? selectedHoldingKey;
  final ValueChanged<int> onSelectAsset;
  final ValueChanged<HoldingItem> onOpenHoldingDetail;
  final ValueChanged<String> onSelectHolding;
  final ValueChanged<int> onOpenAssetDetail;

  @override
  Widget build(BuildContext context) {
    final selectedIndex = selectedAssetId == null
        ? null
        : items.indexWhere((item) => item.assetId == selectedAssetId);
    final selectedItem = selectedIndex == null || selectedIndex < 0
        ? null
        : items[selectedIndex];
    final selectedAssetItem = selectedItem;
    final totalPortfolioValue = items.fold<double>(
      0,
      (sum, item) => sum + item.amount,
    );
    final holdingItems = selectedAssetItem == null
        ? const <_AllocationItem>[]
        : _buildHoldingAllocationItems(selectedAssetItem, totalPortfolioValue);
    final showHoldingBreakdown = holdingItems.isNotEmpty;
    final selectedHoldingIndex = showHoldingBreakdown
        ? holdingItems.indexWhere(
            (item) => item.holdingKey == selectedHoldingKey,
          )
        : -1;
    final selectedHoldingItem = selectedHoldingIndex < 0
        ? null
        : holdingItems[selectedHoldingIndex];
    final detailedChartItems = showHoldingBreakdown ? holdingItems : items;
    final chartItems = _groupChartAllocations(detailedChartItems);
    final otherIndex = chartItems.length < detailedChartItems.length
        ? chartItems.length - 1
        : null;
    final otherAnchor = GlobalKey();
    final selectedDetailIndex = showHoldingBreakdown
        ? selectedHoldingIndex
        : selectedIndex ?? -1;
    final chartSelectedIndex = selectedDetailIndex < 0
        ? null
        : math.min(selectedDetailIndex, chartItems.length - 1);
    // Allocation items are ordered by descending valuation.
    final concentration = [
      if (items.length >= 2)
        '가장 큰 자산군 · ${items.first.label} ${items.first.ratio.toStringAsFixed(1)}%',
      if (items.length >= 4)
        '상위 3개 합계 ${items.take(3).fold<double>(0, (sum, item) => sum + item.ratio).toStringAsFixed(1)}%',
    ];

    return SectionCard(
      title: '자산 비중',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final wideChartSize = (constraints.maxWidth * 0.36).clamp(
                VisualSpec.chart.donutMin,
                VisualSpec.chart.donutMax,
              );
              const minLegendWidth = 296.0;
              final gap = context.spacing.md;
              final sideBySide =
                  constraints.maxWidth >= wideChartSize + gap + minLegendWidth;
              final chartSize = sideBySide
                  ? wideChartSize
                  : math.min(VisualSpec.chart.donutSize, constraints.maxWidth);
              final legend = SlidableAutoCloseBehavior(
                child: Column(
                  children: [
                    for (var i = 0; i < items.length; i++)
                      Padding(
                        key: ValueKey(items[i].assetId),
                        padding: EdgeInsets.only(
                          bottom: i == items.length - 1
                              ? 0
                              : context.spacing.xs,
                        ),
                        child: _SwipeToOpenAssetDetail(
                          label: items[i].label,
                          onOpen: () => onOpenAssetDetail(items[i].assetId),
                          child: Column(
                            key: !showHoldingBreakdown && i == otherIndex
                                ? otherAnchor
                                : null,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: AllocationLegendRow(
                                      color: items[i].color,
                                      icon: items[i].icon,
                                      title: items[i].label,
                                      ratioText:
                                          '${items[i].ratio.toStringAsFixed(1)}%',
                                      amountText: _formatCurrency(
                                        items[i].amount,
                                      ),
                                      isSelected: selectedIndex == i,
                                      onTap: () =>
                                          onSelectAsset(items[i].assetId),
                                    ),
                                  ),
                                  _DetailShortcut(
                                    visible:
                                        selectedIndex == i &&
                                        selectedHoldingItem == null,
                                    tooltip: '${items[i].label} 상세 보기',
                                    onPressed: () =>
                                        onOpenAssetDetail(items[i].assetId),
                                  ),
                                ],
                              ),
                              if (selectedIndex == i &&
                                  showHoldingBreakdown) ...[
                                SizedBox(height: context.spacing.xs),
                                _HoldingBreakdownList(
                                  asset: items[i],
                                  items: holdingItems,
                                  selectedKey: selectedHoldingKey,
                                  onSelectHolding: onSelectHolding,
                                  onOpen: onOpenHoldingDetail,
                                  otherIndex: otherIndex,
                                  otherAnchor: otherAnchor,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              );

              final donut = _InteractiveDonutChart(
                size: chartSize,
                items: chartItems,
                selectedIndex: chartSelectedIndex,
                centerTitle: showHoldingBreakdown
                    ? selectedHoldingItem?.label ?? selectedAssetItem?.label
                    : selectedItem?.label,
                centerValue: showHoldingBreakdown
                    ? selectedHoldingItem == null
                          ? _formatCurrency(selectedAssetItem?.amount ?? 0)
                          : '${selectedHoldingItem.ratio.toStringAsFixed(1)}%'
                    : selectedItem == null
                    ? _formatCurrency(
                        items.fold<double>(0, (sum, item) => sum + item.amount),
                      )
                    : '${selectedItem.ratio.toStringAsFixed(1)}%',
                onTapSlice: (index) {
                  if (index == otherIndex) {
                    if (otherAnchor.currentContext case final target?) {
                      Scrollable.ensureVisible(
                        target,
                        duration: context.motion.fast,
                      );
                    }
                  } else if (showHoldingBreakdown) {
                    onSelectHolding(holdingItems[index].holdingKey);
                  } else {
                    onSelectAsset(items[index].assetId);
                  }
                },
              );

              final chart = Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  donut,
                  if (otherIndex case final index?) ...[
                    SizedBox(height: context.spacing.xs),
                    MoneyfyBadge(
                      label:
                          '기타 ${chartItems[index].ratio.toStringAsFixed(1)}%',
                      leading: Icon(
                        Icons.circle,
                        size: VisualSpec.chart.legendDot,
                        color: chartItems[index].color,
                      ),
                    ),
                  ],
                ],
              );

              if (!sideBySide) {
                return Column(
                  children: [
                    chart,
                    SizedBox(height: gap),
                    legend,
                  ],
                );
              }

              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  chart,
                  SizedBox(width: gap),
                  Expanded(child: legend),
                ],
              );
            },
          ),
          if (concentration.isNotEmpty) ...[
            SizedBox(height: context.spacing.md),
            SizedBox(
              width: double.infinity,
              child: Text(
                concentration.join(' · '),
                style: context.typography.caption,
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

List<_AllocationItem> _buildHoldingAllocationItems(
  _AllocationItem assetItem,
  double totalPortfolioValue,
) {
  final entries = assetItem.holdings
      .map((holding) => (holding: holding, amount: holding.valuationAmount))
      .where((entry) => entry.amount > 0)
      .toList();
  entries.sort((a, b) {
    final amountCompare = b.amount.compareTo(a.amount);
    if (amountCompare != 0) return amountCompare;
    return a.holding.name.compareTo(b.holding.name);
  });

  return entries
      .asMap()
      .entries
      .map(
        (entry) => _AllocationItem(
          assetId: assetItem.assetId,
          label: entry.value.holding.name,
          holding: entry.value.holding,
          amount: entry.value.amount,
          ratio: totalPortfolioValue == 0
              ? 0
              : (entry.value.amount / totalPortfolioValue) * 100,
          color: _rankedAllocationColor(entry.key),
          icon: assetItem.icon,
          holdings: const [],
        ),
      )
      .toList(growable: false);
}

class _HoldingBreakdownList extends StatelessWidget {
  const _HoldingBreakdownList({
    required this.asset,
    required this.items,
    required this.selectedKey,
    required this.onSelectHolding,
    required this.onOpen,
    required this.otherIndex,
    required this.otherAnchor,
  });

  final _AllocationItem asset;
  final List<_AllocationItem> items;
  final String? selectedKey;
  final ValueChanged<String> onSelectHolding;
  final ValueChanged<HoldingItem> onOpen;
  final int? otherIndex;
  final GlobalKey otherAnchor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(left: context.spacing.md),
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++)
            Padding(
              padding: EdgeInsets.only(
                bottom: i == items.length - 1 ? 0 : context.spacing.xs,
              ),
              key: i == otherIndex ? otherAnchor : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _HoldingLegendRow(
                          item: items[i],
                          isSelected: selectedKey == items[i].holdingKey,
                          onTap: () => onSelectHolding(items[i].holdingKey),
                        ),
                      ),
                      if (items[i].holding?.id != null)
                        _DetailShortcut(
                          visible: selectedKey == items[i].holdingKey,
                          tooltip: '${items[i].label} 상세 보기',
                          onPressed: () => onOpen(items[i].holding!),
                        ),
                    ],
                  ),
                  if (selectedKey == items[i].holdingKey)
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: context.spacing.sm,
                        vertical: context.spacing.xs,
                      ),
                      child: Text(
                        '전체 자산의 ${items[i].ratio.toStringAsFixed(1)}% · ${asset.label} 안에서 ${(100 * items[i].amount / asset.amount).toStringAsFixed(1)}%',
                        style: context.typography.caption,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _HoldingLegendRow extends StatelessWidget {
  const _HoldingLegendRow({
    required this.item,
    required this.isSelected,
    required this.onTap,
  });

  final _AllocationItem item;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: Duration(milliseconds: VisualSpec.chart.animFastMs),
      curve: VisualSpec.chart.animCurve,
      decoration: BoxDecoration(
        color: isSelected
            ? colorScheme.surfaceContainerHighest
            : colorScheme.surfaceContainerLow.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(context.radius.rSm),
        border: Border.all(
          color: isSelected
              ? context.colors.primary.withValues(alpha: 0.24)
              : colorScheme.outlineVariant.withValues(alpha: 0.16),
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(context.radius.rSm),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: context.spacing.sm,
            vertical: context.spacing.xs,
          ),
          child: Row(
            children: [
              Container(
                width: VisualSpec.chart.legendDot - 2,
                height: VisualSpec.chart.legendDot - 2,
                decoration: BoxDecoration(
                  color: item.color,
                  borderRadius: BorderRadius.circular(
                    VisualSpec.chart.legendDotRadius,
                  ),
                ),
              ),
              SizedBox(width: context.spacing.sm),
              Expanded(
                child: Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.typography.caption.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              SizedBox(width: context.spacing.sm),
              Expanded(
                flex: 2,
                child: Text(
                  _formatCurrency(item.amount),
                  textAlign: TextAlign.end,
                  style: context.typography.caption.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: AppFontWeights.semibold,
                  ),
                ),
              ),
              SizedBox(width: context.spacing.xs),
              MoneyfyBadge(
                label: '${item.ratio.toStringAsFixed(1)}%',
                size: MoneyfyPillSize.sm,
                variant: MoneyfyPillVariant.outline,
                backgroundColor: colorScheme.surface,
                borderColor: colorScheme.outlineVariant,
                textColor: colorScheme.onSurface,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DetailShortcut extends StatelessWidget {
  const _DetailShortcut({
    required this.visible,
    required this.tooltip,
    required this.onPressed,
  });

  final bool visible;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: visible ? 1.0 : 0.0),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : context.motion.fast,
      curve: Curves.easeOutCubic,
      builder: (context, progress, child) {
        if (progress == 0) return const SizedBox.shrink();
        return ClipRect(
          child: Align(
            widthFactor: progress,
            alignment: Alignment.centerLeft,
            child: Opacity(opacity: progress, child: child),
          ),
        );
      },
      child: ExcludeSemantics(
        excluding: !visible,
        child: IconButton(
          tooltip: tooltip,
          onPressed: visible ? onPressed : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ),
    );
  }
}

class _SwipeToOpenAssetDetail extends StatelessWidget {
  const _SwipeToOpenAssetDetail({
    required this.label,
    required this.onOpen,
    required this.child,
  });

  static const _groupTag = 'portfolio-allocation-detail-action';
  static const _extentRatio = 0.22;

  final String label;
  final VoidCallback onOpen;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      customSemanticsActions: {
        CustomSemanticsAction(label: '$label 상세 열기'): onOpen,
      },
      child: Slidable(
        key: ValueKey('allocation-detail-$label'),
        groupTag: _groupTag,
        endActionPane: ActionPane(
          motion: const StretchMotion(),
          extentRatio: _extentRatio,
          dismissible: DismissiblePane(onDismissed: onOpen),
          children: [
            CustomSlidableAction(
              onPressed: (_) => onOpen(),
              backgroundColor: VisualSpec.surface.transparent,
              padding: VisualSpec.surface.swipeActionPadding,
              borderRadius: BorderRadius.zero,
              child: Align(
                alignment: Alignment.center,
                child: Icon(
                  VisualSpec.icon.chevronRight,
                  color: context.colors.primary,
                  size: VisualSpec.icon.sizeDefault,
                ),
              ),
            ),
          ],
        ),
        child: child,
      ),
    );
  }
}

class _InteractiveDonutChart extends StatelessWidget {
  const _InteractiveDonutChart({
    required this.size,
    required this.items,
    required this.selectedIndex,
    this.centerTitle,
    required this.centerValue,
    required this.onTapSlice,
  });

  final double size;
  final List<_AllocationItem> items;
  final int? selectedIndex;
  final String? centerTitle;
  final String centerValue;
  final ValueChanged<int> onTapSlice;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: GestureDetector(
        onTapUp: (details) {
          final box = context.findRenderObject() as RenderBox?;
          if (box == null) return;
          final local = box.globalToLocal(details.globalPosition);
          final index = _detectSliceIndex(local, Size.square(size), items);
          if (index != null) {
            onTapSlice(index);
          }
        },
        child: Stack(
          alignment: Alignment.center,
          children: [
            CustomPaint(
              size: Size.square(size),
              painter: _AllocationChartPainter(
                items: items,
                selectedIndex: selectedIndex,
              ),
            ),
            Padding(
              padding: EdgeInsets.all(
                size * ((1 - VisualSpec.chart.donutInnerHoleRatio) / 2),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if ((centerTitle ?? '').trim().isNotEmpty) ...[
                    Text(
                      centerTitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.typography.meta.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    SizedBox(height: context.spacing.xs / 2),
                  ],
                  SizedBox(
                    width: double.infinity,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        centerValue,
                        maxLines: 1,
                        overflow: TextOverflow.visible,
                        style: context.typography.cardTitle.copyWith(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontWeight: AppFontWeights.semibold,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

int? _detectSliceIndex(Offset point, Size size, List<_AllocationItem> items) {
  if (items.isEmpty) return null;
  final center = size.center(Offset.zero);
  final vector = point - center;
  final distance = vector.distance;
  final outerRadius = (size.shortestSide / 2) - 1;
  final innerRadius = outerRadius - VisualSpec.chart.donutStrokeSelected;

  if (distance < innerRadius || distance > outerRadius) {
    return null;
  }

  const startAngle = -math.pi / 2;
  final gap = VisualSpec.chart.donutSliceGap / math.max(outerRadius, 1);
  var tapAngle = math.atan2(vector.dy, vector.dx);
  while (tapAngle < startAngle) {
    tapAngle += math.pi * 2;
  }

  var currentAngle = startAngle;
  for (var i = 0; i < items.length; i++) {
    final rawSweep = (items[i].ratio / 100) * math.pi * 2;
    final sweep = math.max(0.0, rawSweep - gap);
    final start = currentAngle;
    final end = currentAngle + sweep;
    if (tapAngle >= start && tapAngle <= end) {
      return i;
    }
    currentAngle += sweep + gap;
  }
  return null;
}

class _AllocationChartPainter extends CustomPainter {
  _AllocationChartPainter({required this.items, required this.selectedIndex});

  final List<_AllocationItem> items;
  final int? selectedIndex;

  @override
  void paint(Canvas canvas, Size size) {
    if (items.isEmpty) return;

    final rect = Offset.zero & size;
    const startAngle = -math.pi / 2;
    final gap =
        VisualSpec.chart.donutSliceGap / math.max(size.shortestSide / 2, 1);
    var currentAngle = startAngle;

    for (var i = 0; i < items.length; i++) {
      final rawSweep = (items[i].ratio / 100) * math.pi * 2;
      final sweep = math.max(0.0, rawSweep - gap);
      final isSelected = selectedIndex == i;
      final strokeWidth = isSelected
          ? VisualSpec.chart.donutStrokeSelected
          : VisualSpec.chart.donutStroke;
      final paint = Paint()
        ..color = selectedIndex == null || isSelected
            ? items[i].color
            : items[i].color.withValues(
                alpha: VisualSpec.chart.donutUnselectedAlpha,
              )
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round;

      final arcRect = Rect.fromCircle(
        center: rect.center,
        radius: (size.shortestSide / 2) - (strokeWidth / 2),
      );
      canvas.drawArc(arcRect, currentAngle, sweep, false, paint);
      currentAngle += sweep + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _AllocationChartPainter oldDelegate) {
    return oldDelegate.items != items ||
        oldDelegate.selectedIndex != selectedIndex;
  }
}

class _RebalancingEntry {
  const _RebalancingEntry({
    required this.icon,
    required this.label,
    required this.currentRatio,
    required this.targetRatio,
    required this.deltaRatioPp,
    required this.deltaAmount,
  });

  final IconData icon;
  final String label;
  final double currentRatio;
  final double targetRatio;
  final double deltaRatioPp;
  final double deltaAmount;

  String get ratioChange {
    var digits = 1;
    while (deltaAmount.round() != 0 &&
        digits < 12 &&
        currentRatio.toStringAsFixed(digits) ==
            targetRatio.toStringAsFixed(digits)) {
      digits++;
    }
    return '${currentRatio.toStringAsFixed(digits)}% → ${targetRatio.toStringAsFixed(digits)}%';
  }

  String get adjustment {
    if (deltaAmount.round() == 0) return '조정 없음';
    return '${_formatCurrency(deltaAmount.abs())} ${deltaAmount > 0 ? '늘리기' : '줄이기'}';
  }
}

List<_RebalancingEntry> _buildRebalanceEntries({
  required List<_AllocationItem> items,
  required Map<int, double> targetRatios,
}) {
  if (items.isEmpty) return const [];

  final totalValue = items.fold<double>(0, (sum, item) => sum + item.amount);

  final entries = items.map((item) {
    final targetRatio = targetRatios[item.assetId] ?? 0.0;
    final targetAmount = totalValue * (targetRatio / 100);
    final deltaAmount = targetAmount - item.amount;
    return _RebalancingEntry(
      icon: item.icon,
      label: item.label,
      currentRatio: item.ratio,
      targetRatio: targetRatio,
      deltaRatioPp: item.ratio - targetRatio,
      deltaAmount: deltaAmount,
    );
  }).toList();

  entries.sort((a, b) => b.deltaAmount.abs().compareTo(a.deltaAmount.abs()));
  return entries;
}

class _RebalancingSectionCard extends StatelessWidget {
  const _RebalancingSectionCard({
    required this.entries,
    required this.onOpenTargetSheet,
  });

  final List<_RebalancingEntry> entries;
  final VoidCallback onOpenTargetSheet;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      title: '리밸런싱',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            entries.isEmpty
                ? '자산군별 목표 비중을 설정해 주세요.'
                : '현재 비중과 목표 비중을 비교해 조정 금액을 계산합니다.',
            style: context.typography.meta,
          ),
          SizedBox(height: context.spacing.md),
          for (var i = 0; i < entries.length; i++) ...[
            RebalanceRow(
              icon: entries[i].icon,
              title: entries[i].label,
              helper: entries[i].ratioChange,
              value: entries[i].adjustment,
              valueColor: entries[i].deltaAmount >= 0
                  ? context.colors.positiveOn
                  : context.colors.negativeOn,
              singleLine: false,
            ),
            if (i != entries.length - 1) AppDivider(),
          ],
          SizedBox(height: context.spacing.md),
          AppPrimaryButton(label: '목표 비중 설정', onPressed: onOpenTargetSheet),
          SizedBox(height: context.spacing.xs),
          SizedBox(
            width: double.infinity,
            child: Text(
              '목표 비중은 합계 100%여야 저장됩니다.',
              style: context.typography.caption,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}

String _formatCurrency(double amount) {
  return MoneyfyDisplayCurrencySettings.formatAmountFromKrw(amount);
}

class _PortfolioPageData {
  const _PortfolioPageData({required this.assets, required this.targetRatios});

  const _PortfolioPageData.empty() : assets = const [], targetRatios = const {};

  final List<AssetItem> assets;
  final Map<int, double> targetRatios;
}

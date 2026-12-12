import 'package:moneyfy/widgets/app_refresh_indicator.dart';
import 'package:moneyfy/utils/monthly_pivot.dart';
import '../widgets/portfolio_instrument_search.dart';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/chips/delta_chip.dart';
import 'package:moneyfy/components/chips/moneyfy_pill.dart';
import 'package:moneyfy/components/formatters/number_format.dart' as app_number;
import 'package:moneyfy/components/icons/app_icon.dart';
import 'package:moneyfy/components/icons/app_icon_button.dart';
import 'package:moneyfy/components/panels/app_detail_section.dart';
import 'package:moneyfy/components/panels/app_floating_menu_surface.dart';
import 'package:moneyfy/components/panels/app_inner_panel.dart';
import 'package:moneyfy/components/rows/asset_row.dart';
import 'package:moneyfy/components/rows/transaction_history_row.dart';
import 'package:moneyfy/components/feedback/app_snackbar.dart';
import 'package:moneyfy/components/separators/app_divider.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/models/market_snapshot.dart';
import 'package:moneyfy/navigation/moneyfy_navigation.dart';
import 'package:moneyfy/navigation/moneyfy_routes.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/widgets/moneyfy_ui.dart';
import 'forms/asset_form_page.dart';
import 'forms/cash_account_form_page.dart';
import 'forms/holding_form_page.dart';

typedef _HoldingRowQuotes = ({
  Future<HoldingMarketSnapshot> stored,
  Future<HoldingMarketSnapshot> latest,
});

enum _HoldingSortOption {
  custom('기본순'),
  profitRateDesc('수익률 높은순'),
  profitRateAsc('수익률 낮은순'),
  profitDesc('수익 높은순'),
  profitAsc('수익 낮은순');

  const _HoldingSortOption(this.label);

  final String label;
}

Color _iconTone(BuildContext context) =>
    Theme.of(context).colorScheme.onSurfaceVariant;

const double _kComparisonValueEpsilon = 1.0;

class AssetDetailPage extends StatefulWidget {
  const AssetDetailPage({super.key, required this.assetId, this.assetClientId});

  final int assetId;
  final String? assetClientId;

  @override
  State<AssetDetailPage> createState() => _AssetDetailPageState();
}

class _AssetDetailPageState extends State<AssetDetailPage> {
  static const String _kSlidableGroupTag = 'asset_detail_slidable_group';
  static const double _kAssetRowHeight = 80;
  static const double _kAssetDividerHeight = 1;
  static const double _kHiddenOverlap = _kAssetRowHeight;
  static const double _kHiddenLeadingSlot = _kAssetRowHeight;

  _HoldingSortOption _holdingSortOption = _HoldingSortOption.custom;
  bool _isHeroDetailExpanded = false;
  final _showHoldingMarketQuote = ValueNotifier(false);

  @override
  void dispose() {
    _showHoldingMarketQuote.dispose();
    super.dispose();
  }

  final _instrumentSearchKey = GlobalKey();
  bool _wasWaitingForFirstFunding = false;
  final Map<String, _HoldingRowQuotes> _holdingMarketSnapshots = {};
  late Future<_AssetDetailData?> _detailFuture;
  int _detailGeneration = 0;
  bool _changingLifecycle = false;
  int _missingAssetRetryCount = 0;
  static const int _kMaxMissingAssetRetries = 3;

  @override
  void initState() {
    super.initState();
    // Start visible quote reads after layout, including on the first frame.
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    _detailFuture = _loadAndRecover(++_detailGeneration);
  }

  void _reloadDetail({bool resetMissingRetry = true}) {
    if (!mounted) return;
    setState(() {
      if (resetMissingRetry) {
        _missingAssetRetryCount = 0;
      }
      _holdingMarketSnapshots.clear();
      _detailFuture = _loadAndRecover(++_detailGeneration);
    });
  }

  void _scheduleMissingAssetRetry() {
    if (!mounted) return;
    _missingAssetRetryCount += 1;
    final delayMs = 180 * _missingAssetRetryCount;
    Future<void>.delayed(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      _reloadDetail(resetMissingRetry: false);
    });
  }

  Future<void> _refreshPage() async {
    await MarketDataService.instance.refreshAllMarketData();
    _reloadDetail();
  }

  Future<void> _editAsset(AssetItem item) async {
    final changed = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => AssetFormPage(item: item)));

    if (changed == true && mounted) {
      _reloadDetail();
    }
  }

  Future<void> _deleteAsset(AssetItem item) async {
    final assetId = await _resolveCurrentAssetId(item);
    if (assetId == null) return;
    final confirmed = await _confirmDelete(
      title: '자산군 삭제',
      message: '${item.displayName} 자산군을 삭제하시겠습니까?',
    );
    if (confirmed != true) return;
    try {
      await AppDatabase.instance.deleteAssetItem(assetId);
      if (SyncService.instance.canSync) {
        await SyncService.instance.syncNow(reason: 'delete_asset');
      }
      if (mounted) Navigator.of(context).pop();
    } on StateError catch (error) {
      if (mounted) AppSnackBar.showError(context, error.message.toString());
    }
  }

  Future<void> _changeAssetLifecycle(AssetItem item) async {
    if (_changingLifecycle) return;
    final closed = !item.isClosed;
    if (closed && item.pendingClosed == null) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('자산군 사용 종료'),
          content: const Text(
            '현재 포트폴리오와 신규 거래 목록에서 제외됩니다. 과거 거래와 스냅샷은 계속 볼 수 있습니다.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('취소'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('사용 종료'),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted || _changingLifecycle) return;
    }
    setState(() => _changingLifecycle = true);
    try {
      final db = AppDatabase.instance;
      final assetId = await _resolveCurrentAssetId(item);
      if (assetId == null) return;
      final sync = SyncService.instance;
      if (item.pendingClosed == null) {
        await db.setAssetClosed(
          assetId,
          closed: closed,
          awaitRemoteConfirmation:
              sync.canSync || await db.localDataOwner() != null,
        );
      }
      if (sync.canSync) await sync.syncNow(reason: 'asset_lifecycle');
      final current = await _lookupAsset(assetId, item.clientId);
      if (!mounted) return;
      if (current?.pendingClosed != null) {
        AppSnackBar.showInfo(context, '연결되면 요청을 동기화합니다.');
      } else if (current?.isClosed != closed) {
        AppSnackBar.showError(context, '요청을 적용하지 못했어요. 최신 잔량과 잔액을 확인해 주세요.');
      } else {
        AppSnackBar.showInfo(
          context,
          closed ? '자산군 사용을 종료했어요.' : '자산군을 다시 사용할 수 있어요.',
        );
      }
    } on StateError catch (error) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('자산군 상태 확인'),
          content: Text(error.message.toString()),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('확인'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _changingLifecycle = false);
        _reloadDetail();
      }
    }
  }

  Widget _closedAssetDetail(_AssetDetailData data) {
    final item = data.item;
    final records = data.history;
    final closedAt = item.closedAt?.toLocal();
    return ListView.builder(
      padding: EdgeInsets.all(context.spacing.lg),
      itemCount: records.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.displayName, style: context.typography.cardTitle),
              if (closedAt != null) Text('사용 종료 · ${_snapshotDate(closedAt)}'),
              TextButton(
                onPressed: _changingLifecycle
                    ? null
                    : () => _changeAssetLifecycle(item),
                child: Text(
                  item.pendingClosed != null ? '동기화 대기 · 다시 시도' : '다시 사용',
                ),
              ),
              SizedBox(height: context.spacing.lg),
              Text('과거 거래', style: context.typography.sectionTitle),
              if (records.isEmpty) const Text('표시할 거래 내역이 없어요.'),
            ],
          );
        }
        final record = records[index - 1];
        return TransactionHistoryRow(
          date: record.date,
          typeLabel: record.type,
          description: record.name,
          amountText: record.amount,
          amountColor: Theme.of(context).colorScheme.onSurface,
          priceDetail: null,
          showColumns: false,
          groupTag: _kSlidableGroupTag,
          onDelete: null,
        );
      },
    );
  }

  Future<bool?> _confirmDelete({
    required String title,
    required String message,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          AppGhostButton(
            expand: false,
            onPressed: () => Navigator.of(context).pop(false),
            label: '취소',
          ),
          AppDestructiveButton(
            expand: false,
            onPressed: () => Navigator.of(context).pop(true),
            label: '삭제',
            icon: Icons.delete_outline_rounded,
          ),
        ],
      ),
    );
  }

  Future<void> _openHoldingForm({
    int? assetId,
    HoldingItem? item,
    bool isCashAccount = false,
  }) async {
    final currentAssetId =
        assetId ?? (await _resolveCurrentAssetId(null)) ?? widget.assetId;
    if (!mounted) return;
    final bool? changed;
    if (item == null) {
      changed = isCashAccount
          ? await context.openCashAccountCreate(assetId: currentAssetId)
          : await context.openAssetBuyCreate(assetId: currentAssetId);
    } else {
      changed = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => isCashAccount
              ? CashAccountFormPage(assetId: currentAssetId, item: item)
              : HoldingFormPage(assetId: currentAssetId, item: item),
        ),
      );
    }

    if (changed == true && mounted) {
      _reloadDetail();
    }
  }

  Future<void> _openFirstDeposit(HoldingItem account) async {
    final holdingId = await _resolveCurrentHoldingId(account);
    final assetId = account.assetId;
    if (!mounted || holdingId == null || assetId == null) return;
    final changed = await context.openCashTransactionCreate(
      assetId: assetId,
      holdingId: holdingId,
      holdingClientId: account.clientId,
      defaultName: account.name,
      defaultType: '입금',
    );
    if (changed == true && mounted) _reloadDetail();
  }

  Future<void> _toggleHoldingHidden(HoldingItem holding) async {
    final holdingId = await _resolveCurrentHoldingId(holding);
    if (holdingId == null) return;
    await AppDatabase.instance.updateHoldingHidden(
      holdingId,
      !holding.isHidden,
    );
    if (!mounted) return;
    _reloadDetail();
  }

  Widget _buildHoldingRow(HoldingItem holding) {
    final cacheKey =
        '${holding.id}|${holding.clientId}|${holding.symbol}|'
        '${holding.exchangeCode}|${holding.currencyCode}|'
        '${holding.currentPrice}|${holding.quantity}';
    final generation = _detailGeneration;
    return VisibilityDetector(
      key: ValueKey((this, generation, cacheKey)),
      onVisibilityChanged: (info) {
        if (info.visibleBounds.isEmpty ||
            !mounted ||
            generation != _detailGeneration ||
            _holdingMarketSnapshots.containsKey(cacheKey)) {
          return;
        }
        _holdingMarketSnapshots[cacheKey] = (
          stored: MarketDataService.instance.fetchSnapshot(
            holding,
            policy: QuoteRead.cachedOnly,
          ),
          latest: MarketDataService.instance.fetchSnapshot(
            holding,
            policy: holding.hasCurrentPrice || holding.currencyCode.toUpperCase() == 'KRW'
                ? QuoteRead.summary
                : QuoteRead.normal,
          ),
        );
        setState(() {});
      },
      child: _HoldingRow(
        showMarketQuote: _showHoldingMarketQuote,
        holding: holding,
        marketQuotes: _holdingMarketSnapshots[cacheKey],
        onChanged: _reloadDetail,
        onToggleHidden: () => _toggleHoldingHidden(holding),
      ),
    );
  }

  Future<AssetItem?> _lookupAsset(int id, String? clientId) {
    final db = AppDatabase.instance;
    return clientId != null && clientId.trim().isNotEmpty
        ? db.fetchAssetByClientId(clientId, includeClosed: true)
        : db.fetchAssetById(id, includeClosed: true);
  }

  Future<int?> _resolveCurrentAssetId(AssetItem? item) async =>
      (await _lookupAsset(
        item?.id ?? widget.assetId,
        item?.clientId ?? widget.assetClientId,
      ))?.id;

  Future<int?> _resolveCurrentHoldingId(HoldingItem holding) async {
    final id = holding.id;
    if (id != null) {
      final byId = await AppDatabase.instance.fetchHoldingById(id);
      if (byId?.id != null) return byId!.id;
    }

    final clientId = holding.clientId;
    if (clientId != null && clientId.trim().isNotEmpty) {
      final byClientId = await AppDatabase.instance.fetchHoldingByClientId(
        clientId,
      );
      if (byClientId?.id != null) return byClientId!.id;
    }
    return null;
  }

  Future<_AssetDetailData?> _loadAndRecover(int generation) async {
    final data = await _loadAssetDetailData();
    if (data != null && !data.item.isClosed && data.item.pendingClosed == null) {
      _recoverPrices(data.item, generation);
    }
    return data;
  }

  Future<void> _recoverPrices(AssetItem item, int generation) async {
    bool active() => mounted && _detailGeneration == generation;
    if (!active()) return;
    try {
      await MarketDataService.instance.recoverMissingHoldingPrices(
        item.holdings,
        stillNeeded: active,
        onPriceAvailable: () {
          if (!active()) return;
          setState(() {
            _detailFuture = _loadAssetDetailData();
          });
        },
      );
    } catch (error) {
      debugPrint('Asset price recovery failed: ${error.runtimeType}');
    }
  }

  @override
  void didUpdateWidget(covariant AssetDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.assetId != oldWidget.assetId || widget.assetClientId != oldWidget.assetClientId) {
      _reloadDetail();
    }
  }

  Future<_AssetDetailData?> _loadAssetDetailData() async {
    final item = await _fetchAssetByIdWithRetry(
      assetId: widget.assetId,
      assetClientId: widget.assetClientId,
    );
    if (item == null) return null;
    if (item.isClosed || item.pendingClosed != null) {
      return _AssetDetailData(
        item: item,
        canDelete: false,
        history: await AppDatabase.instance.fetchAssetHistory(
          item.id ?? widget.assetId,
        ),
        monthlyProfit: 0,
        monthlyProfitRate: 0,
        hasMonthlyComparison: false,
        dailyProfit: 0,
        dailyProfitRate: 0,
        hasDailyComparison: false,
      );
    }
    final now = DateTime.now();

    final totalValuationAmount = item.visibleHoldings.fold<double>(
      0,
      (sum, holding) => sum + holding.valuationAmount,
    );

    final comparisonSnapshotDate = _previousMonthComparisonDate(now);
    final previousDayDate = _snapshotDate(
      now.subtract(const Duration(days: 1)),
    );
    final twoDaysAgoDate = _snapshotDate(now.subtract(const Duration(days: 2)));

    double? previousSnapshotValue;
    final comparisonValue = await _resolveAssetComparisonValueFromRawSnapshot(
      snapshotDate: comparisonSnapshotDate,
      asset: item,
    );

    if (comparisonValue != null) {
      previousSnapshotValue = comparisonValue;
    } else {
      final snapshots = await AppDatabase.instance
          .fetchRecentPortfolioSnapshots(maxDates: 2);
      if (snapshots.length >= 2) {
        final fallbackDate = snapshots[snapshots.length - 2].snapshotDate;
        previousSnapshotValue =
            await _resolveAssetComparisonValueFromRawSnapshot(
              snapshotDate: fallbackDate,
              asset: item,
            ) ??
            previousSnapshotValue;
      }
    }

    final hasMonthlyComparison = _isUsableComparisonValue(
      previousSnapshotValue,
    );
    final monthlyPreviousValue = previousSnapshotValue ?? 0.0;
    final monthlyProfit = hasMonthlyComparison
        ? totalValuationAmount - monthlyPreviousValue
        : 0.0;
    final monthlyProfitRate = !hasMonthlyComparison || monthlyPreviousValue == 0
        ? 0.0
        : (monthlyProfit / monthlyPreviousValue) * 100;
    final previousDaySnapshotValue =
        await _resolveAssetComparisonValueFromRawSnapshot(
          snapshotDate: previousDayDate,
          asset: item,
        );
    final twoDaysAgoValue = await _resolveAssetComparisonValueFromRawSnapshot(
      snapshotDate: twoDaysAgoDate,
      asset: item,
    );
    final previousDayComparison = _AssetDailyComparison(
      previousValue: previousDaySnapshotValue ?? twoDaysAgoValue,
    );
    final hasDailyComparison = _isUsableComparisonValue(
      previousDayComparison.previousValue,
    );
    final previousDayValue = previousDayComparison.previousValue ?? 0;
    final dailyProfit = hasDailyComparison
        ? totalValuationAmount - previousDayValue
        : 0.0;
    final dailyProfitRate = !hasDailyComparison || previousDayValue == 0
        ? 0.0
        : (dailyProfit / previousDayValue) * 100;
    return _AssetDetailData(
      item: item,
      canDelete: await AppDatabase.instance.canDeleteEmptyAsset(
        item.id ?? widget.assetId,
      ),
      monthlyProfit: monthlyProfit,
      monthlyProfitRate: monthlyProfitRate,
      hasMonthlyComparison: hasMonthlyComparison,
      dailyProfit: dailyProfit,
      dailyProfitRate: dailyProfitRate,
      hasDailyComparison: hasDailyComparison,
    );
  }

  Future<AssetItem?> _fetchAssetByIdWithRetry({
    required int assetId,
    String? assetClientId,
  }) async {
    final normalizedClientId = assetClientId?.trim() ?? '';
    for (var attempt = 0; attempt < 8; attempt++) {
      try {
        final item = await _lookupAsset(assetId, normalizedClientId);
        if (item != null) return item;
      } catch (_) {
        // Transient DB/read contention can happen around app startup/sync.
      }
      if (attempt < 7) {
        await Future<void>.delayed(const Duration(milliseconds: 180));
      }
    }
    return null;
  }

  Future<double?> _resolveAssetComparisonValueFromRawSnapshot({
    required String snapshotDate,
    required AssetItem asset,
  }) async {
    final results = await Future.wait<Object?>([
      AppDatabase.instance.fetchPortfolioSnapshotByDate(snapshotDate),
      AppDatabase.instance.fetchPortfolioSnapshotItemsByDates([snapshotDate]),
      AppDatabase.instance.fetchPortfolioSnapshotHoldingItemsByDates([
        snapshotDate,
      ]),
      AppDatabase.instance.fetchPortfolioSnapshotCashAccountsByDates([
        snapshotDate,
      ]),
    ]);

    final snapshot = results[0] as DailyPortfolioSnapshot?;
    final assetRows = results[1] as List<DailyPortfolioSnapshotItem>;
    final holdingRows = results[2] as List<DailyPortfolioSnapshotHoldingItem>;
    final cashRows = results[3] as List<SnapshotCashAccountRecord>;
    final snapshotExchangeRate = snapshot?.exchangeRate ?? 1.0;
    final aggregateValue = _findSnapshotAssetValue(
      assetRows: assetRows,
      asset: asset,
    );
    if (aggregateValue != null) return aggregateValue;

    return _sumRawSnapshotVisibleAssetValues(
      asset: asset,
      holdingRows: holdingRows,
      cashRows: cashRows,
      snapshotExchangeRate: snapshotExchangeRate,
    );
  }

  double? _findSnapshotAssetValue({
    required List<DailyPortfolioSnapshotItem> assetRows,
    required AssetItem asset,
  }) {
    final targetAssetId = asset.id;
    final targetAssetTitle = _normalizeAssetTitle(asset.displayName);

    for (final row in assetRows) {
      if (targetAssetId != null && row.assetId == targetAssetId) {
        return row.totalValuationAmount;
      }
    }

    for (final row in assetRows) {
      final rowTitle = _normalizeAssetTitle(row.assetTitle);
      if (targetAssetTitle.isNotEmpty && rowTitle == targetAssetTitle) {
        return row.totalValuationAmount;
      }
    }

    return null;
  }

  double? _sumRawSnapshotVisibleAssetValues({
    required AssetItem asset,
    required List<DailyPortfolioSnapshotHoldingItem> holdingRows,
    required List<SnapshotCashAccountRecord> cashRows,
    required double snapshotExchangeRate,
  }) {
    final targetAssetId = asset.id;
    final targetAssetTitle = _normalizeAssetTitle(asset.displayName);
    final hiddenInvestmentHoldings = asset.holdings
        .where((holding) => !_isCashLikeHolding(holding))
        .where((holding) => holding.isHidden)
        .toList(growable: false);
    final hiddenCashHoldings = asset.holdings
        .where((holding) => _isCashLikeHolding(holding))
        .where((holding) => holding.isHidden)
        .toList(growable: false);

    final hiddenHoldingIds = hiddenInvestmentHoldings
        .map((holding) => holding.id)
        .whereType<int>()
        .toSet();
    final hiddenHoldingKeys = hiddenInvestmentHoldings
        .map(
          (holding) =>
              '${_normalizeAssetTitle(holding.name)}|${_normalizeAssetTitle(holding.symbol)}',
        )
        .where((key) => key != '|')
        .toSet();
    final hiddenCashAccountIds = hiddenCashHoldings
        .map((holding) => holding.id)
        .whereType<int>()
        .where((id) => id < 0)
        .map((id) => id.abs())
        .toSet();
    final hiddenCashAccountKeys = hiddenCashHoldings
        .map(
          (holding) =>
              '${_normalizeAssetTitle(holding.name)}|${_normalizeAssetTitle(holding.currencyCode)}',
        )
        .where((key) => key != '|')
        .toSet();

    bool rowMatchesAsset({
      required int? rowAssetId,
      required String rowAssetTitle,
    }) {
      final normalizedTitle = _normalizeAssetTitle(rowAssetTitle);
      return targetAssetId != null && rowAssetId == targetAssetId ||
          (targetAssetTitle.isNotEmpty && normalizedTitle == targetAssetTitle);
    }

    var matchedAssetRows = false;
    var includedRows = false;
    var total = 0.0;

    for (final row in holdingRows) {
      if (!rowMatchesAsset(
        rowAssetId: row.assetId,
        rowAssetTitle: row.assetTitle,
      )) {
        continue;
      }
      matchedAssetRows = true;
      final holdingKey =
          '${_normalizeAssetTitle(row.holdingName)}|${_normalizeAssetTitle(row.holdingSymbol)}';
      final isHiddenHolding =
          row.holdingId != null && hiddenHoldingIds.contains(row.holdingId) ||
          (holdingKey != '|' && hiddenHoldingKeys.contains(holdingKey));
      if (isHiddenHolding) continue;
      includedRows = true;
      total += row.totalValuationAmount;
    }

    for (final row in cashRows) {
      if (!rowMatchesAsset(
        rowAssetId: row.assetId,
        rowAssetTitle: row.assetTitle,
      )) {
        continue;
      }
      matchedAssetRows = true;
      final cashKey =
          '${_normalizeAssetTitle(row.cashAccountName)}|${_normalizeAssetTitle(row.currencyCode)}';
      final isHiddenCash =
          row.cashAccountId != null &&
              hiddenCashAccountIds.contains(row.cashAccountId) ||
          (cashKey != '|' && hiddenCashAccountKeys.contains(cashKey));
      if (isHiddenCash) continue;
      includedRows = true;
      final isUsd = row.currencyCode.trim().toUpperCase() == 'USD';
      total += isUsd ? row.balance * snapshotExchangeRate : row.balance;
    }

    if (!matchedAssetRows) return null;
    return includedRows ? total : 0.0;
  }

  String _normalizeAssetTitle(String value) {
    return value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: context.colors.neutralBackground,
      appBar: AppBar(
        backgroundColor: context.colors.neutralBackground,
        elevation: 0,
      ),
      body: FutureBuilder<_AssetDetailData?>(
        key: ValueKey((widget.assetId, widget.assetClientId)),
        future: _detailFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting &&
              snapshot.data == null) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            if (_missingAssetRetryCount < _kMaxMissingAssetRetries) {
              _scheduleMissingAssetRetry();
              return const Center(child: CircularProgressIndicator());
            }
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('자산 정보를 불러오지 못했습니다.'),
                  SizedBox(height: context.spacing.xs + context.spacing.xs / 4),
                  TextButton(
                    onPressed: () => _reloadDetail(resetMissingRetry: true),
                    child: const Text('다시 시도'),
                  ),
                ],
              ),
            );
          }

          final data = snapshot.data;
          if (data == null) {
            if (_missingAssetRetryCount < _kMaxMissingAssetRetries) {
              _scheduleMissingAssetRetry();
              return const Center(child: CircularProgressIndicator());
            }
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('자산 정보를 찾을 수 없습니다.'),
                  SizedBox(height: context.spacing.xs + context.spacing.xs / 4),
                  TextButton(
                    onPressed: () => _reloadDetail(resetMissingRetry: true),
                    child: const Text('다시 시도'),
                  ),
                ],
              ),
            );
          }
          final item = data.item;
          if (item.isClosed || item.pendingClosed != null) {
            return _closedAssetDetail(data);
          }
          final holdings = _sortHoldings(item.holdings);
          final investmentHoldings = holdings
              .where((holding) => !_isCashLikeHolding(holding))
              .where((holding) => !holding.isClosedInvestmentPosition)
              .toList(growable: false);
          final visibleInvestmentHoldings = investmentHoldings
              .where((holding) => !holding.isHidden)
              .toList(growable: false);
          final hiddenInvestmentHoldings = investmentHoldings
              .where((holding) => holding.isHidden)
              .toList(growable: false);
          final cashLikeHoldings = holdings
              .where((holding) => _isCashLikeHolding(holding))
              .toList(growable: false);
          final visibleCashLikeHoldings = cashLikeHoldings
              .where((holding) => !holding.isHidden)
              .toList(growable: false);
          final hiddenCashLikeHoldings = cashLikeHoldings
              .where((holding) => holding.isHidden)
              .toList(growable: false);
          final missingPrices = visibleInvestmentHoldings.where((holding) => !holding.hasCurrentPrice).length;
          final visibleHoldings = item.visibleHoldings;
          final totalValuationAmount = visibleHoldings.fold<double>(
            0,
            (sum, holding) => sum + holding.valuationAmount,
          );
          final totalProfitAmount = visibleHoldings.fold<double>(
            0,
            (sum, holding) => sum + holding.profitAmount,
          );
          final totalPurchaseAmount = visibleHoldings.fold<double>(
            0,
            (sum, holding) => sum + holding.purchaseAmount,
          );
          final valuationProfitRate = totalPurchaseAmount == 0
              ? 0.0
              : ((totalProfitAmount / totalPurchaseAmount) * 100);
          final monthlyProfit = data.monthlyProfit;
          final monthlyProfitRate = data.monthlyProfitRate;
          final hasMonthlyComparison = data.hasMonthlyComparison;
          final dailyProfit = data.dailyProfit;
          final dailyProfitRate = data.dailyProfitRate;
          final hasDailyComparison = data.hasDailyComparison;
          final valuationDisplayValue = _formatSignedCurrency(
            totalProfitAmount,
          );
          final monthlyDisplayValue = hasMonthlyComparison
              ? _formatSignedCurrency(monthlyProfit)
              : '-';
          final dailyDisplayValue = hasDailyComparison
              ? _formatSignedCurrency(dailyProfit)
              : '-';
          final isCashAssetGroup = item.assetType == '현금';
          final isBeforeFirstBuy =
              !isCashAssetGroup && holdings.every(_isCashLikeHolding);
          final settlementAccounts = <String, HoldingItem>{};
          if (isBeforeFirstBuy) {
            for (final account in item.holdings) {
              if ((account.id ?? 0) < 0 &&
                  (item.assetType != '코인' || account.currencyCode == 'KRW')) {
                settlementAccounts.putIfAbsent(
                  account.currencyCode,
                  () => account,
                );
              }
            }
          }
          final hasFunding = settlementAccounts.values.any(
            (account) => account.quantity > 0,
          );
          if (_wasWaitingForFirstFunding && isBeforeFirstBuy && hasFunding) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final searchContext = _instrumentSearchKey.currentContext;
              if (searchContext == null ||
                  ModalRoute.of(searchContext)?.isCurrent == false) {
                return;
              }
              Scrollable.ensureVisible(
                searchContext,
                alignmentPolicy:
                    ScrollPositionAlignmentPolicy.keepVisibleAtStart,
              );
            });
          }
          _wasWaitingForFirstFunding = isBeforeFirstBuy && !hasFunding;

          return SafeArea(
            child: AppRefreshIndicator(
              onRefresh: _refreshPage,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  context.contentHorizontalPadding,
                  context.spacing.sm,
                  context.contentHorizontalPadding,
                  context.spacing.sectionGap,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    MoneyfySurfaceCard(
                      padding: EdgeInsets.all(context.cardPadding()),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: context.colors.neutralSurfaceRaised,
                                  borderRadius: BorderRadius.circular(
                                    VisualSpec.surface.radiusCard,
                                  ),
                                ),
                                child: Icon(
                                  item.icon,
                                  color: _iconTone(context),
                                ),
                              ),
                              SizedBox(width: context.spacing.sm),
                              Expanded(
                                child: Text(
                                  item.displayName,
                                  style: context.typography.cardTitle.copyWith(
                                    fontWeight: AppFontWeights.semibold,
                                  ),
                                ),
                              ),
                              AppIconButton(
                                tooltip: '자산 수정',
                                onPressed: () => _editAsset(item),
                                icon: AppIconName.edit,
                                size: VisualSpec.icon.sizeSmall,
                                color: _iconTone(context),
                              ),
                              SizedBox(
                                width:
                                    context.spacing.xs + context.spacing.xs / 4,
                              ),
                              Container(
                                width: 1,
                                height: 24,
                                color: Theme.of(context)
                                    .colorScheme
                                    .outlineVariant
                                    .withValues(alpha: 0.7),
                              ),
                              SizedBox(
                                width:
                                    context.spacing.xs + context.spacing.xs / 4,
                              ),
                              if (data.canDelete)
                                AppIconButton(
                                  tooltip: '자산 삭제',
                                  onPressed: () => _deleteAsset(item),
                                  icon: AppIconName.delete,
                                  size: VisualSpec.icon.sizeSmall,
                                  color: _iconTone(context),
                                ),
                              IconButton(
                                tooltip: '사용 종료',
                                onPressed: _changingLifecycle
                                    ? null
                                    : () => _changeAssetLifecycle(item),
                                icon: const Icon(Icons.archive_outlined),
                                iconSize: VisualSpec.icon.sizeSmall,
                                color: _iconTone(context),
                              ),
                              if (item.isHidden)
                                Padding(
                                  padding: EdgeInsets.only(left: 6),
                                  child: Icon(
                                    Icons.visibility_off_rounded,
                                    size: 16,
                                    color: _iconTone(context),
                                  ),
                                ),
                            ],
                          ),
                          SizedBox(height: context.spacing.lg),
                          if (missingPrices > 0)
                            Align(
                              alignment: Alignment.centerRight,
                              child: Text('잠정 평가액 · 시세 미확인 $missingPrices종목'),
                            ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: Text(
                              totalValuationAmount == 0
                                  ? item.value
                                  : MoneyfyDisplayCurrencySettings.formatAmountFromKrw(
                                      totalValuationAmount,
                                    ),
                              style: context.typography.heroNumber.copyWith(
                                fontWeight: AppFontWeights.semibold,
                                height: 1,
                              ),
                            ),
                          ),
                          SizedBox(height: context.spacing.md),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onVerticalDragEnd: (details) {
                              final velocity = details.primaryVelocity ?? 0;
                              if (velocity > 120 && !_isHeroDetailExpanded) {
                                setState(() {
                                  _isHeroDetailExpanded = true;
                                });
                              } else if (velocity < -120 &&
                                  _isHeroDetailExpanded) {
                                setState(() {
                                  _isHeroDetailExpanded = false;
                                });
                              }
                            },
                            child: AnimatedSize(
                              duration: context.motion.fast,
                              curve: Curves.easeOutCubic,
                              alignment: Alignment.topCenter,
                              child: AppInnerPanel(
                                padding: EdgeInsets.all(
                                  context.cardPadding(),
                                ).copyWith(bottom: context.spacing.xs / 2),
                                child: Column(
                                  children: [
                                    _HeroMetricRow(
                                      label: isCashAssetGroup
                                          ? '전월 대비 증감'
                                          : '평가 손익',
                                      value: isCashAssetGroup
                                          ? monthlyDisplayValue
                                          : valuationDisplayValue,
                                      rawValue: isCashAssetGroup
                                          ? monthlyProfit
                                          : totalProfitAmount,
                                      percentValue: isCashAssetGroup
                                          ? monthlyProfitRate
                                          : valuationProfitRate,
                                      showDeltaChip: isCashAssetGroup
                                          ? hasMonthlyComparison
                                          : true,
                                    ),
                                    AnimatedSwitcher(
                                      duration: context.motion.fast,
                                      switchInCurve: Curves.easeOutCubic,
                                      switchOutCurve: Curves.easeInCubic,
                                      transitionBuilder: (child, animation) {
                                        return FadeTransition(
                                          opacity: animation,
                                          child: SizeTransition(
                                            sizeFactor: animation,
                                            alignment:
                                                AlignmentDirectional.topStart,
                                            child: child,
                                          ),
                                        );
                                      },
                                      child: _isHeroDetailExpanded
                                          ? Column(
                                              key: const ValueKey(
                                                'hero-expanded',
                                              ),
                                              children: [
                                                SizedBox(
                                                  height: context.spacing.md,
                                                ),
                                                if (!isCashAssetGroup)
                                                  _HeroMetricRow(
                                                    label: '전월 대비 증감',
                                                    value: monthlyDisplayValue,
                                                    rawValue: monthlyProfit,
                                                    percentValue:
                                                        monthlyProfitRate,
                                                    showDeltaChip:
                                                        hasMonthlyComparison,
                                                  ),
                                                if (!isCashAssetGroup)
                                                  SizedBox(
                                                    height: context.spacing.md,
                                                  ),
                                                _HeroMetricRow(
                                                  label: '전일 대비 증감',
                                                  value: dailyDisplayValue,
                                                  rawValue: dailyProfit,
                                                  percentValue: dailyProfitRate,
                                                  showDeltaChip:
                                                      hasDailyComparison,
                                                ),
                                              ],
                                            )
                                          : const SizedBox(
                                              key: ValueKey('hero-collapsed'),
                                            ),
                                    ),
                                    SizedBox(height: context.spacing.sm),
                                    const AppDivider(inset: 0),
                                    AppExpandIconButton(
                                      label: '자산군 상세',
                                      expanded: _isHeroDetailExpanded,
                                      onPressed: () {
                                        setState(() {
                                          _isHeroDetailExpanded =
                                              !_isHeroDetailExpanded;
                                        });
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      height: context.spacing.md + context.spacing.xs / 2,
                    ),
                    if (!isCashAssetGroup) ...[
                      PortfolioInstrumentSearch(
                        key: _instrumentSearchKey,
                        assetType: item.assetType,
                        assets: [item],
                        onHoldingClosed: _reloadDetail,
                      ),
                      SizedBox(height: context.spacing.md),
                      if (isBeforeFirstBuy &&
                          settlementAccounts.isNotEmpty &&
                          const {
                            '주식',
                            '펀드',
                            '코인',
                          }.contains(item.assetType)) ...[
                        _buildFirstBuyGuide(
                          item,
                          settlementAccounts.values,
                          hasFunding: hasFunding,
                        ),
                        SizedBox(height: context.spacing.md),
                      ],
                      _DetailSection(
                        title: '보유 정보',
                        wrapBodyWithInnerCard: false,
                        showHeaderTrailingDivider: false,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ValueListenableBuilder<bool>(
                              valueListenable: _showHoldingMarketQuote,
                              builder: (_, show, _) => _HoldingDisplayModeToggle(
                                showMarketQuote: show,
                                onChanged: (value) => _showHoldingMarketQuote.value = value,
                              ),
                            ),
                            SizedBox(width: context.spacing.xs),
                            PopupMenuButton<_HoldingSortOption>(
                              tooltip: '정렬',
                              initialValue: _holdingSortOption,
                              onSelected: (value) =>
                                  setState(() => _holdingSortOption = value),
                              color: context.surfaces.surfaceBase,
                              surfaceTintColor: Theme.of(
                                context,
                              ).colorScheme.surfaceTint,
                              elevation: 0,
                              offset: const Offset(0, 10),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  VisualSpec.surface.radiusCard,
                                ),
                                side: BorderSide(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .outlineVariant
                                      .withValues(alpha: 0.7),
                                ),
                              ),
                              menuPadding: EdgeInsets.symmetric(
                                vertical: context.spacing.xs,
                              ),
                              constraints: const BoxConstraints(minWidth: 190),
                              icon: AppIcon(
                                AppIconName.sort,
                                size: VisualSpec.icon.sizeSmall,
                              ),
                              itemBuilder: (context) => [
                                PopupMenuItem<_HoldingSortOption>(
                                  enabled: false,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: context.spacing.xs,
                                    vertical: context.spacing.xs / 2,
                                  ),
                                  child: _HoldingSortMenuCard(
                                    selected: _holdingSortOption,
                                  ),
                                ),
                              ],
                            ),
                            SizedBox(width: context.spacing.xs),
                            SizedBox(
                              height: VisualSpec.icon.sizeDefault,
                              child: VerticalDivider(
                                width: 1,
                                thickness: 1,
                                color: Theme.of(context)
                                    .colorScheme
                                    .outlineVariant
                                    .withValues(alpha: 0.8),
                              ),
                            ),
                            SizedBox(width: context.spacing.xs),
                            AppIconButton(
                              tooltip: '종목 추가',
                              onPressed: () =>
                                  _openHoldingForm(assetId: item.id),
                              icon: AppIconName.add,
                              size: VisualSpec.icon.sizeSmall,
                            ),
                          ],
                        ),
                        child: investmentHoldings.isEmpty
                            ? _buildEmptyDetailCard(
                                context,
                                title: '등록된 보유 종목이 없어요',
                                description: '종목을 검색하고 매수하세요.',
                              )
                            : _buildGroupedHoldingCards(
                                context: context,
                                visibleHoldings: visibleInvestmentHoldings,
                                hiddenHoldings: hiddenInvestmentHoldings,
                              ),
                      ),
                      SizedBox(height: context.spacing.md),
                    ],
                    _DetailSection(
                      title: '현금 계좌',
                      wrapBodyWithInnerCard: false,
                      trailing: AppIconButton(
                        tooltip: '현금 계좌 추가',
                        onPressed: () => _openHoldingForm(
                          assetId: item.id,
                          isCashAccount: true,
                        ),
                        icon: AppIconName.add,
                        size: VisualSpec.icon.sizeSmall,
                        color: _iconTone(context),
                      ),
                      child: cashLikeHoldings.isEmpty
                          ? _buildEmptyDetailCard(
                              context,
                              title: '등록된 현금 계좌가 없어요',
                              description: '+ 버튼을 눌러 현금 계좌를 추가하세요.',
                            )
                          : _buildGroupedCashAccountCards(
                              context: context,
                              visibleHoldings: visibleCashLikeHoldings,
                              hiddenHoldings: hiddenCashLikeHoldings,
                            ),
                    ),
                    if (true) ...[SizedBox(height: context.spacing.md)],
                    _DetailSection(
                      title: '메모',
                      trailing: AppIconButton(
                        tooltip: '메모 수정',
                        onPressed: () => _editAsset(item),
                        icon: AppIconName.edit,
                        size: VisualSpec.icon.sizeSmall,
                        color: _iconTone(context),
                      ),
                      child: Text(item.note, style: theme.textTheme.bodyMedium),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  List<HoldingItem> _sortHoldings(List<HoldingItem> holdings) {
    final sorted = List<HoldingItem>.from(holdings);
    switch (_holdingSortOption) {
      case _HoldingSortOption.custom:
        return sorted;
      case _HoldingSortOption.profitRateDesc:
        sorted.sort((a, b) => b.profitRate.compareTo(a.profitRate));
      case _HoldingSortOption.profitRateAsc:
        sorted.sort((a, b) => a.profitRate.compareTo(b.profitRate));
      case _HoldingSortOption.profitDesc:
        sorted.sort((a, b) => b.profitAmount.compareTo(a.profitAmount));
      case _HoldingSortOption.profitAsc:
        sorted.sort((a, b) => a.profitAmount.compareTo(b.profitAmount));
    }
    return sorted;
  }

  Future<void> _reorderHoldings(
    List<HoldingItem> visibleItems,
    int oldIndex,
    int newIndex,
  ) async {
    if (oldIndex == newIndex) return;

    final reordered = List<HoldingItem>.from(visibleItems);
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, moved);

    final assetId = await _resolveCurrentAssetId(null);
    final holdingIds = <int>[];
    for (final item in reordered) {
      final holdingId = await _resolveCurrentHoldingId(item);
      if (holdingId != null) holdingIds.add(holdingId);
    }
    if (assetId == null) {
      _reloadDetail();
      return;
    }
    if (holdingIds.length != reordered.length) {
      _reloadDetail();
      return;
    }

    try {
      await AppDatabase.instance.reorderHoldings(
        assetId: assetId,
        holdingIds: holdingIds,
      );
    } finally {
      _reloadDetail();
    }
  }

  Future<void> _reorderCashAccounts(
    List<HoldingItem> visibleItems,
    int oldIndex,
    int newIndex,
  ) async {
    if (oldIndex == newIndex) return;

    final reordered = List<HoldingItem>.from(visibleItems);
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, moved);

    final assetId = await _resolveCurrentAssetId(null);
    final cashAccountIds = <int>[];
    for (final item in reordered) {
      final cashAccountId = await _resolveCurrentHoldingId(item);
      if (cashAccountId != null) cashAccountIds.add(cashAccountId);
    }
    if (assetId == null) {
      _reloadDetail();
      return;
    }
    if (cashAccountIds.length != reordered.length) {
      _reloadDetail();
      return;
    }

    try {
      await AppDatabase.instance.reorderCashAccounts(
        assetId: assetId,
        cashAccountIds: cashAccountIds,
      );
    } finally {
      _reloadDetail();
    }
  }

  Widget _buildGroupedHoldingCards({
    required BuildContext context,
    required List<HoldingItem> visibleHoldings,
    required List<HoldingItem> hiddenHoldings,
  }) {
    if (hiddenHoldings.isEmpty || visibleHoldings.isEmpty) {
      return _buildHoldingCard(
        context,
        hiddenHoldings.isEmpty ? visibleHoldings : hiddenHoldings,
        reorderable: true,
      );
    }
    final frontHeight = _assetCardHeight(
      rowCount: visibleHoldings.length,
      includeLeadingEmptySlot: false,
    );
    final hiddenHeight = _assetCardHeight(
      rowCount: hiddenHoldings.length,
      includeLeadingEmptySlot: true,
    );
    final hiddenTop = frontHeight - _kHiddenOverlap;
    final totalHeight = frontHeight + hiddenHeight - _kHiddenOverlap;

    return SizedBox(
      height: totalHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: hiddenTop,
            child: _buildHoldingCard(
              context,
              hiddenHoldings,
              leadingEmptySlot: true,
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: _buildHoldingCard(
              context,
              visibleHoldings,
              reorderable: true,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHoldingCard(
    BuildContext context,
    List<HoldingItem> items, {
    bool leadingEmptySlot = false,
    bool reorderable = false,
  }) {
    return AppInnerPanel(
      padding: EdgeInsets.zero,
      child: SlidableAutoCloseBehavior(
        child: reorderable
            ? ReorderableListView.builder(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: items.length,
                onReorderItem: (oldIndex, newIndex) =>
                    _reorderHoldings(items, oldIndex, newIndex),
                itemBuilder: (context, index) {
                  final holding = items[index];
                  return Column(
                    key: ValueKey(
                      'holding-reorder-${holding.id ?? holding.name}-$index',
                    ),
                    children: [
                      ReorderableDelayedDragStartListener(
                        index: index,
                        child: _buildHoldingRow(holding),
                      ),
                      if (index != items.length - 1) const AppDivider(inset: 0),
                    ],
                  );
                },
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (leadingEmptySlot) const _HiddenLeadingSlot(),
                  for (var index = 0; index < items.length; index++) ...[
                    _buildHoldingRow(items[index]),
                    if (index != items.length - 1) const AppDivider(inset: 0),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _buildGroupedCashAccountCards({
    required BuildContext context,
    required List<HoldingItem> visibleHoldings,
    required List<HoldingItem> hiddenHoldings,
  }) {
    if (hiddenHoldings.isEmpty || visibleHoldings.isEmpty) {
      return _buildCashAccountCardList(
        hiddenHoldings.isEmpty ? visibleHoldings : hiddenHoldings,
        reorderable: true,
      );
    }
    final frontHeight = _assetCardHeight(
      rowCount: visibleHoldings.length,
      includeLeadingEmptySlot: false,
    );
    final hiddenHeight = _assetCardHeight(
      rowCount: hiddenHoldings.length,
      includeLeadingEmptySlot: true,
    );
    final hiddenTop = frontHeight - _kHiddenOverlap;
    final totalHeight = frontHeight + hiddenHeight - _kHiddenOverlap;

    return SizedBox(
      height: totalHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: hiddenTop,
            child: _buildCashAccountCardList(
              hiddenHoldings,
              leadingEmptySlot: true,
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: _buildCashAccountCardList(
              visibleHoldings,
              reorderable: true,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCashAccountCardList(
    List<HoldingItem> items, {
    bool leadingEmptySlot = false,
    bool reorderable = false,
  }) {
    return AppInnerPanel(
      padding: EdgeInsets.zero,
      child: SlidableAutoCloseBehavior(
        child: reorderable
            ? ReorderableListView.builder(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: items.length,
                onReorderItem: (oldIndex, newIndex) =>
                    _reorderCashAccounts(items, oldIndex, newIndex),
                itemBuilder: (context, index) {
                  final holding = items[index];
                  return Column(
                    key: ValueKey(
                      'cash-reorder-${holding.id ?? holding.name}-$index',
                    ),
                    children: [
                      ReorderableDelayedDragStartListener(
                        index: index,
                        child: _CashAccountCard(
                          holding: holding,
                          onChanged: _reloadDetail,
                          onToggleHidden: () => _toggleHoldingHidden(holding),
                        ),
                      ),
                      if (index != items.length - 1) const AppDivider(inset: 0),
                    ],
                  );
                },
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (leadingEmptySlot) const _HiddenLeadingSlot(),
                  for (var index = 0; index < items.length; index++) ...[
                    _CashAccountCard(
                      holding: items[index],
                      onChanged: _reloadDetail,
                      onToggleHidden: () => _toggleHoldingHidden(items[index]),
                    ),
                    if (index != items.length - 1) const AppDivider(inset: 0),
                  ],
                ],
              ),
      ),
    );
  }

  double _assetCardHeight({
    required int rowCount,
    required bool includeLeadingEmptySlot,
  }) {
    final totalRows = rowCount + (includeLeadingEmptySlot ? 1 : 0);
    if (totalRows <= 0) return 0;
    return (totalRows * _kAssetRowHeight) +
        ((totalRows - 1) * _kAssetDividerHeight);
  }

  Widget _buildFirstBuyGuide(
    AssetItem asset,
    Iterable<HoldingItem> accounts, {
    required bool hasFunding,
  }) {
    final title = hasFunding ? '첫 매수 기록하기' : '매수할 돈 준비하기';
    final description = hasFunding
        ? '종목을 검색한 뒤 실제 매수 단가와 수량을 입력하세요. 매수 대금은 같은 통화의 현금 계좌에서 차감돼요.'
        : '매수할 종목과 같은 통화의 현금 계좌에 실제로 넣어 둔 금액을 입금으로 기록하세요.';
    return _DetailSection(
      title: '첫 매수 가이드',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: context.typography.cardTitle),
          SizedBox(height: context.spacing.xs),
          Text(description, style: context.typography.meta),
          SizedBox(height: context.spacing.md),
          if (hasFunding)
            AppPrimaryButton(
              label: '매수 종목 선택',
              onPressed: () => _openHoldingForm(assetId: asset.id),
            )
          else
            Wrap(
              spacing: context.spacing.sm,
              runSpacing: context.spacing.xs,
              children: [
                for (final account in accounts)
                  AppPrimaryButton(
                    label: switch (account.currencyCode) {
                      'KRW' => '원화 입금 기록하기',
                      'USD' => '달러 입금 기록하기',
                      final currency => '$currency 입금 기록하기',
                    },
                    expand: false,
                    onPressed: () => _openFirstDeposit(account),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyDetailCard(
    BuildContext context, {
    required String title,
    required String description,
  }) {
    return AppInnerPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: context.typography.cardTitle.copyWith(
              fontWeight: AppFontWeights.semibold,
            ),
          ),
          SizedBox(height: context.spacing.xs),
          Text(description, style: context.typography.meta),
        ],
      ),
    );
  }
}

class _HiddenLeadingSlot extends StatelessWidget {
  const _HiddenLeadingSlot();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(height: _AssetDetailPageState._kHiddenLeadingSlot);
  }
}

bool _isCashLikeHolding(HoldingItem holding) {
  return holding.isCashLike;
}

String _formatSignedCurrency(double amount) {
  return MoneyfyDisplayCurrencySettings.formatSignedAmountFromKrw(amount);
}

bool _isUsableComparisonValue(double? value) {
  return value != null &&
      value.isFinite &&
      value.abs() >= _kComparisonValueEpsilon;
}

String _previousMonthComparisonDate(DateTime date) {
  final comparisonDate = MonthlyPivot.current.periodStart(
    date,
    includeToday: false,
  );
  final month = comparisonDate.month.toString().padLeft(2, '0');
  final day = comparisonDate.day.toString().padLeft(2, '0');
  return '${comparisonDate.year}-$month-$day';
}

String _snapshotDate(DateTime date) {
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year}-$month-$day';
}

class _AssetDetailData {
  const _AssetDetailData({
    required this.item,
    required this.canDelete,
    this.history = const [],
    required this.monthlyProfit,
    required this.monthlyProfitRate,
    required this.hasMonthlyComparison,
    required this.dailyProfit,
    required this.dailyProfitRate,
    required this.hasDailyComparison,
  });

  final AssetItem item;
  final bool canDelete;
  final List<TransactionItem> history;
  final double monthlyProfit;
  final double monthlyProfitRate;
  final bool hasMonthlyComparison;
  final double dailyProfit;
  final double dailyProfitRate;
  final bool hasDailyComparison;
}

class _AssetDailyComparison {
  const _AssetDailyComparison({required this.previousValue});

  final double? previousValue;
}

class _HeroMetricRow extends StatelessWidget {
  const _HeroMetricRow({
    required this.label,
    required this.value,
    required this.rawValue,
    required this.percentValue,
    this.showDeltaChip = true,
  });

  final String label;
  final String value;
  final double rawValue;
  final double percentValue;
  final bool showDeltaChip;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: context.spacing.xs / 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: context.typography.caption.copyWith(
                fontSize: context.fontSizes.s16,
                fontWeight: AppFontWeights.semibold,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Text(
            value,
            style: context.typography.caption.copyWith(
              fontSize: context.fontSizes.s16,
              color: _valueStringColor(context, value),
              fontWeight: AppFontWeights.semibold,
            ),
          ),
          SizedBox(width: context.spacing.xs),
          if (showDeltaChip)
            DeltaChip(
              value: rawValue,
              percent: percentValue,
              mode: DeltaChipMode.percent,
              vivid: true,
            )
          else
            const _HeroDashChip(),
        ],
      ),
    );
  }
}

class _HeroDashChip extends StatelessWidget {
  const _HeroDashChip();

  @override
  Widget build(BuildContext context) {
    return MoneyfyBadge(
      label: '-',
      size: MoneyfyPillSize.sm,
      variant: MoneyfyPillVariant.outline,
      backgroundColor: context.colors.neutralSurfaceBase,
      textColor: context.colors.neutralText,
    );
  }
}

class _DetailSection extends StatelessWidget {
  const _DetailSection({
    required this.title,
    required this.child,
    this.trailing,
    this.wrapBodyWithInnerCard = true,
    this.showHeaderTrailingDivider = true,
  });

  final String title;
  final Widget child;
  final Widget? trailing;
  final bool wrapBodyWithInnerCard;
  final bool showHeaderTrailingDivider;

  @override
  Widget build(BuildContext context) {
    return AppDetailSection(
      title: title,
      trailing: trailing,
      wrapBodyWithInnerPanel: wrapBodyWithInnerCard,
      showHeaderTrailingDivider: showHeaderTrailingDivider,
      child: child,
    );
  }
}

class _HoldingSortMenuCard extends StatelessWidget {
  const _HoldingSortMenuCard({required this.selected});

  final _HoldingSortOption selected;

  @override
  Widget build(BuildContext context) {
    return AppFloatingMenuSurface(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (
            var index = 0;
            index < _HoldingSortOption.values.length;
            index++
          ) ...[
            _HoldingSortMenuRow(
              option: _HoldingSortOption.values[index],
              selected: selected,
            ),
            if (index != _HoldingSortOption.values.length - 1)
              const AppDivider(inset: 0),
          ],
        ],
      ),
    );
  }
}

class _HoldingSortMenuRow extends StatelessWidget {
  const _HoldingSortMenuRow({required this.option, required this.selected});

  final _HoldingSortOption option;
  final _HoldingSortOption selected;

  @override
  Widget build(BuildContext context) {
    final isSelected = option == selected;
    return InkWell(
      onTap: () => Navigator.of(context).pop<_HoldingSortOption>(option),
      borderRadius: BorderRadius.circular(context.radius.rMd),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: context.spacing.sm,
          vertical: context.spacing.sm - 2,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 24,
              child: Center(
                child: Icon(
                  isSelected ? Icons.check_rounded : Icons.circle_outlined,
                  size: isSelected ? 18 : 14,
                  color: isSelected
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            SizedBox(width: context.spacing.xs + 2),
            Expanded(
              child: Text(
                option.label,
                style: context.typography.body.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontWeight: AppFontWeights.semibold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HoldingDisplayModeToggle extends StatelessWidget {
  const _HoldingDisplayModeToggle({
    required this.showMarketQuote,
    required this.onChanged,
  });

  final bool showMarketQuote;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 32,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: context.surfaces.surfaceRaised,
        borderRadius: BorderRadius.circular(context.radius.rMd),
        border: Border.all(
          color: Theme.of(
            context,
          ).colorScheme.outlineVariant.withValues(alpha: 0.7),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _HoldingDisplayModeSegment(
            label: '수익',
            selected: !showMarketQuote,
            onTap: () => onChanged(false),
          ),
          _HoldingDisplayModeSegment(
            label: '시세',
            selected: showMarketQuote,
            onTap: () => onChanged(true),
          ),
        ],
      ),
    );
  }
}

class _HoldingDisplayModeSegment extends StatelessWidget {
  const _HoldingDisplayModeSegment({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: selected ? null : onTap,
      borderRadius: BorderRadius.circular(context.radius.rSm),
      child: AnimatedContainer(
        duration: context.motion.fast,
        curve: Curves.easeOut,
        width: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? context.surfaces.surfaceBase
              : VisualSpec.surface.transparent,
          borderRadius: BorderRadius.circular(context.radius.rSm),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: context.typography.meta.copyWith(
            color: selected
                ? colorScheme.onSurface
                : colorScheme.onSurfaceVariant,
            fontWeight: selected
                ? AppFontWeights.semibold
                : AppFontWeights.regular,
          ),
        ),
      ),
    );
  }
}

class _HoldingRow extends StatelessWidget {
  const _HoldingRow({
    required this.holding,
    required this.showMarketQuote,
    this.marketQuotes,
    required this.onChanged,
    required this.onToggleHidden,
  });

  static const double _kHoldingQuantitySlotWidth = 112;

  final HoldingItem holding;
  final ValueNotifier<bool> showMarketQuote;
  final _HoldingRowQuotes? marketQuotes;
  final VoidCallback onChanged;
  final VoidCallback onToggleHidden;

  @override
  Widget build(BuildContext context) {
    final subtitle = holding.quantityText.trim();
    final colorScheme = Theme.of(context).colorScheme;
    Widget row(bool show, HoldingMarketSnapshot? quote) {
      return _HoldingRowContent(
        holding: holding,
        subtitle: subtitle,
        amountText: show
            ? quote?.currentPrice ?? holding.primaryMetricValue
            : holding.hasCurrentPrice
            ? holding.value
            : '-',
        metricLine: show
            ? _HoldingMarketQuoteLine(
                dayChange: quote?.dayChange ?? '-',
                dayChangeRate: quote?.dayChangeRate ?? '-',
              )
            : holding.hasCurrentPrice
            ? _HoldingProfitLine(
                profitAmount: holding.profitAmount,
                profitRate: holding.profitRate,
              )
            : const SizedBox.shrink(),
      );
    }

    Widget content([HoldingMarketSnapshot? quote]) =>
        ValueListenableBuilder<bool>(
          valueListenable: showMarketQuote,
          builder: (_, show, _) => row(show, quote),
        );

    final reads = marketQuotes;
    final displayContent = reads == null
        ? content()
        : FutureBuilder<HoldingMarketSnapshot>(
            key: ObjectKey(reads.latest),
            future: reads.latest,
            builder: (context, snapshot) {
              final latest = snapshot.data;
              if (latest?.isFallback == false) {
                return content(latest);
              }
              return FutureBuilder<HoldingMarketSnapshot>(
                future: reads.stored,
                builder: (context, cached) => content(
                  cached.data?.isFallback == false ? cached.data : latest,
                ),
              );
            },
          );

    final rowChild = Material(
      color: VisualSpec.surface.transparent,
      child: InkWell(
        onTap: () async {
          if (holding.id == null) return;
          await context.openHoldingDetail(
            HoldingDetailRouteArgs(
              initialHolding: holding,
              holdingId: holding.id!,
              holdingClientId: holding.clientId,
            ),
          );
          onChanged();
        },
        borderRadius: BorderRadius.circular(context.radius.rMd),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return colorScheme.onSurface.withValues(alpha: 0.08);
          }
          if (states.contains(WidgetState.hovered)) {
            return colorScheme.onSurface.withValues(alpha: 0.05);
          }
          return null;
        }),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 80),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: context.spacing.md,
              vertical: context.spacing.sm,
            ),
            child: displayContent,
          ),
        ),
      ),
    );

    return Slidable(
      key: ValueKey('holding-slide-${holding.id ?? holding.name}'),
      groupTag: _AssetDetailPageState._kSlidableGroupTag,
      endActionPane: moneyfySingleSlideActionPane(
        onPressed: onToggleHidden,
        icon: holding.isHidden
            ? Icons.visibility_rounded
            : Icons.visibility_off_rounded,
        iconColor: _iconTone(context),
      ),
      child: Opacity(
        opacity: holding.isHidden ? 0.6 : 1,
        child: holding.isHidden
            ? ClipRRect(
                borderRadius: BorderRadius.circular(context.radius.rMd),
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 3.6, sigmaY: 3.6),
                  child: rowChild,
                ),
              )
            : rowChild,
      ),
    );
  }
}

class _HoldingRowContent extends StatelessWidget {
  const _HoldingRowContent({
    required this.holding,
    required this.subtitle,
    required this.amountText,
    required this.metricLine,
  });

  final HoldingItem holding;
  final String subtitle;
  final String amountText;
  final Widget metricLine;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                holding.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.typography.cardTitle,
              ),
            ),
            SizedBox(width: context.spacing.sm),
            Flexible(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    amountText,
                    maxLines: 1,
                    textAlign: TextAlign.right,
                    style: context.typography.cardTitle.copyWith(
                      fontWeight: AppFontWeights.semibold,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: context.spacing.xs / 2),
        Row(
          children: [
            SizedBox(
              width: _HoldingRow._kHoldingQuantitySlotWidth,
              child: Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.typography.meta,
              ),
            ),
            SizedBox(width: context.spacing.xs),
            Expanded(child: metricLine),
          ],
        ),
      ],
    );
  }
}

class _HoldingProfitLine extends StatelessWidget {
  const _HoldingProfitLine({
    required this.profitAmount,
    required this.profitRate,
  });

  final double profitAmount;
  final double profitRate;

  @override
  Widget build(BuildContext context) {
    final profitText = MoneyfyDisplayCurrencySettings.formatSignedAmountFromKrw(
      profitAmount,
    );
    final amountColor = _valueStringColor(context, profitText);
    return Row(
      mainAxisSize: MainAxisSize.max,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                profitText,
                maxLines: 1,
                textAlign: TextAlign.right,
                style: context.typography.body.copyWith(
                  color: amountColor,
                  fontWeight: AppFontWeights.semibold,
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: context.spacing.xs),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Text(
            app_number.formatSignedPercent(profitRate),
            maxLines: 1,
            textAlign: TextAlign.right,
            style: context.typography.body.copyWith(
              color: amountColor,
              fontWeight: AppFontWeights.semibold,
            ),
          ),
        ),
      ],
    );
  }
}

class _HoldingMarketQuoteLine extends StatelessWidget {
  const _HoldingMarketQuoteLine({
    required this.dayChange,
    required this.dayChangeRate,
  });

  final String dayChange;
  final String dayChangeRate;

  @override
  Widget build(BuildContext context) {
    final amountColor = _valueStringColor(context, dayChange);
    return Row(
      mainAxisSize: MainAxisSize.max,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                dayChange,
                maxLines: 1,
                textAlign: TextAlign.right,
                style: context.typography.body.copyWith(
                  color: amountColor,
                  fontWeight: AppFontWeights.semibold,
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: context.spacing.xs),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Text(
            dayChangeRate,
            maxLines: 1,
            textAlign: TextAlign.right,
            style: context.typography.body.copyWith(
              color: amountColor,
              fontWeight: AppFontWeights.semibold,
            ),
          ),
        ),
      ],
    );
  }
}

Color _valueStringColor(BuildContext context, String value) {
  final normalized = value.trim();
  if (normalized.isEmpty || normalized == '-') {
    return context.colors.neutralText;
  }
  if (normalized.startsWith('-') || normalized.startsWith('−')) {
    return context.colors.lossOn;
  }
  if (normalized.startsWith('+')) return context.colors.gainOn;
  if (normalized.startsWith('(') && normalized.endsWith(')')) {
    return context.colors.lossOn;
  }
  if (normalized.contains('-') || normalized.contains('−')) {
    return context.colors.lossOn;
  }
  if (normalized.contains('+')) return context.colors.gainOn;
  return context.colors.neutralText;
}

class _CashAccountCard extends StatelessWidget {
  const _CashAccountCard({
    required this.holding,
    required this.onChanged,
    required this.onToggleHidden,
  });

  final HoldingItem holding;
  final VoidCallback onChanged;
  final VoidCallback onToggleHidden;

  @override
  Widget build(BuildContext context) {
    final sourceAmount = MoneyfyDisplayCurrencySettings.formatAmountFromSource(
      holding.quantity,
      sourceCurrency: holding.currencyCode,
      exchangeRate: holding.exchangeRate,
    );

    final rowChild = AssetRow(
      minHeight: 80,
      leading: const SizedBox.shrink(),
      showLeading: false,
      title: holding.name,
      subtitle: holding.currencyCode,
      amountText: sourceAmount,
      deltaChip: null,
      isHidden: holding.isHidden,
      showChevron: false,
      onTap: () async {
        if (holding.id == null) return;
        await context.openCashAccountDetail(
          CashAccountDetailRouteArgs(
            holdingId: holding.id!,
            holdingClientId: holding.clientId,
          ),
        );
        onChanged();
      },
    );

    return Slidable(
      key: ValueKey('cash-account-${holding.id ?? holding.name}'),
      groupTag: _AssetDetailPageState._kSlidableGroupTag,
      endActionPane: moneyfySingleSlideActionPane(
        onPressed: onToggleHidden,
        icon: holding.isHidden
            ? VisualSpec.icon.visibilityOn
            : VisualSpec.icon.visibilityOff,
        iconColor: _iconTone(context),
      ),
      child: Opacity(
        opacity: holding.isHidden ? 0.6 : 1,
        child: holding.isHidden
            ? ClipRRect(
                borderRadius: BorderRadius.circular(context.radius.rMd),
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 3.6, sigmaY: 3.6),
                  child: rowChild,
                ),
              )
            : rowChild,
      ),
    );
  }
}

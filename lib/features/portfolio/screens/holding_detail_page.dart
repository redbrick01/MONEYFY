import 'package:moneyfy/widgets/app_refresh_indicator.dart';
import 'package:moneyfy/utils/monthly_pivot.dart';
import 'package:moneyfy/features/portfolio/services/market_instrument_search.dart'
    show MarketSearchResult;
import 'package:flutter/material.dart';

import 'package:moneyfy/components/buttons/app_buttons.dart';
import 'package:moneyfy/components/chips/delta_chip.dart';
import 'package:moneyfy/components/chips/moneyfy_pill.dart';
import 'package:moneyfy/components/icons/app_icon.dart';
import 'package:moneyfy/components/icons/app_icon_button.dart';
import 'package:moneyfy/components/panels/app_detail_section.dart';
import 'package:moneyfy/components/panels/app_inner_panel.dart';
import 'package:moneyfy/components/rows/transaction_history_row.dart';
import 'package:moneyfy/features/portfolio/widgets/holding_move_return_dialog.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/portfolio/models/market_snapshot.dart';
import 'package:moneyfy/navigation/moneyfy_navigation.dart';
import 'package:moneyfy/navigation/moneyfy_routes.dart';
import 'package:moneyfy/features/analysis/services/company_news_summary_service.dart';
import 'package:moneyfy/features/analysis/services/equity_research_service.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';
import 'package:moneyfy/features/portfolio/widgets/holding_price_history_card.dart';
import 'package:moneyfy/features/portfolio/widgets/portfolio_instrument_search.dart';
import 'package:moneyfy/features/portfolio/widgets/portfolio_transaction_history_card.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/widgets/company_news_summary_card.dart';
import 'package:moneyfy/widgets/equity_research_report_card.dart';
import 'package:moneyfy/widgets/moneyfy_ui.dart';
import 'forms/cash_account_form_page.dart';
import 'forms/holding_form_page.dart';
import 'forms/holding_move_form_page.dart';
import 'package:moneyfy/features/transactions/screens/forms/transaction_form_page.dart';

const double _kComparisonValueEpsilon = 1.0;

class HoldingDetailPage extends StatefulWidget {
  const HoldingDetailPage({
    super.key,
    required int this.holdingId,
    this.holdingClientId,
    this.initialHolding,
    this.initialReads,
    this.focusHistory = false,
  }) : instrument = null,
       preferredAssetId = null;

  const HoldingDetailPage.market({
    super.key,
    required MarketSearchResult result,
    this.initialReads,
    this.preferredAssetId,
  }) : initialHolding = null,
       instrument = result,
       holdingId = null,
       holdingClientId = null,
       focusHistory = false;

  final int? preferredAssetId;
  final MarketSearchResult? instrument;
  final HoldingItem? initialHolding;
  final HoldingQuoteReads? initialReads;
  final int? holdingId;
  final String? holdingClientId;
  final bool focusHistory;

  @override
  State<HoldingDetailPage> createState() => _HoldingDetailPageState();
}

class _HoldingDetailPageState extends State<HoldingDetailPage> {
  static const String _kSlidableGroupTag = 'holding_detail_slidable_group';
  Future<CompanyNewsSummaryItem?>? _companyNewsFuture;
  String? _companyNewsSymbol;
  Future<EquityResearchReportSummary?>? _equityResearchFuture;
  String? _equityResearchSymbol;
  bool _isHeroDetailExpanded = false;
  HoldingItem? _purchasedHolding;
  late Future<HoldingItem?> _holdingFuture;
  Future<HoldingMarketSnapshot>? _marketSnapshotFuture;
  Future<FundMarketDetails?>? _fundDetailsFuture;
  String? _marketSnapshotCacheKey;
  bool _marketSnapshotPending = false;
  bool _fundDetailsPending = false;
  int _priceHistoryRefreshVersion = 0;
  Future<_HoldingComparisonMetrics>? _comparisonMetricsFuture;
  String? _comparisonMetricsCacheKey;
  int? _coinSearchAssetId;
  Future<AssetItem?>? _coinSearchAsset;
  int _missingHoldingRetryCount = 0;
  static const int _kMaxMissingHoldingRetries = 3;

  @override
  void initState() {
    super.initState();
    final seed = widget.initialHolding;
    if (!widget.focusHistory && seed != null && seed.id == widget.holdingId &&
        (widget.holdingClientId == null || widget.holdingClientId == seed.clientId)) {
      _ensureMarketRequests(seed, initial: widget.initialReads);
    } else if (widget.initialReads != null && widget.instrument != null) {
      _ensureMarketRequests(widget.instrument!.asMarketQuote(), initial: widget.initialReads);
    }
    _holdingFuture = _loadHoldingWithRetry();
  }

  @override
  void didUpdateWidget(covariant HoldingDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.instrument != widget.instrument ||
        oldWidget.holdingId != widget.holdingId ||
        oldWidget.holdingClientId != widget.holdingClientId) {
      _purchasedHolding = null;
      _missingHoldingRetryCount = 0;
      _resetMarketRequests();
      _holdingFuture = _loadHoldingWithRetry();
    }
  }

  Future<HoldingItem?> _loadHoldingWithRetry() async {
    final instrument = widget.instrument;
    if (instrument != null && _purchasedHolding == null) {
      return instrument.asMarketQuote();
    }
    final normalizedClientId =
        (_purchasedHolding?.clientId ?? widget.holdingClientId)?.trim() ?? '';
    for (var attempt = 0; attempt < 8; attempt++) {
      try {
        final holding = await AppDatabase.instance.fetchHoldingById(
          _purchasedHolding?.id ?? widget.holdingId!,
        );
        if (holding != null &&
            (normalizedClientId.isEmpty ||
                holding.clientId == normalizedClientId)) {
          return await _loadStoredHoldingPrice(holding);
        }
        if (normalizedClientId.isNotEmpty) {
          final byClientId = await AppDatabase.instance.fetchHoldingByClientId(
            normalizedClientId,
          );
          if (byClientId != null) return await _loadStoredHoldingPrice(byClientId);
        }
      } catch (_) {
        // Transient DB/read contention can happen around app startup/sync.
      }
      if (attempt < 7) {
        await Future<void>.delayed(const Duration(milliseconds: 180));
      }
    }
    return null;
  }

  Future<HoldingItem> _loadStoredHoldingPrice(HoldingItem holding) async {
    final clientId = holding.clientId;
    if (holding.hasCurrentPrice ||
        widget.focusHistory ||
        holding.isCashLike ||
        clientId == null) {
      return holding;
    }
    if ((holding.assetType ?? holding.assetTitle) == '주식') {
      _recoverStockPrice(holding, _holdingFuture);
      return holding;
    }
    await MarketDataService.instance.recoverMissingHoldingPrices([holding]);
    return await AppDatabase.instance.fetchHoldingByClientId(clientId) ?? holding;
  }

  Future<void> _recoverStockPrice(
    HoldingItem holding,
    Future<HoldingItem?> loading,
  ) async {
    try {
      final count = await MarketDataService.instance.recoverMissingHoldingPrices([holding]);
      if (count > 0 && mounted && identical(loading, _holdingFuture)) {
        _reloadHolding();
      }
    } catch (error) {
      debugPrint('Missing stock price recovery failed: ${error.runtimeType}');
    }
  }

  void _reloadHolding({bool resetMissingRetry = true}) {
    if (!mounted) return;
    setState(() {
      if (resetMissingRetry) {
        _missingHoldingRetryCount = 0;
      }
      _holdingFuture = _loadHoldingWithRetry();
      _resetMarketRequests();
      _comparisonMetricsFuture = null;
      _comparisonMetricsCacheKey = null;
      _coinSearchAssetId = null;
      _coinSearchAsset = null;
    });
  }

  void _scheduleMissingHoldingRetry() {
    if (!mounted) return;
    _missingHoldingRetryCount += 1;
    final delayMs = 180 * _missingHoldingRetryCount;
    Future<void>.delayed(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      _reloadHolding(resetMissingRetry: false);
    });
  }

  Future<CompanyNewsSummaryItem?> _companyNewsForSymbol(String symbol) {
    final normalized = symbol.trim().toUpperCase();
    if (_companyNewsFuture == null || _companyNewsSymbol != normalized) {
      _companyNewsSymbol = normalized;
      _companyNewsFuture = CompanyNewsSummaryService.instance
          .fetchSummaryForSymbol(normalized);
    }
    return _companyNewsFuture!;
  }

  Future<EquityResearchReportSummary?> _equityResearchForSymbol(String symbol) {
    final normalized = symbol.trim().toUpperCase();
    if (_equityResearchFuture == null || _equityResearchSymbol != normalized) {
      _equityResearchSymbol = normalized;
      _equityResearchFuture = EquityResearchService.instance
          .fetchLatestReportForTicker(normalized);
    }
    return _equityResearchFuture!;
  }

  HoldingMarketSnapshot? _cachedQuote;
  bool _showSupplemental = false;


  void _resetMarketRequests() {
    _showSupplemental = false;
    _cachedQuote = null;
    _marketSnapshotCacheKey = null;
    _marketSnapshotFuture = null;
    _fundDetailsFuture = null;
    _marketSnapshotPending = false;
    _fundDetailsPending = false;
  }

  void _ensureMarketRequests(HoldingItem holding, {HoldingQuoteReads? initial}) {
    final assetType = holding.assetType ?? holding.assetTitle;
    final cacheKey =
        '${holding.id}|${holding.clientId}|${holding.symbol}|'
        '${holding.exchangeCode}|${holding.currencyCode}|$assetType|${holding.currentPrice}';
    if (_marketSnapshotCacheKey == cacheKey) return;

    _resetMarketRequests();
    _marketSnapshotCacheKey = cacheKey;
    _requestMarketSnapshot(holding, initial: initial);
  }

  void _requestMarketSnapshot(HoldingItem holding, {bool force = false, HoldingQuoteReads? initial}) {
    if (_marketSnapshotPending) return;
    _marketSnapshotPending = true;
    final reads = initial ?? MarketDataService.instance.startDetailReads(holding, force: force);
    final (watch: watch, stored: stored, latest: request) = reads;
    stored.then((cached) {
      if (mounted &&
          identical(_marketSnapshotFuture, request) &&
          !cached.isFallback &&
          (_marketSnapshotPending || _cachedQuote == null)) {
        setState(() => _cachedQuote = cached);
        _logQuoteFrame(watch, 'cached', request);
      }
    });
    _marketSnapshotFuture = request;
    request.then((quote) {
      if (!mounted || !identical(_marketSnapshotFuture, request)) return;
      setState(() {
        _marketSnapshotPending = false;
        if (quote.isFallback) _showSupplemental = true;
        if (!quote.isFallback) {
          _cachedQuote = quote;
          _logQuoteFrame(watch, 'updated', request);
        }
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(_marketSnapshotFuture, request)) return;
        setState(() {
          _showSupplemental = true;
          if ((holding.assetType ?? holding.assetTitle) == '펀드') {
            _requestFundDetails(holding);
          }
        });
      });
    });
  }

  void _logQuoteFrame(Stopwatch watch, String stage, Future<HoldingMarketSnapshot> request) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_marketSnapshotFuture, request)) {
        debugPrint('[quote_frame] stage=$stage elapsed_ms=${watch.elapsedMilliseconds}');
      }
    });
  }

  void _requestFundDetails(HoldingItem holding) {
    if (_fundDetailsPending) return;
    _fundDetailsPending = true;
    final request = MarketDataService.instance.fetchFundMarketDetails(holding);
    _fundDetailsFuture = request;
    request.then((_) {
      if (identical(_fundDetailsFuture, request)) _fundDetailsPending = false;
    });
  }

  Future<void> _refreshMarket(HoldingItem holding) async {
    setState(() => _requestMarketSnapshot(holding, force: true));
    final request = _marketSnapshotFuture!;
    final stored = holding.id != null && !holding.isCashLike
        ? MarketDataService.instance.refreshHoldingPrice(holding).catchError((Object error) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('보유 종목의 평가 가격을 갱신하지 못했습니다.')),
              );
            }
          })
        : Future<void>.value();
    await Future.wait<Object?>([request, stored.then<Object?>((_) => null)]);
    if (!mounted || !identical(_marketSnapshotFuture, request)) return;
    setState(() {
      _priceHistoryRefreshVersion++;
      if (holding.id != null) _holdingFuture = _loadHoldingWithRetry();
    });
    await WidgetsBinding.instance.endOfFrame;
  }

  Future<_HoldingComparisonMetrics> _comparisonMetricsFor(HoldingItem holding) {
    final cacheKey =
        '${holding.id}|${holding.valuationAmount}|${holding.purchaseAmount}|${holding.quantity}|${holding.currentPrice}';
    if (_comparisonMetricsFuture == null ||
        _comparisonMetricsCacheKey != cacheKey) {
      _comparisonMetricsCacheKey = cacheKey;
      _comparisonMetricsFuture = _loadHoldingComparisonMetrics(holding);
    }
    return _comparisonMetricsFuture!;
  }

  Future<void> _editHolding(HoldingItem holding) async {
    final assetId = holding.assetId;
    if (assetId == null) return;

    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _isCashLikeHolding(holding)
            ? CashAccountFormPage(assetId: assetId, item: holding)
            : HoldingFormPage(assetId: assetId, item: holding),
      ),
    );

    if (changed == true && mounted) {
      _reloadHolding();
    }
  }

  Future<void> _moveHolding(HoldingItem holding) async {
    final message = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => HoldingMoveFormPage(holding: holding)),
    );
    if (!mounted) return;
    _reloadHolding();
    if (message != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _deleteHolding(HoldingItem holding) async {
    final currentHolding = await _resolveCurrentHolding(holding);
    final holdingId = currentHolding?.id;
    if (holdingId == null) return;
    final confirmed = await _confirmDelete(
      title: '보유 종목 삭제',
      message: '${holding.name} 종목을 삭제하시겠습니까?',
    );
    if (confirmed != true) return;
    await AppDatabase.instance.deleteHoldingItem(holdingId);
    if (SyncService.instance.canSync) {
      await SyncService.instance.syncNow(reason: 'delete_holding');
    }
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  Future<HoldingItem?> _resolveCurrentHolding(HoldingItem holding) async {
    final id = holding.id;
    if (id != null) {
      final byId = await AppDatabase.instance.fetchHoldingById(id);
      if (byId != null) return byId;
    }

    final clientId = holding.clientId;
    if (clientId != null && clientId.trim().isNotEmpty) {
      return AppDatabase.instance.fetchHoldingByClientId(clientId);
    }
    return null;
  }

  Future<void> _openTrade(HoldingItem holding, InstrumentTradeSide side) async {
    final result = MarketSearchResult.fromHolding(
      holding,
      holding.assetType ?? holding.assetTitle ?? '주식',
    );
    final saved = await Navigator.of(context).push<HoldingItem>(
      MaterialPageRoute(
        builder: (_) => TransactionFormPage.forInstrument(
          instrument: result,
          side: side,
          assetId: holding.assetId ?? widget.preferredAssetId,
          holdingId: holding.id,
          holdingClientId: holding.clientId,
        ),
      ),
    );
    if (!mounted || saved == null) return;
    if (widget.instrument != null) _purchasedHolding = saved;
    _reloadHolding();
  }

  Future<void> _openTransactionForm(
    HoldingItem holding, {
    TransactionItem? item,
    String? defaultType,
  }) async {
    final assetId = holding.assetId;
    final holdingId = holding.id;
    if (assetId == null || holdingId == null) return;
    if (item != null &&
        item.isLedgerBacked &&
        !item.canOpenInvestmentFormFromLedger) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('이 원장 라인은 직접 수정할 수 없습니다.')));
      return;
    }

    final bool? changed;
    if (item == null) {
      changed = await context.openTransactionCreate(
        assetId: assetId,
        holdingId: holdingId,
        holdingClientId: holding.clientId,
        defaultName: holding.name,
        defaultType: defaultType,
        lockHolding: true,
      );
    } else {
      changed = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => TransactionFormPage(
            assetId: assetId,
            holdingId: holdingId,
            holdingClientId: holding.clientId,
            item: item,
            defaultName: holding.name,
          ),
        ),
      );
    }

    if (changed == true && mounted) {
      _reloadHolding();
    }
  }

  Future<void> _deleteTransaction(TransactionItem item) async {
    if (item.id == null && item.ledgerEventId == null) return;
    final confirmed = await _confirmDelete(
      title: '거래 내역 삭제',
      message: '${item.date} ${item.type} 내역을 삭제하시겠습니까?',
    );
    if (confirmed != true) return;
    try {
      await AppDatabase.instance.deleteLedgerTransactionItem(item);
    } on StateError catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
      return;
    }
    if (SyncService.instance.canSync) {
      await SyncService.instance.syncNow(reason: 'delete_transaction');
    }
    if (!mounted) return;
    _reloadHolding();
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

  Widget _holdingHistory(HoldingItem holding) {
    return PortfolioTransactionHistoryCard(
      transactions: holding.transactions,
      onAdd: () => _openTransactionForm(holding),
      rowBuilder: (context, transaction, showColumns) => _TransactionRow(
        key: ValueKey(
          transaction.ledgerLineId != null
              ? 'holding-line-${transaction.ledgerLineId}'
              : 'holding-tx-${transaction.id ?? transaction.hashCode}',
        ),
        holding: holding,
        transaction: transaction,
        showColumns: showColumns,
        onEdit: () => _openTransactionForm(holding, item: transaction),
        onDelete: () => _deleteTransaction(transaction),
        onReverse: transaction.canReverseMove ? () async {
          if (await showHoldingMoveReturn(context, transaction)) _reloadHolding();
        } : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final marketOnly = widget.instrument != null && _purchasedHolding == null;
    final seed = widget.initialHolding;
    final matchingSeed = seed != null && seed.id == widget.holdingId &&
        (widget.holdingClientId == null || seed.clientId == widget.holdingClientId);

    return Scaffold(
      backgroundColor: context.colors.neutralBackground,
      body: FutureBuilder<HoldingItem?>(
        key: ValueKey((widget.holdingId, widget.holdingClientId, widget.instrument)),
        initialData: matchingSeed ? seed : null,
        future: _holdingFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting && snapshot.data == null) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            if (_missingHoldingRetryCount < _kMaxMissingHoldingRetries) {
              _scheduleMissingHoldingRetry();
              return const Center(child: CircularProgressIndicator());
            }
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('보유 정보를 불러오지 못했습니다.'),
                  SizedBox(height: context.spacing.xs + context.spacing.xs / 4),
                  TextButton(
                    onPressed: () => _reloadHolding(resetMissingRetry: true),
                    child: const Text('다시 시도'),
                  ),
                ],
              ),
            );
          }

          final holding = snapshot.data;
          if (holding == null) {
            if (_missingHoldingRetryCount < _kMaxMissingHoldingRetries) {
              _scheduleMissingHoldingRetry();
              return const Center(child: CircularProgressIndicator());
            }
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('보유 정보를 찾을 수 없습니다.'),
                  SizedBox(height: context.spacing.xs + context.spacing.xs / 4),
                  TextButton(
                    onPressed: () => _reloadHolding(resetMissingRetry: true),
                    child: const Text('다시 시도'),
                  ),
                ],
              ),
            );
          }

          if (widget.focusHistory) {
            return SafeArea(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(context.contentHorizontalPadding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppIconButton(
                      tooltip: '뒤로',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: AppIconName.back,
                    ),
                    SizedBox(height: context.spacing.md),
                    Text(holding.name, style: context.typography.sectionTitle),
                    if (holding.assetTitle case final title?) Text(title),
                    SizedBox(height: context.spacing.md),
                    _holdingHistory(holding),
                  ],
                ),
              ),
            );
          }

          _ensureMarketRequests(holding);
          return FutureBuilder<HoldingMarketSnapshot>(
            key: ValueKey(_marketSnapshotCacheKey),
            future: _marketSnapshotFuture,
            initialData: HoldingMarketSnapshot.fallback(holding),
            builder: (context, marketSnapshot) {
              final result = marketSnapshot.data;
              final market = result != null && !result.isFallback
                  ? result
                  : _cachedQuote ??
                        result ??
                        HoldingMarketSnapshot.fallback(holding);
              final displayHolding = marketOnly
                  ? holding.withCurrentPrice(market.currentPriceValue)
                  : holding;
              final canMoveHolding = !marketOnly &&
                  !displayHolding.isCashLike &&
                  displayHolding.id != null &&
                  displayHolding.assetId != null &&
                  displayHolding.quantity > 0;
              final assetType =
                  displayHolding.assetType ?? displayHolding.assetTitle;
              final coinSearchAssetId = assetType == '코인'
                  ? displayHolding.assetId ?? widget.preferredAssetId
                  : null;
              if (coinSearchAssetId != _coinSearchAssetId) {
                _coinSearchAssetId = coinSearchAssetId;
                _coinSearchAsset = coinSearchAssetId == null
                    ? null
                    : AppDatabase.instance.fetchAssetById(coinSearchAssetId);
              }
              final marketLoading =
                  marketSnapshot.connectionState == ConnectionState.waiting;

              final loadSupplemental = _showSupplemental;
              return SafeArea(
                child: AppRefreshIndicator(
                  onRefresh: () => _refreshMarket(holding),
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
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            AppIconButton(
                              tooltip: '뒤로',
                              onPressed: () => Navigator.of(context).maybePop(),
                              icon: AppIconName.back,
                            ),
                            if (canMoveHolding) ...[
                              const Spacer(),
                              PopupMenuButton<String>(
                                tooltip: '종목 메뉴',
                                icon: Icon(
                                  VisualSpec.icon.more,
                                  size: VisualSpec.icon.sizeSmall,
                                ),
                                onSelected: (_) => _moveHolding(displayHolding),
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                    value: 'move',
                                    child: Text('자산군 이동'),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                        SizedBox(
                          height: context.spacing.xs + context.spacing.xs / 4,
                        ),
                        if (marketOnly)
                          _MarketQuoteHero(
                            instrument: widget.instrument!,
                            market: market,
                            loading: marketLoading,
                          )
                        else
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
                                        color:
                                            context.colors.neutralSurfaceRaised,
                                        borderRadius: BorderRadius.circular(
                                          VisualSpec.surface.radiusCard,
                                        ),
                                      ),
                                      child: Icon(
                                        _holdingIconForType(
                                          displayHolding.assetType,
                                        ),
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onSurfaceVariant,
                                        size: VisualSpec.icon.sizeSmall,
                                      ),
                                    ),
                                    SizedBox(width: context.spacing.sm),
                                    Expanded(
                                      child: Text(
                                        displayHolding.name,
                                        style: context.typography.cardTitle
                                            .copyWith(
                                              fontWeight:
                                                  AppFontWeights.semibold,
                                            ),
                                      ),
                                    ),
                                    AppIconButton(
                                      tooltip: '보유 종목 수정',
                                      onPressed: () =>
                                          _editHolding(displayHolding),
                                      icon: AppIconName.edit,
                                      size: VisualSpec.icon.sizeSmall,
                                    ),
                                    SizedBox(
                                      width:
                                          context.spacing.xs +
                                          context.spacing.xs / 4,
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
                                          context.spacing.xs +
                                          context.spacing.xs / 4,
                                    ),
                                    AppIconButton(
                                      tooltip: '보유 종목 삭제',
                                      onPressed: () =>
                                          _deleteHolding(displayHolding),
                                      icon: AppIconName.delete,
                                      size: VisualSpec.icon.sizeSmall,
                                    ),
                                  ],
                                ),
                                SizedBox(height: context.spacing.lg),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: Text(
                                    displayHolding.value,
                                    style: context.typography.heroNumber
                                        .copyWith(
                                          fontWeight: AppFontWeights.semibold,
                                          height: 1,
                                        ),
                                    textAlign: TextAlign.right,
                                  ),
                                ),
                                SizedBox(height: context.spacing.md),
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onVerticalDragEnd: (details) {
                                    final velocity =
                                        details.primaryVelocity ?? 0;
                                    if (velocity > 120 &&
                                        !_isHeroDetailExpanded) {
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
                                  child: FutureBuilder<_HoldingComparisonMetrics>(
                                    future: _comparisonMetricsFor(
                                      displayHolding,
                                    ),
                                    initialData:
                                        _HoldingComparisonMetrics.fromHolding(
                                          displayHolding,
                                        ),
                                    builder: (context, comparisonSnapshot) {
                                      final metrics =
                                          comparisonSnapshot.data ??
                                          _HoldingComparisonMetrics.fromHolding(
                                            displayHolding,
                                          );
                                      return AnimatedSize(
                                        duration: context.motion.fast,
                                        curve: Curves.easeOutCubic,
                                        alignment: Alignment.topCenter,
                                        child: AppInnerPanel(
                                          padding: EdgeInsets.all(
                                            context.cardPadding(),
                                          ),
                                          child: Column(
                                            children: [
                                              _HoldingHeroDeltaMetricRow(
                                                label: '평가 손익',
                                                value: _formatSignedCurrency(
                                                  metrics.valuationProfit,
                                                ),
                                                rawValue:
                                                    metrics.valuationProfit,
                                                percentValue:
                                                    metrics.valuationProfitRate,
                                                showDeltaChip: true,
                                              ),
                                              AnimatedSwitcher(
                                                duration: context.motion.fast,
                                                switchInCurve:
                                                    Curves.easeOutCubic,
                                                switchOutCurve:
                                                    Curves.easeInCubic,
                                                transitionBuilder:
                                                    (child, animation) {
                                                      return FadeTransition(
                                                        opacity: animation,
                                                        child: SizeTransition(
                                                          sizeFactor: animation,
                                                          alignment:
                                                              AlignmentDirectional
                                                                  .topStart,
                                                          child: child,
                                                        ),
                                                      );
                                                    },
                                                child: _isHeroDetailExpanded
                                                    ? Column(
                                                        key: const ValueKey(
                                                          'holding-hero-expanded',
                                                        ),
                                                        children: [
                                                          SizedBox(
                                                            height: context
                                                                .spacing
                                                                .md,
                                                          ),
                                                          _HoldingHeroDeltaMetricRow(
                                                            label: '전월 대비 수익',
                                                            value:
                                                                metrics
                                                                    .hasMonthlyComparison
                                                                ? _formatSignedCurrency(
                                                                    metrics
                                                                        .monthlyProfit,
                                                                  )
                                                                : '-',
                                                            rawValue: metrics
                                                                .monthlyProfit,
                                                            percentValue: metrics
                                                                .monthlyProfitRate,
                                                            showDeltaChip: metrics
                                                                .hasMonthlyComparison,
                                                          ),
                                                          SizedBox(
                                                            height: context
                                                                .spacing
                                                                .md,
                                                          ),
                                                          _HoldingHeroDeltaMetricRow(
                                                            label: '전일 대비 수익',
                                                            value:
                                                                metrics
                                                                    .hasDailyComparison
                                                                ? _formatSignedCurrency(
                                                                    metrics
                                                                        .dailyProfit,
                                                                  )
                                                                : '-',
                                                            rawValue: metrics
                                                                .dailyProfit,
                                                            percentValue: metrics
                                                                .dailyProfitRate,
                                                            showDeltaChip: metrics
                                                                .hasDailyComparison,
                                                          ),
                                                        ],
                                                      )
                                                    : const SizedBox(
                                                        key: ValueKey(
                                                          'holding-hero-collapsed',
                                                        ),
                                                      ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (assetType == '코인') ...[
                          SizedBox(height: context.spacing.md),
                          FutureBuilder<AssetItem?>(
                            future: _coinSearchAsset,
                            builder: (context, assetSnapshot) =>
                                PortfolioInstrumentSearch(
                                  assetType: '코인',
                                  assets: [?assetSnapshot.data],
                                  onHoldingClosed: _reloadHolding,
                                ),
                          ),
                        ],
                        if (!displayHolding.isCashLike) ...[
                          SizedBox(height: context.spacing.sm),
                          Row(
                            children: [
                              Expanded(
                                child: AppPrimaryButton(
                                  label: '매수',
                                  onPressed: () => _openTrade(
                                    displayHolding,
                                    InstrumentTradeSide.buy,
                                  ),
                                ),
                              ),
                              if (displayHolding.quantity > 0) ...[
                                SizedBox(width: context.spacing.sm),
                                Expanded(
                                  child: AppSecondaryButton(
                                    label: '매도',
                                    onPressed: () => _openTrade(
                                      displayHolding,
                                      InstrumentTradeSide.sell,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          if (displayHolding.id != null &&
                              displayHolding.assetId != null) ...[
                            SizedBox(height: context.spacing.sm),
                            Row(
                              children: [
                                Expanded(
                                  child: AppSecondaryButton(
                                    label: '배당',
                                    onPressed: () => _openTransactionForm(
                                      displayHolding,
                                      defaultType: '배당',
                                    ),
                                  ),
                                ),
                                if (canMoveHolding) ...[
                                  SizedBox(width: context.spacing.sm),
                                  Expanded(
                                    child: AppSecondaryButton(
                                      label: '이동',
                                      onPressed: () => _moveHolding(displayHolding),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ],
                        if (loadSupplemental &&
                            MarketDataService.instance.supportsPriceHistory(
                              displayHolding,
                            )) ...[
                          SizedBox(height: context.spacing.md),
                          HoldingPriceHistoryCard(
                            holding: displayHolding,
                            marketData: MarketDataService.instance,
                            refreshVersion: _priceHistoryRefreshVersion,
                            showAveragePrice: !marketOnly,
                            quoteReceivedAt: marketOnly ? market.receivedAt : null,
                          ),
                        ],
                        if (loadSupplemental &&
                            displayHolding.symbol.trim().isNotEmpty &&
                            (marketOnly || displayHolding.quantity > 0)) ...[
                          FutureBuilder<CompanyNewsSummaryItem?>(
                            future: _companyNewsForSymbol(
                              displayHolding.symbol,
                            ),
                            builder: (context, snapshot) {
                              final item = snapshot.data;
                              if (snapshot.connectionState !=
                                      ConnectionState.done ||
                                  item == null ||
                                  item.newsCount == 0 ||
                                  item.summary?.isNotEmpty != true) {
                                return const SizedBox.shrink();
                              }
                              return Padding(
                                padding: EdgeInsets.only(
                                  top: context.spacing.md,
                                ),
                                child: CompanyNewsSummaryCard(
                                  title: '종목 뉴스',
                                  items: [item],
                                ),
                              );
                            },
                          ),
                          FutureBuilder<EquityResearchReportSummary?>(
                            future: _equityResearchForSymbol(
                              displayHolding.symbol,
                            ),
                            builder: (context, snapshot) {
                              final report = snapshot.data;
                              if (snapshot.connectionState !=
                                      ConnectionState.done ||
                                  report == null) {
                                return const SizedBox.shrink();
                              }
                              return Padding(
                                padding: EdgeInsets.only(
                                  top: context.spacing.md,
                                ),
                                child: EquityResearchReportCard(
                                  title: '최신 리서치',
                                  reports: [report],
                                ),
                              );
                            },
                          ),
                        ],
                        SizedBox(
                          height: context.spacing.md + context.spacing.xs / 2,
                        ),
                        FutureBuilder<FundMarketDetails?>(
                          future: _fundDetailsFuture,
                          builder: (context, fundSnapshot) {
                            final fundDetails = fundSnapshot.data;
                            final detailSections = _buildHoldingDetailSections(
                              assetType: assetType,
                              holding: displayHolding,
                              market: market,
                              fundDetails: fundDetails,
                              marketOnly: marketOnly,
                            );
                            return Column(
                              children: [
                                for (final section in detailSections)
                                  if (!marketOnly ||
                                      section.title != '보유 정보') ...[
                                    _CardSection(
                                      title: section.title,
                                      child: section.title == '구성 종목'
                                          ? _FundComponentsList(
                                              items: fundDetails!.topComponents,
                                            )
                                          : Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                if (section.title ==
                                                    '시장 정보') ...[
                                                  _MarketRequestStatus(
                                                    label: '시세',
                                                    cachedAt: _cachedQuote?.receivedAt,
                                                    loading: marketLoading,
                                                    failed:
                                                        result?.isFallback ??
                                                        true,
                                                    unavailableMessage: result?.queueBusy == true
                                                        ? '시세 요청이 몰렸어요. 잠시 후 다시 시도해 주세요.'
                                                        : market.hasPrice
                                                        ? '마지막으로 확인된 시세를 표시하고 있어요.'
                                                        : '현재 시세를 확인할 수 없어요.',
                                                    onRetry: () => setState(
                                                      () =>
                                                          _requestMarketSnapshot(
                                                            holding,
                                                            force: true,
                                                          ),
                                                    ),
                                                  ),
                                                  if (assetType == '펀드')
                                                    _MarketRequestStatus(
                                                      label: 'NAV 상세 정보',
                                                      loading:
                                                          fundSnapshot
                                                              .connectionState ==
                                                          ConnectionState
                                                              .waiting,
                                                      failed:
                                                          fundDetails == null,
                                                      onRetry: () => setState(
                                                        () =>
                                                            _requestFundDetails(
                                                              holding,
                                                            ),
                                                      ),
                                                    ),
                                                ],
                                                if (section.header != null) ...[
                                                  section.header!,
                                                  if (section.items.isNotEmpty)
                                                    SizedBox(
                                                      height:
                                                          context.spacing.sm +
                                                          context.spacing.xs /
                                                              4,
                                                    ),
                                                ],
                                                if (section.items.isNotEmpty)
                                                  _MetricGrid(
                                                    items: section.items,
                                                  ),
                                              ],
                                            ),
                                    ),
                                    SizedBox(height: context.spacing.md),
                                  ],
                              ],
                            );
                          },
                        ),
                        if (!marketOnly) ...[
                          _holdingHistory(displayHolding),
                          SizedBox(height: context.spacing.md),
                          _CardSection(
                            title: '메모',
                            trailing: AppIconButton(
                              tooltip: '메모 수정',
                              onPressed: () => _editHolding(displayHolding),
                              icon: AppIconName.edit,
                              size: VisualSpec.icon.sizeSmall,
                            ),
                            child: Text(
                              displayHolding.note,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _MarketQuoteHero extends StatelessWidget {
  const _MarketQuoteHero({
    required this.instrument,
    required this.market,
    required this.loading,
  });

  final MarketSearchResult instrument;
  final HoldingMarketSnapshot market;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final meta = context.typography.meta.copyWith(
      color: context.colors.neutralTextMuted,
    );
    final hasPrice = (market.currentPriceValue ?? 0) > 0;
    final change = [
      market.dayChange,
      market.dayChangeRate,
    ].where((value) => value.isNotEmpty && value != '-').join(' · ');
    return SizedBox(
      width: double.infinity,
      child: MoneyfySurfaceCard(
        padding: EdgeInsets.all(context.cardPadding()),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide =
                constraints.maxWidth >=
                MediaQuery.textScalerOf(context).scale(440);
            final identity = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(instrument.name, style: context.typography.sectionTitle),
                SizedBox(height: context.spacing.xs),
                Text(instrument.marketLabel, style: meta),
              ],
            );
            final quote = Column(
              crossAxisAlignment: wide
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                Text('현재가', style: meta),
                Text(
                  hasPrice
                      ? market.currentPrice
                      : loading
                      ? '조회 중'
                      : '시세 미제공',
                  style: hasPrice
                      ? context.typography.heroNumber
                      : context.typography.cardTitle,
                ),
                if (!market.isFallback && change.isNotEmpty)
                  Text(
                    '전일 대비 $change',
                    style: meta.copyWith(
                      color: _holdingValueStringColor(context, change),
                    ),
                  ),
              ],
            );
            if (wide) {
              return Row(
                children: [
                  Expanded(flex: 3, child: identity),
                  SizedBox(width: context.spacing.lg),
                  Flexible(
                    flex: 2,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: quote,
                    ),
                  ),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                identity,
                SizedBox(height: context.spacing.md),
                quote,
              ],
            );
          },
        ),
      ),
    );
  }
}

bool _isCashLikeHolding(HoldingItem holding) {
  return holding.isCashLike;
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

class _CardSection extends StatelessWidget {
  const _CardSection({required this.title, required this.child, this.trailing});

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return AppDetailSection(title: title, trailing: trailing, child: child);
  }
}

class _MarketRequestStatus extends StatelessWidget {
  const _MarketRequestStatus({
    required this.label,
    required this.loading,
    required this.failed,
    required this.onRetry,
    this.unavailableMessage,
    this.cachedAt,
  });

  final String label;
  final bool loading;
  final bool failed;
  final VoidCallback onRetry;
  final String? unavailableMessage;
  final DateTime? cachedAt;

  @override
  Widget build(BuildContext context) {
    if (!loading && !failed) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: context.spacing.sm),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: context.spacing.sm,
        children: [
          Text(
            loading
                ? '$label 불러오는 중…'
                : unavailableMessage ?? '$label 조회에 실패했습니다.',
          ),
          if (cachedAt case final time?)
            Text('저장 시세 · ${time.toLocal().toString().substring(0, 16)}'),
          if (!loading)
            TextButton(onPressed: onRetry, child: const Text('다시 시도')),
        ],
      ),
    );
  }
}

String _formatSignedCurrency(double amount) {
  return MoneyfyDisplayCurrencySettings.formatSignedAmountFromKrw(amount);
}

IconData _holdingIconForType(String? assetType) {
  switch (assetType) {
    case '주식':
      return Icons.show_chart_rounded;
    case '펀드':
      return Icons.pie_chart_rounded;
    case '코인':
      return Icons.currency_bitcoin_rounded;
    case '현금':
      return Icons.account_balance_wallet_rounded;
    default:
      return Icons.account_balance_rounded;
  }
}

class _HoldingHeroDeltaMetricRow extends StatelessWidget {
  const _HoldingHeroDeltaMetricRow({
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
    return Row(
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
        Flexible(
          flex: 2,
          child: Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: context.spacing.xs,
              children: [
                Text(
                  value,
                  style: context.typography.caption.copyWith(
                    fontSize: context.fontSizes.s16,
                    fontWeight: AppFontWeights.semibold,
                    color: _holdingValueStringColor(context, value),
                  ),
                ),

                if (showDeltaChip)
                  DeltaChip(
                    value: rawValue,
                    percent: percentValue,
                    mode: DeltaChipMode.percent,
                    vivid: true,
                  )
                else
                  const _HoldingHeroDashChip(),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _HoldingHeroDashChip extends StatelessWidget {
  const _HoldingHeroDashChip();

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

class _HoldingComparisonMetrics {
  const _HoldingComparisonMetrics({
    required this.valuationProfit,
    required this.valuationProfitRate,
    required this.monthlyProfit,
    required this.monthlyProfitRate,
    required this.dailyProfit,
    required this.dailyProfitRate,
    required this.hasMonthlyComparison,
    required this.hasDailyComparison,
  });

  factory _HoldingComparisonMetrics.fromHolding(HoldingItem holding) {
    return _HoldingComparisonMetrics(
      valuationProfit: holding.profitAmount,
      valuationProfitRate: holding.profitRate,
      monthlyProfit: 0,
      monthlyProfitRate: 0,
      dailyProfit: 0,
      dailyProfitRate: 0,
      hasMonthlyComparison: false,
      hasDailyComparison: false,
    );
  }

  final double valuationProfit;
  final double valuationProfitRate;
  final double monthlyProfit;
  final double monthlyProfitRate;
  final double dailyProfit;
  final double dailyProfitRate;
  final bool hasMonthlyComparison;
  final bool hasDailyComparison;
}

Future<_HoldingComparisonMetrics> _loadHoldingComparisonMetrics(
  HoldingItem holding,
) async {
  final currentValue = holding.valuationAmount;
  final valuationProfit = holding.profitAmount;
  final valuationProfitRate = holding.profitRate;

  final monthlyPrevious = await _resolveHoldingComparisonValue(
    holding: holding,
    dateCandidates: [_previousMonthComparisonDate(DateTime.now())],
    includeRecentFallback: true,
  );
  final dailyPrevious = await _resolveHoldingComparisonValue(
    holding: holding,
    dateCandidates: [
      _snapshotDate(DateTime.now().subtract(const Duration(days: 1))),
      _snapshotDate(DateTime.now().subtract(const Duration(days: 2))),
    ],
    includeRecentFallback: true,
  );

  final hasMonthly = _isUsableComparisonValue(monthlyPrevious);
  final hasDaily = _isUsableComparisonValue(dailyPrevious);
  final monthlyPreviousValue = monthlyPrevious ?? 0.0;
  final dailyPreviousValue = dailyPrevious ?? 0.0;
  final monthlyProfit = hasMonthly ? currentValue - monthlyPreviousValue : 0.0;
  final monthlyRate = !hasMonthly || monthlyPreviousValue == 0
      ? 0.0
      : (monthlyProfit / monthlyPreviousValue) * 100;
  final dailyProfit = hasDaily ? currentValue - dailyPreviousValue : 0.0;
  final dailyRate = !hasDaily || dailyPreviousValue == 0
      ? 0.0
      : (dailyProfit / dailyPreviousValue) * 100;

  return _HoldingComparisonMetrics(
    valuationProfit: valuationProfit,
    valuationProfitRate: valuationProfitRate,
    monthlyProfit: monthlyProfit,
    monthlyProfitRate: monthlyRate,
    dailyProfit: dailyProfit,
    dailyProfitRate: dailyRate,
    hasMonthlyComparison: hasMonthly,
    hasDailyComparison: hasDaily,
  );
}

bool _isUsableComparisonValue(double? value) {
  return value != null &&
      value.isFinite &&
      value.abs() >= _kComparisonValueEpsilon;
}

Future<double?> _resolveHoldingComparisonValue({
  required HoldingItem holding,
  required List<String> dateCandidates,
  required bool includeRecentFallback,
}) async {
  for (final snapshotDate in dateCandidates) {
    final rows = await AppDatabase.instance
        .fetchPortfolioSnapshotHoldingItemsByDates([snapshotDate]);
    final value = _findHoldingSnapshotValue(rows: rows, holding: holding);
    if (value != null) {
      return value;
    }
  }

  if (!includeRecentFallback) return null;
  final snapshots = await AppDatabase.instance.fetchRecentPortfolioSnapshots(
    maxDates: 12,
  );
  if (snapshots.isEmpty) return null;

  final todaySnapshotDate = _snapshotDate(DateTime.now());
  final blockedDates = <String>{...dateCandidates, todaySnapshotDate};

  for (final snapshot in snapshots.reversed) {
    final fallbackDate = snapshot.snapshotDate;
    if (blockedDates.contains(fallbackDate)) continue;
    final fallbackRows = await AppDatabase.instance
        .fetchPortfolioSnapshotHoldingItemsByDates([fallbackDate]);
    final value = _findHoldingSnapshotValue(
      rows: fallbackRows,
      holding: holding,
    );
    if (value != null) {
      return value;
    }
  }
  return null;
}

double? _findHoldingSnapshotValue({
  required List<DailyPortfolioSnapshotHoldingItem> rows,
  required HoldingItem holding,
}) {
  final holdingId = holding.id;
  if (holdingId != null) {
    for (final row in rows) {
      if (row.holdingId == holdingId) {
        return row.totalValuationAmount;
      }
    }
  }

  final targetAssetId = holding.assetId;
  final targetAssetTitle = (holding.assetTitle ?? '').trim().toLowerCase();
  final targetCurrency = holding.currencyCode.trim().toLowerCase();
  final targetName = holding.name.trim().toLowerCase();
  final targetSymbol = holding.symbol.trim().toLowerCase();

  bool rowMatchesNameAndSymbol(DailyPortfolioSnapshotHoldingItem row) {
    final rowName = row.holdingName.trim().toLowerCase();
    final rowSymbol = row.holdingSymbol.trim().toLowerCase();
    if (rowName != targetName) return false;
    if (targetSymbol.isNotEmpty && rowSymbol != targetSymbol) return false;
    return true;
  }

  bool rowMatchesCurrency(DailyPortfolioSnapshotHoldingItem row) {
    if (targetCurrency.isEmpty) return true;
    final rowCurrency = row.currencyCode.trim().toLowerCase();
    if (rowCurrency.isEmpty) return true;
    return rowCurrency == targetCurrency;
  }

  // Prefer matching inside the same asset first to avoid cross-asset symbol collisions.
  for (final row in rows) {
    if (targetAssetId != null && row.assetId != targetAssetId) {
      continue;
    }
    if (!rowMatchesCurrency(row)) continue;
    if (rowMatchesNameAndSymbol(row)) {
      return row.totalValuationAmount;
    }
  }

  // Legacy fallback: if snapshot row has no asset id, allow name/symbol/currency match.
  if (targetAssetId != null) {
    for (final row in rows) {
      if (row.assetId != null) continue;
      final rowAssetTitle = row.assetTitle.trim().toLowerCase();
      if (targetAssetTitle.isNotEmpty &&
          rowAssetTitle.isNotEmpty &&
          rowAssetTitle != targetAssetTitle) {
        continue;
      }
      if (!rowMatchesCurrency(row)) continue;
      if (rowMatchesNameAndSymbol(row)) {
        return row.totalValuationAmount;
      }
    }
  }

  // Fallback for migrated/synced data where assetId changed across snapshots.
  for (final row in rows) {
    final rowAssetTitle = row.assetTitle.trim().toLowerCase();
    if (targetAssetTitle.isNotEmpty &&
        rowAssetTitle.isNotEmpty &&
        rowAssetTitle != targetAssetTitle) {
      continue;
    }
    if (!rowMatchesCurrency(row)) continue;
    if (rowMatchesNameAndSymbol(row)) {
      return row.totalValuationAmount;
    }
  }

  // Last resort: title also changed, keep name/symbol/currency only.
  for (final row in rows) {
    if (!rowMatchesCurrency(row)) continue;
    if (rowMatchesNameAndSymbol(row)) {
      return row.totalValuationAmount;
    }
  }
  return null;
}

class _MetricTileData {
  const _MetricTileData({required this.label, required this.value});

  final String label;
  final String value;
}

class _HoldingDetailSection {
  const _HoldingDetailSection({
    required this.title,
    required this.items,
    this.header,
  });

  final String title;
  final List<_MetricTileData> items;
  final Widget? header;
}

List<_HoldingDetailSection> _buildHoldingDetailSections({
  required String? assetType,
  required HoldingItem holding,
  required HoldingMarketSnapshot market,
  required FundMarketDetails? fundDetails,
  required bool marketOnly,
}) {
  final displayPrice = marketOnly && (market.currentPriceValue ?? 0) <= 0
      ? '-'
      : market.currentPrice;
  final portfolioSection = _HoldingDetailSection(
    title: '보유 정보',
    items: [
      _MetricTileData(
        label: holding.primaryMetricLabel,
        value: holding.primaryMetricValue,
      ),
      _MetricTileData(
        label: holding.secondaryMetricLabel,
        value: holding.secondaryMetricValue,
      ),
      _MetricTileData(
        label: holding.quantityMetricLabel,
        value: holding.quantityMetricValue,
      ),
      _MetricTileData(
        label: holding.purchaseMetricLabel,
        value: holding.purchaseMetricValue,
      ),
      _MetricTileData(
        label: '수익',
        value: _formatSignedCurrency(holding.profitAmount),
      ),
      _MetricTileData(label: '수익률', value: holding.change),
    ],
  );

  switch (assetType) {
    case '주식':
      final sessionDate = market.marketSessionDate;
      final sessionLabel = sessionDate == null
          ? ''
          : ' (${sessionDate.month}/${sessionDate.day})';
      return [
        portfolioSection,
        _HoldingDetailSection(
          title: '52주 범위',
          header: WeekRangeBar(
            lowLabel: market.week52Low,
            highLabel: market.week52High,
            currentLabel: market.currentPrice,
            lowPrice: market.week52LowValue,
            highPrice: market.week52HighValue,
            currentPrice: market.currentPriceValue,
          ),
          items: const [],
        ),
        _HoldingDetailSection(
          title: '시장 정보',
          items: [
            _MetricTileData(label: '현재가', value: displayPrice),
            _MetricTileData(label: '전일종가', value: market.previousClose),
            _MetricTileData(label: '등락액', value: market.dayChange),
            _MetricTileData(label: '등락률', value: market.dayChangeRate),
            _MetricTileData(label: '시가$sessionLabel', value: market.openPrice),
            _MetricTileData(label: '고가$sessionLabel', value: market.highPrice),
            _MetricTileData(label: '저가$sessionLabel', value: market.lowPrice),
            _MetricTileData(label: '거래량$sessionLabel', value: market.volume),
            _MetricTileData(label: '거래대금$sessionLabel', value: market.turnover),
            _MetricTileData(label: '시장', value: market.marketName),
          ],
        ),
        _HoldingDetailSection(
          title: '밸류에이션',
          items: [
            _MetricTileData(label: 'PER', value: market.per),
            _MetricTileData(label: 'PBR', value: market.pbr),
            _MetricTileData(label: 'EPS', value: market.eps),
            _MetricTileData(label: 'BPS', value: market.bps),
          ],
        ),
      ];
    case '코인':
      return [
        _HoldingDetailSection(
          title: '보유 정보',
          items: [
            _MetricTileData(label: '현재가', value: holding.primaryMetricValue),
            _MetricTileData(label: '평단', value: holding.secondaryMetricValue),
            _MetricTileData(label: '수량', value: holding.quantityMetricValue),
            _MetricTileData(label: '매수금액', value: holding.purchaseMetricValue),
            _MetricTileData(
              label: '수익',
              value: _formatSignedCurrency(holding.profitAmount),
            ),
            _MetricTileData(label: '수익률', value: holding.change),
          ],
        ),
        _HoldingDetailSection(
          title: '시장 정보',
          items: [
            _MetricTileData(label: '현재가', value: displayPrice),
            _MetricTileData(label: '전일종가', value: market.previousClose),
            _MetricTileData(label: '등락액', value: market.dayChange),
            _MetricTileData(label: '등락률', value: market.dayChangeRate),
            _MetricTileData(label: '시가', value: market.openPrice),
            _MetricTileData(label: '고가', value: market.highPrice),
            _MetricTileData(label: '저가', value: market.lowPrice),
          ],
        ),
        _HoldingDetailSection(
          title: '거래 / 호가',
          items: [
            _MetricTileData(label: '24h 거래대금', value: market.quoteVolume24h),
            _MetricTileData(label: '24h 거래량', value: market.targetVolume24h),
            _MetricTileData(label: '매도 최저가', value: market.bestAskPrice),
            _MetricTileData(label: '매수 최고가', value: market.bestBidPrice),
            _MetricTileData(label: '매도 수량', value: market.bestAskQty),
            _MetricTileData(label: '매수 수량', value: market.bestBidQty),
            _MetricTileData(
              label: '거래쌍',
              value: '${market.targetCurrency}/${market.quoteCurrency}',
            ),
          ],
        ),
      ];
    case '펀드':
      return [
        _HoldingDetailSection(
          title: '보유 정보',
          items: [
            _MetricTileData(label: '현재가', value: displayPrice),
            _MetricTileData(
              label: '기준 단가',
              value: holding.secondaryMetricValue,
            ),
            _MetricTileData(label: '보유 수량', value: holding.quantityMetricValue),
            _MetricTileData(label: '매수금액', value: holding.purchaseMetricValue),
            _MetricTileData(
              label: '수익',
              value: _formatSignedCurrency(holding.profitAmount),
            ),
            _MetricTileData(label: '수익률', value: holding.change),
          ],
        ),
        _HoldingDetailSection(
          title: '52주 범위',
          header: WeekRangeBar(
            lowLabel: market.week52Low,
            highLabel: market.week52High,
            currentLabel: market.currentPrice,
            lowPrice: market.week52LowValue,
            highPrice: market.week52HighValue,
            currentPrice: market.currentPriceValue,
          ),
          items: const [],
        ),
        _HoldingDetailSection(
          title: '시장 정보',
          items: [
            _MetricTileData(label: '현재가', value: displayPrice),
            _MetricTileData(label: '전일종가', value: market.previousClose),
            _MetricTileData(label: '등락액', value: market.dayChange),
            _MetricTileData(label: '등락률', value: market.dayChangeRate),
            _MetricTileData(label: '시가', value: market.openPrice),
            _MetricTileData(label: '고가', value: market.highPrice),
            _MetricTileData(label: '저가', value: market.lowPrice),
            _MetricTileData(label: '거래량', value: market.volume),
            _MetricTileData(label: '거래대금', value: market.turnover),
            _MetricTileData(label: 'NAV', value: market.nav),
            _MetricTileData(label: 'NAV 등락률', value: market.navChangeRate),
            _MetricTileData(
              label: 'NAV 시가',
              value: fundDetails?.navOpen ?? '-',
            ),
            _MetricTileData(
              label: 'NAV 고가',
              value: fundDetails?.navHigh ?? '-',
            ),
            _MetricTileData(label: 'NAV 저가', value: fundDetails?.navLow ?? '-'),
          ],
        ),
        _HoldingDetailSection(
          title: '밸류에이션',
          items: [
            _MetricTileData(label: '괴리율', value: market.disparityRate),
            _MetricTileData(label: '추적 오차율', value: market.trackingError),
            _MetricTileData(label: '외국인 보유율', value: market.foreignHoldRate),
            _MetricTileData(label: '배당 주기', value: market.dividendCycle),
            _MetricTileData(label: '분류', value: market.etfCategory),
            _MetricTileData(label: '상장일', value: market.listingDate),
          ],
        ),
        if ((fundDetails?.hasCompleteFundInfo ?? false) &&
            market.netAssets != '-')
          _HoldingDetailSection(
            title: 'ETF / 펀드 정보',
            items: [
              _MetricTileData(label: '순자산총액', value: market.netAssets),
              _MetricTileData(
                label: 'ETF 순자산총액',
                value: fundDetails?.netAssetsTotal ?? '-',
              ),
              _MetricTileData(
                label: '구성 종목 수',
                value: fundDetails?.componentCount ?? '-',
              ),
              _MetricTileData(
                label: '구성종목 시가총액',
                value: fundDetails?.componentMarketCap ?? '-',
              ),
              _MetricTileData(
                label: 'CU 단위 증권 수',
                value: fundDetails?.cuUnitCount ?? '-',
              ),
            ],
          ),
        if (fundDetails != null && fundDetails.topComponents.isNotEmpty)
          const _HoldingDetailSection(title: '구성 종목', items: []),
      ];
    case '현금':
      return [
        _HoldingDetailSection(
          title: '잔고 정보',
          items: [
            _MetricTileData(label: '평가금액', value: holding.value),
            _MetricTileData(label: '잔액', value: holding.quantityMetricValue),
            _MetricTileData(
              label: '거래 건수',
              value: '${holding.transactions.length}건',
            ),
            _MetricTileData(label: '기준 통화', value: holding.currencyCode),
          ],
        ),
      ];
    default:
      return [portfolioSection];
  }
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.items});

  final List<_MetricTileData> items;

  @override
  Widget build(BuildContext context) {
    final rows = <List<_MetricTileData>>[
      for (var index = 0; index < items.length; index += 2)
        [items[index], if (index + 1 < items.length) items[index + 1]],
    ];

    return Column(
      children: [
        for (var rowIndex = 0; rowIndex < rows.length; rowIndex++) ...[
          _MetricGridRow(items: rows[rowIndex]),
          if (rowIndex != rows.length - 1)
            Divider(
              height: 1,
              thickness: 1,
              color: Theme.of(
                context,
              ).colorScheme.outlineVariant.withValues(alpha: 0.58),
            ),
        ],
      ],
    );
  }
}

class _MetricGridRow extends StatelessWidget {
  const _MetricGridRow({required this.items});

  final List<_MetricTileData> items;

  @override
  Widget build(BuildContext context) {
    final dividerColor = Theme.of(
      context,
    ).colorScheme.outlineVariant.withValues(alpha: 0.58);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _MetricTile(label: items[0].label, value: items[0].value),
          ),
          if (items.length > 1) ...[
            VerticalDivider(width: 1, thickness: 1, color: dividerColor),
            Expanded(
              child: _MetricTile(label: items[1].label, value: items[1].value),
            ),
          ],
        ],
      ),
    );
  }
}

class WeekRangeBar extends StatelessWidget {
  const WeekRangeBar({
    super.key,
    required this.lowLabel,
    required this.highLabel,
    required this.currentLabel,
    required this.lowPrice,
    required this.highPrice,
    required this.currentPrice,
  });

  final String lowLabel;
  final String highLabel;
  final String currentLabel;
  final double? lowPrice;
  final double? highPrice;
  final double? currentPrice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final low = lowPrice;
    final high = highPrice;
    final current = currentPrice;
    final hasRange =
        low != null && high != null && current != null && high > low;
    final position = hasRange
        ? ((current - low) / (high - low)).clamp(0.0, 1.0)
        : 0.5;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        context.spacing.xs,
        context.spacing.sm,
        context.spacing.xs,
        context.spacing.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: context.spacing.xs / 2),
          LayoutBuilder(
            builder: (context, constraints) {
              const endpointSize = 10.0;
              const markerSize = 12.0;
              const trackCenter = 40.0;
              final width = constraints.maxWidth;
              final markerCenter =
                  endpointSize / 2 + (width - endpointSize) * position;
              final pillWidth = width.clamp(0.0, 84.0);
              final pillLeft = (markerCenter - pillWidth / 2).clamp(
                0.0,
                width - pillWidth,
              );
              return SizedBox(
                height: 64,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      top: trackCenter - 4,
                      child: Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: context.colors.neutralOutline,
                          borderRadius: BorderRadius.circular(
                            context.radius.rPill,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: trackCenter - endpointSize / 2,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Container(
                            width: endpointSize,
                            height: endpointSize,
                            decoration: BoxDecoration(
                              color: context.colors.neutralText,
                              shape: BoxShape.circle,
                            ),
                          ),
                          Container(
                            width: endpointSize,
                            height: endpointSize,
                            decoration: BoxDecoration(
                              color: context.colors.neutralText,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      left: pillLeft,
                      top: 4,
                      width: pillWidth,
                      child: Center(
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: context.spacing.xs,
                            vertical: context.spacing.xs / 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary,
                            borderRadius: BorderRadius.circular(
                              context.radius.rPill,
                            ),
                          ),
                          child: Text(
                            currentLabel,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.visible,
                            softWrap: false,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onPrimary,
                              fontWeight: AppFontWeights.semibold,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: markerCenter - markerSize / 2,
                      top: trackCenter - markerSize / 2,
                      width: markerSize,
                      height: markerSize,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          SizedBox(height: context.spacing.xs / 2),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                lowLabel,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: context.colors.neutralText,
                  fontWeight: AppFontWeights.semibold,
                ),
              ),
              Text(
                highLabel,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: context.colors.neutralText,
                  fontWeight: AppFontWeights.semibold,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FundComponentsList extends StatelessWidget {
  const _FundComponentsList({required this.items});

  final List<FundComponentItem> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const Text('이번 시세 응답에 구성 종목 내역이 없어요.');
    }
    return Column(
      children: [
        for (var index = 0; index < items.length; index++) ...[
          _FundComponentRow(item: items[index]),
          if (index != items.length - 1) const Divider(height: 20),
        ],
      ],
    );
  }
}

class _FundComponentRow extends StatelessWidget {
  const _FundComponentRow({required this.item});

  final FundComponentItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.name, style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                item.code,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: context.colors.neutralTextMuted,
                ),
              ),
            ],
          ),
        ),
        SizedBox(width: context.spacing.sm),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              item.weight,
              style: theme.textTheme.titleMedium?.copyWith(
                color: context.colors.neutralText,
                fontWeight: AppFontWeights.semibold,
              ),
            ),
            SizedBox(height: context.spacing.xs / 2),
            Text(
              item.changeRate,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: _holdingValueStringColor(context, item.changeRate),
              ),
            ),
            SizedBox(height: context.spacing.xs / 2),
            Text(
              item.valuationAmount,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: context.colors.neutralText,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      constraints: const BoxConstraints(minHeight: 92),
      padding: EdgeInsets.all(context.spacing.sm + context.spacing.xs / 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: context.colors.neutralTextMuted,
            ),
          ),
          SizedBox(height: context.spacing.xs),
          Text(
            value,
            style: theme.textTheme.titleMedium?.copyWith(
              color: _holdingValueStringColor(context, value),
              fontWeight: AppFontWeights.semibold,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _TransactionRow extends StatelessWidget {
  const _TransactionRow({
    super.key,
    required this.holding,
    required this.transaction,
    required this.showColumns,
    required this.onEdit,
    required this.onDelete,
    this.onReverse,
  });

  final HoldingItem holding;
  final TransactionItem transaction;
  final bool showColumns;
  final VoidCallback onEdit;
  final Future<void> Function() onDelete;
  final VoidCallback? onReverse;

  @override
  Widget build(BuildContext context) {
    final type = transaction.type.trim();
    final canEdit =
        !transaction.isLedgerBacked ||
        transaction.canOpenInvestmentFormFromLedger;
    String formatAmount(double amount) =>
        MoneyfyDisplayCurrencySettings.formatAmountFromSource(
          amount,
          sourceCurrency: holding.currencyCode,
          exchangeRate: holding.exchangeRate,
        );

    return TransactionHistoryRow(
      date: transaction.date,
      typeLabel: type,
      description: [
        if (transaction.memo.trim().isNotEmpty) transaction.memo.trim(),
        if (transaction.isHoldingMove && (transaction.quantityValue ?? 0) > 0)
          '수량 ${transaction.quantity}',
        if (transaction.moveReversed) '취소됨',
        if (!transaction.includeInCalculations) '기록전용',
      ].join(' · '),
      amountText: transaction.isHoldingMove
          ? '—'
          : formatAmount(transaction.displayTotalAmount),
      amountColor: _holdingTransactionAmountColor(context, transaction),
      priceDetail: transactionHistoryPriceDetail(
        transaction,
        assetType: holding.assetType ?? holding.assetTitle,
        formatAmount: formatAmount,
      ),
      isTrade: isTransactionHistoryTrade(transaction),
      showColumns: showColumns,
      groupTag: _HoldingDetailPageState._kSlidableGroupTag,
      onEdit: canEdit ? onEdit : null,
      onReverse: onReverse,
      onOpenOriginal: transaction.relatedMoveClientId == null ? null :
          () => showOriginalHoldingMove(context, transaction.relatedMoveClientId!),
      onOpenSource:
          transaction.moveSourceHoldingId != null &&
              transaction.moveSourceHoldingId != holding.id
          ? () => context.openHoldingDetail(
              HoldingDetailRouteArgs(
                holdingId: transaction.moveSourceHoldingId!,
                holdingClientId: transaction.moveSourceHoldingClientId,
                focusHistory: true,
              ),
            )
          : null,
      onDelete: transaction.isHoldingMove ? null : onDelete,
    );
  }
}

Color _holdingTransactionAmountColor(
  BuildContext context,
  TransactionItem transaction,
) {
  return switch (TransactionFlowCategory.normalize(transaction.flowCategory)) {
    TransactionFlowCategory.externalDeposit => context.colors.positiveOn,
    TransactionFlowCategory.externalWithdrawal => context.colors.negativeOn,
    _ => context.colors.neutralText,
  };
}

Color _holdingValueStringColor(BuildContext context, String value) {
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

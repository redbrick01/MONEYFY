import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:moneyfy/design_system/spec.dart';

import 'package:moneyfy/components/chips/moneyfy_pill.dart';
import 'package:moneyfy/components/metrics/app_metric_tile.dart';
import 'package:moneyfy/components/panels/app_inner_panel.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/analysis/services/benchmark_price_service.dart';
import 'package:moneyfy/features/analysis/services/portfolio_drawdown.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/widgets/moneyfy_ui.dart';

const _assetChangeSnapshotLimit = 60;

class PortfolioAnalysisMvpPage extends StatelessWidget {
  const PortfolioAnalysisMvpPage({super.key});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_PortfolioAnalysisMvpData>(
      future: _loadPortfolioAnalysisMvpData(),
      builder: (context, snapshot) {
        final data = snapshot.data;
        return MoneyfyPage(
          title: '포트폴리오 진단',
          subtitle: '위험 신호, 조정 후보, 집중도를 한곳에서 확인해요',
          children: [
            if (snapshot.connectionState == ConnectionState.waiting &&
                data == null)
              const _LoadingCard()
            else if (snapshot.hasError)
              const _MessageCard(
                icon: Icons.error_outline_rounded,
                title: '분석 데이터를 불러오지 못했어요',
                body: '잠시 후 다시 시도해 주세요.',
              )
            else if (data == null || data.assets.isEmpty) ...[
              const _MessageCard(
                icon: Icons.add_chart_rounded,
                title: '분석할 자산이 없어요',
                body: '자산과 보유 종목을 추가하면 포트폴리오 진단을 확인할 수 있어요.',
              ),
              if (data != null) ...[
                SizedBox(height: context.spacing.sectionGap),
                _PortfolioPerformanceCard(data: data),
              ],
            ] else ...[
              _OverviewCard(data: data),
              SizedBox(height: context.spacing.sectionGap),
              _PortfolioPerformanceCard(data: data),
              SizedBox(height: context.spacing.sectionGap),
              _AttentionItemsCard(data: data),
              SizedBox(height: context.spacing.sectionGap),
              _RebalancePreviewCard(data: data),
              SizedBox(height: context.spacing.sectionGap),
              _PerformanceContributionCard(data: data),
              SizedBox(height: context.spacing.sectionGap),
              _AssetChangeCauseCard(data: data),
              SizedBox(height: context.spacing.sectionGap),
              _ConcentrationCard(data: data),
            ],
          ],
        );
      },
    );
  }
}

Future<_PortfolioAnalysisMvpData> _loadPortfolioAnalysisMvpData() async {
  final db = AppDatabase.instance;
  final results = await Future.wait<Object>([
    db.fetchAssets(),
    db.fetchAssetAllocationTargets(),
    db.fetchAllPortfolioSnapshots(),
  ]);
  final assets = (results[0] as List<AssetItem>)
      .where((asset) => !asset.isHidden && asset.totalValuationAmount > 0)
      .toList(growable: false);
  final targetRatios = results[1] as Map<int, double>;
  final snapshots = results[2] as List<DailyPortfolioSnapshot>;
  final metrics = await loadPortfolioPerformanceMetrics(db, snapshots);
  final period = snapshots.length < 2
      ? null
      : (from: snapshots.first.snapshotDate, to: snapshots.last.snapshotDate);
  BenchmarkRiskFreeRate? riskFreeRate;
  if (period != null && metrics.dailyReturnCount >= minimumSharpeObservations) {
    final service = BenchmarkPriceService.instance;
    await service
        .ensureRiskFreeRates(from: period.from, to: period.to)
        .timeout(const Duration(seconds: 5), onTimeout: () => 0);
    riskFreeRate = await service.fetchLatestRiskFreeRate(to: period.to);
  }
  return _PortfolioAnalysisMvpData(
    assets: assets,
    targetRatios: targetRatios,
    snapshots: snapshots
        .skip(math.max(0, snapshots.length - _assetChangeSnapshotLimit))
        .toList(growable: false),
    metrics: metrics,
    metricsPeriod: period,
    riskFreeRate: riskFreeRate,
  );
}

class _PortfolioAnalysisMvpData {
  const _PortfolioAnalysisMvpData({
    required this.assets,
    required this.targetRatios,
    required this.snapshots,
    required this.metrics,
    required this.metricsPeriod,
    required this.riskFreeRate,
  });

  final List<AssetItem> assets;
  final Map<int, double> targetRatios;
  final List<DailyPortfolioSnapshot> snapshots;
  final PortfolioPerformanceMetrics metrics;
  final ({String from, String to})? metricsPeriod;
  final BenchmarkRiskFreeRate? riskFreeRate;

  PortfolioDrawdown? get drawdown => metrics.drawdown;

  double get totalValue =>
      assets.fold<double>(0, (sum, asset) => sum + asset.totalValuationAmount);

  double get totalPurchase =>
      assets.fold<double>(0, (sum, asset) => sum + asset.totalPurchaseAmount);

  double get totalProfit => totalValue - totalPurchase;

  double get totalProfitRate {
    if (totalPurchase <= 0) return 0;
    return (totalProfit / totalPurchase) * 100;
  }

  List<_AssetMetric> get assetMetrics {
    if (totalValue <= 0) return const [];
    return assets
        .map(
          (asset) => _AssetMetric(
            asset: asset,
            ratio: (asset.totalValuationAmount / totalValue) * 100,
            targetRatio: asset.id == null ? null : targetRatios[asset.id!],
          ),
        )
        .toList(growable: false)
      ..sort((a, b) => b.value.compareTo(a.value));
  }

  List<_HoldingConcentrationMetric> get holdingConcentrationMetrics {
    return assets
        .map(_HoldingConcentrationMetric.fromAsset)
        .where((metric) => metric != null)
        .cast<_HoldingConcentrationMetric>()
        .toList(growable: false)
      ..sort((a, b) => b.hhiScore.compareTo(a.hhiScore));
  }
}

class _AssetMetric {
  const _AssetMetric({
    required this.asset,
    required this.ratio,
    required this.targetRatio,
  });

  final AssetItem asset;
  final double ratio;
  final double? targetRatio;

  String get label => asset.displayName;
  double get value => asset.totalValuationAmount;
  double get profit => asset.totalProfitAmount;
  double get profitRate => asset.totalProfitRate;
  double get targetGap => targetRatio == null ? 0 : ratio - targetRatio!;
}

class _HoldingConcentrationMetric {
  const _HoldingConcentrationMetric({
    required this.assetLabel,
    required this.holdingCount,
    required this.topHoldingLabel,
    required this.topHoldingRatio,
    required this.hhiScore,
  });

  final String assetLabel;
  final int holdingCount;
  final String topHoldingLabel;
  final double topHoldingRatio;
  final int hhiScore;

  _HhiLevel level(BuildContext context) =>
      _HhiLevel.fromScore(context, hhiScore);

  static _HoldingConcentrationMetric? fromAsset(AssetItem asset) {
    final holdings = asset.visibleHoldings
        .where((holding) => holding.valuationAmount > 0)
        .toList(growable: false);
    if (holdings.isEmpty) return null;

    final total = holdings.fold<double>(
      0,
      (sum, holding) => sum + holding.valuationAmount,
    );
    if (total <= 0) return null;

    final ratios =
        holdings
            .map(
              (holding) => (
                label: holding.name.isEmpty ? holding.symbol : holding.name,
                ratio: (holding.valuationAmount / total) * 100,
              ),
            )
            .toList(growable: false)
          ..sort((a, b) => b.ratio.compareTo(a.ratio));

    final hhi = ratios.fold<double>(
      0,
      (sum, holding) => sum + math.pow(holding.ratio / 100, 2).toDouble(),
    );

    return _HoldingConcentrationMetric(
      assetLabel: asset.displayName,
      holdingCount: holdings.length,
      topHoldingLabel: ratios.first.label,
      topHoldingRatio: ratios.first.ratio,
      hhiScore: (hhi * 10000).round(),
    );
  }
}

class _AnalysisSectionCard extends StatelessWidget {
  const _AnalysisSectionCard({
    required this.title,
    required this.child,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SectionCard(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (subtitle != null) ...[
            Text(
              subtitle!,
              style: context.typography.meta.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            SizedBox(height: context.spacing.md),
          ],
          child,
        ],
      ),
    );
  }
}

class _OverviewCard extends StatelessWidget {
  const _OverviewCard({required this.data});

  final _PortfolioAnalysisMvpData data;

  @override
  Widget build(BuildContext context) {
    final diagnosis = _PortfolioDiagnosis.fromData(context, data);
    final drawdown = data.drawdown;
    final maxTargetGap = _maxTargetGap(data.assetMetrics);
    final colors = context.colors;

    return _AnalysisSectionCard(
      title: '진단 요약',
      subtitle: '현재 자산 비중과 스냅샷 기록 기준',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _DiagnosisHero(diagnosis: diagnosis),
          SizedBox(height: context.spacing.md),
          _SectionExplanation(text: diagnosis.reason),
          _MetricGrid(
            metrics: [
              _MetricTileData(
                label: '총자산',
                value: _formatAmount(data.totalValue),
                accent: colors.primary,
              ),
              _MetricTileData(
                label: '수익률',
                value: _formatSignedPercent(data.totalProfitRate),
                accent: _valueColor(context, data.totalProfit),
              ),
              _MetricTileData(
                label: '목표 이탈',
                value: maxTargetGap == null
                    ? '미설정'
                    : '${maxTargetGap.abs().toStringAsFixed(1)}%p',
                accent: maxTargetGap == null
                    ? colors.neutralTextMuted
                    : maxTargetGap.abs() >= 5
                    ? colors.warningOn
                    : colors.positiveOn,
              ),
              _MetricTileData(
                label: '최대 낙폭',
                value: drawdown == null
                    ? '데이터 부족'
                    : '${drawdown.percent.toStringAsFixed(1)}%',
                accent: drawdown == null
                    ? colors.neutralTextMuted
                    : colors.lossOn,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AttentionItemsCard extends StatelessWidget {
  const _AttentionItemsCard({required this.data});

  final _PortfolioAnalysisMvpData data;

  @override
  Widget build(BuildContext context) {
    final items = _buildAttentionItems(context, data);

    return _AnalysisSectionCard(
      title: '주의가 필요한 항목',
      subtitle: '먼저 확인할 위험 신호',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionExplanation(
            text: '상태가 나쁜 지표만 따로 찾지 않아도 되도록 집중도, 낙폭, 목표 이탈, 손익 영향을 한곳에 모았어요.',
          ),
          ...items.map((item) => _AttentionRow(item: item)),
        ],
      ),
    );
  }
}

class _RebalancePreviewCard extends StatelessWidget {
  const _RebalancePreviewCard({required this.data});

  final _PortfolioAnalysisMvpData data;

  @override
  Widget build(BuildContext context) {
    final entries =
        data.assetMetrics
            .where((item) => item.targetRatio != null)
            .toList(growable: false)
          ..sort((a, b) => b.targetGap.abs().compareTo(a.targetGap.abs()));

    return _AnalysisSectionCard(
      title: '조정 제안',
      subtitle: '목표 비중과 비교한 점검 후보',
      child: entries.isEmpty
          ? const _InlineNotice(
              icon: Icons.flag_outlined,
              title: '목표 비중이 아직 없어요',
              body: '포트폴리오 탭에서 목표 비중을 설정하면 축소/확대 후보를 볼 수 있어요.',
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children:
                  entries
                      .map<Widget>((item) {
                        final row = _RebalanceRow(
                          item: item,
                          totalValue: data.totalValue,
                        );
                        return row;
                      })
                      .take(5)
                      .toList()
                    ..insert(
                      0,
                      const _SectionExplanation(
                        text:
                            '목표보다 많이 보유한 자산은 축소 후보, 적게 보유한 자산은 확대 후보로 표시합니다. 실제 거래 판단 전 점검 정보로 봐주세요.',
                      ),
                    ),
            ),
    );
  }
}

class _PerformanceContributionCard extends StatelessWidget {
  const _PerformanceContributionCard({required this.data});

  final _PortfolioAnalysisMvpData data;

  @override
  Widget build(BuildContext context) {
    final entries = [...data.assetMetrics]
      ..sort((a, b) => b.profit.abs().compareTo(a.profit.abs()));
    final totalAbsProfit = entries.fold<double>(
      0,
      (sum, item) => sum + item.profit.abs(),
    );

    return _AnalysisSectionCard(
      title: '성과 기여도',
      subtitle: '손익 금액 기준으로 포트폴리오에 미친 영향',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionExplanation(
            text: '손익 금액이 큰 순서로 정렬해서 어떤 자산이 전체 성과를 가장 많이 움직였는지 보여줍니다.',
          ),
          ...entries
              .take(5)
              .indexed
              .map(
                (entry) => _ContributionRow(
                  rank: entry.$1 + 1,
                  label: entry.$2.label,
                  value: entry.$2.profit,
                  ratio: entry.$2.profitRate,
                  contributionRatio: totalAbsProfit == 0
                      ? 0
                      : (entry.$2.profit.abs() / totalAbsProfit) * 100,
                ),
              ),
        ],
      ),
    );
  }
}

class _AssetChangeCauseCard extends StatelessWidget {
  const _AssetChangeCauseCard({required this.data});

  final _PortfolioAnalysisMvpData data;

  @override
  Widget build(BuildContext context) {
    if (data.snapshots.length < 2) {
      return const _AnalysisSectionCard(
        title: '자산 변화 원인',
        subtitle: '스냅샷 기반 테스트 분석',
        child: _InlineNotice(
          icon: Icons.calendar_month_outlined,
          title: '스냅샷이 2개 이상 필요해요',
          body: '스냅샷이 쌓이면 총자산 변화와 평가손익 변화를 분해해서 보여줄 수 있어요.',
        ),
      );
    }

    final first = data.snapshots.first;
    final last = data.snapshots.last;
    final totalChange = last.totalValuationAmount - first.totalValuationAmount;
    final profitChange = last.profitAmount - first.profitAmount;
    final estimatedCashOrCostChange = totalChange - profitChange;
    return _AnalysisSectionCard(
      title: '자산 변화 원인',
      subtitle: '${first.snapshotDate} ~ ${last.snapshotDate}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionExplanation(
            text: '스냅샷의 총자산 변화에서 평가손익 변화를 뺀 값으로 입출금 또는 원금 변화 영향을 추정합니다.',
          ),
          _CauseRow(
            label: '총자산 변화',
            value: totalChange,
            note: '기간 시작 대비 현재 총자산 차이',
          ),
          _CauseRow(
            label: '평가손익 변화',
            value: profitChange,
            note: '보유 자산 평가손익의 순변화',
          ),
          _CauseRow(
            label: '입출금/원금 변화 추정',
            value: estimatedCashOrCostChange,
            note: '총자산 변화에서 평가손익 변화를 제외한 값',
          ),
        ],
      ),
    );
  }
}

class _PortfolioPerformanceCard extends StatelessWidget {
  const _PortfolioPerformanceCard({required this.data});

  final _PortfolioAnalysisMvpData data;

  @override
  Widget build(BuildContext context) {
    final metrics = data.metrics;
    final period = data.metricsPeriod;
    final cagr = metrics.cagr;
    final volatility = metrics.annualizedVolatility;
    final drawdown = data.drawdown;
    final dates = drawdown?.dates;
    final riskFreeRate = data.riskFreeRate;
    final sharpe = metrics.sharpeRatio(riskFreeRate?.annualRate ?? 0);
    final colors = context.colors;

    return _AnalysisSectionCard(
      title: '수익·위험 요약',
      subtitle: period == null ? null : '${period.from} ~ ${period.to}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionExplanation(text: '전체 포트폴리오의 스냅샷을 기준으로 외부 입출금을 보정합니다.'),
          _MetricGrid(
            maxColumns: 2,
            minTileWidth: math.max(
              170,
              MediaQuery.textScalerOf(context).scale(150),
            ),
            metrics: [
              _MetricTileData(
                label: '복리 수익률 (CAGR)',
                value: cagr == null
                    ? '데이터 부족'
                    : '연 ${_formatSignedPercent(cagr * 100)}',
                caption: cagr == null ? '계산 가능한 수익 기록 1년 이상 필요' : '연평균 복리 수익률',
                accent: cagr == null
                    ? colors.neutralTextMuted
                    : _valueColor(context, cagr),
              ),
              _MetricTileData(
                label: '변동성 (표준편차)',
                value: volatility == null
                    ? '데이터 부족'
                    : '연 ${(volatility * 100).toStringAsFixed(1)}%',
                caption: volatility == null
                    ? '유효한 일별 수익률 $minimumVolatilityObservations개 필요'
                    : '일별 수익률이 흔들린 정도',
                accent: volatility == null
                    ? colors.neutralTextMuted
                    : colors.neutralText,
              ),
              _MetricTileData(
                label: '최대 낙폭 (MDD)',
                value: drawdown == null
                    ? '데이터 부족'
                    : '${drawdown.percent.toStringAsFixed(1)}%',
                caption: drawdown == null
                    ? '비교할 수 있는 스냅샷 2개 필요'
                    : '고점 대비 가장 크게 하락한 비율',
                accent: drawdown == null
                    ? colors.neutralTextMuted
                    : _valueColor(context, drawdown.percent),
              ),
              _MetricTileData(
                label: '샤프 지수 (Sharpe)',
                value: sharpe == null ? '데이터 부족' : sharpe.toStringAsFixed(2),
                caption: sharpe != null
                    ? riskFreeRate == null
                          ? '무위험수익률 0% 임시 적용'
                          : '미국 13주 국채 금리 기준'
                    : metrics.dailyReturnCount < minimumSharpeObservations
                    ? '유효한 일별 수익률 $minimumSharpeObservations개 필요'
                    : '변동성이 0이면 계산할 수 없음',
                accent: sharpe == null
                    ? colors.neutralTextMuted
                    : _valueColor(context, sharpe),
              ),
            ],
          ),
          if (drawdown != null) ...[
            SizedBox(height: context.spacing.md),
            _MddGauge(
              percent: drawdown.percent,
              level: _MddLevel.fromPercent(context, drawdown.percent),
            ),
            if (dates != null) ...[
              SizedBox(height: context.spacing.sm + context.spacing.xs / 4),
              _MddDetailGrid(dates: dates, amount: drawdown.amount),
            ],
          ],
        ],
      ),
    );
  }
}

class _ConcentrationCard extends StatefulWidget {
  const _ConcentrationCard({required this.data});

  final _PortfolioAnalysisMvpData data;

  @override
  State<_ConcentrationCard> createState() => _ConcentrationCardState();
}

class _ConcentrationCardState extends State<_ConcentrationCard> {
  bool _isHoldingDetailsExpanded = false;

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final entries = data.assetMetrics;
    final topOne = entries.isEmpty ? 0.0 : entries.first.ratio;
    final topThree = entries
        .take(3)
        .fold<double>(0, (sum, item) => sum + item.ratio);
    final hhi = entries.fold<double>(
      0,
      (sum, item) => sum + math.pow(item.ratio / 100, 2).toDouble(),
    );
    final hhiScore = (hhi * 10000).round();
    final hhiLevel = _HhiLevel.fromScore(context, hhiScore);
    final holdingMetrics = data.holdingConcentrationMetrics;

    return _AnalysisSectionCard(
      title: '집중도 위험',
      subtitle: 'DOJ/FTC HHI 기준을 포트폴리오에 적용',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionExplanation(
            text:
                '미국 DOJ/FTC 시장집중도 기준을 차용해 포트폴리오 쏠림을 해석합니다. 1,000 이하는 낮음, 1,000~1,800은 중간, 1,800 초과는 높은 집중도로 봅니다.',
          ),
          _HhiGauge(score: hhiScore, level: hhiLevel),
          SizedBox(height: context.spacing.md + context.spacing.xs / 4),
          _MetricGrid(
            metrics: [
              _MetricTileData(
                label: 'HHI 구간',
                value: hhiLevel.label,
                accent: hhiLevel.color,
              ),
              _MetricTileData(
                label: 'HHI',
                value: '$hhiScore',
                accent: hhiLevel.color,
              ),
              _MetricTileData(
                label: '1위 자산',
                value: '${topOne.toStringAsFixed(1)}%',
                accent: topOne >= 50
                    ? context.colors.warningOn
                    : context.colors.primary,
              ),
              _MetricTileData(
                label: '상위 3개',
                value: '${topThree.toStringAsFixed(1)}%',
                accent: topThree >= 70
                    ? context.colors.warningOn
                    : context.colors.primary,
              ),
            ],
          ),
          SizedBox(height: context.spacing.md + context.spacing.xs / 4),
          if (holdingMetrics.isNotEmpty) ...[
            _ExpandableSubsectionHeader(
              title: '자산 내부 홀딩 집중도',
              subtitle: '각 자산 안에서 특정 종목/계좌에 얼마나 몰려 있는지 확인합니다.',
              count: holdingMetrics.length,
              isExpanded: _isHoldingDetailsExpanded,
              onTap: () {
                setState(() {
                  _isHoldingDetailsExpanded = !_isHoldingDetailsExpanded;
                });
              },
            ),
            AnimatedCrossFade(
              firstChild: const SizedBox(width: double.infinity),
              secondChild: Padding(
                padding: EdgeInsets.only(top: context.spacing.sm),
                child: Column(
                  children: holdingMetrics
                      .take(6)
                      .map((metric) => _HoldingConcentrationRow(metric: metric))
                      .toList(),
                ),
              ),
              crossFadeState: _isHoldingDetailsExpanded
                  ? CrossFadeState.showSecond
                  : CrossFadeState.showFirst,
              duration: const Duration(milliseconds: 180),
              firstCurve: Curves.easeOutCubic,
              secondCurve: Curves.easeOutCubic,
              sizeCurve: Curves.easeOutCubic,
            ),
          ],
        ],
      ),
    );
  }
}

class _LoadingCard extends StatelessWidget {
  const _LoadingCard();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 160,
            height: 18,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(context.radius.rSm),
            ),
          ),
          SizedBox(height: context.spacing.md),
          Container(
            height: 92,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(context.radius.rMd),
            ),
          ),
        ],
      ),
    );
  }
}

class _DiagnosisHero extends StatelessWidget {
  const _DiagnosisHero({required this.diagnosis});

  final _PortfolioDiagnosis diagnosis;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(context.spacing.md),
      decoration: BoxDecoration(
        color: diagnosis.background,
        borderRadius: BorderRadius.circular(context.radius.rMd),
        border: Border.all(color: diagnosis.color.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.colors.neutralSurfaceBase,
                  borderRadius: BorderRadius.circular(context.radius.rMd),
                  border: Border.all(
                    color: diagnosis.color.withValues(alpha: 0.18),
                  ),
                ),
                child: Icon(diagnosis.icon, color: diagnosis.color),
              ),
              SizedBox(width: context.spacing.sm),
              MoneyfyBadge(
                label: diagnosis.label,
                size: MoneyfyPillSize.sm,
                variant: MoneyfyPillVariant.outline,
                backgroundColor: context.colors.neutralSurfaceBase,
                borderColor: diagnosis.color.withValues(alpha: 0.24),
                textColor: diagnosis.color,
              ),
            ],
          ),
          SizedBox(height: context.spacing.sm + context.spacing.xs / 4),
          Text(
            diagnosis.message,
            style: context.typography.sectionTitle.copyWith(
              color: context.colors.neutralText,
            ),
          ),
        ],
      ),
    );
  }
}

class _AttentionItem {
  const _AttentionItem({
    required this.icon,
    required this.title,
    required this.body,
    required this.value,
    required this.color,
  });

  final IconData icon;
  final String title;
  final String body;
  final String value;
  final Color color;
}

class _AttentionRow extends StatelessWidget {
  const _AttentionRow({required this.item});

  final _AttentionItem item;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: context.spacing.sm),
      child: AppInnerPanel(
        tone: AppInnerPanelTone.raised,
        padding: EdgeInsets.all(context.spacing.sm + context.spacing.xs / 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: context.colors.neutralSurfaceBase,
                borderRadius: BorderRadius.circular(context.radius.rMd),
                border: Border.all(color: item.color.withValues(alpha: 0.20)),
              ),
              child: Icon(item.icon, color: item.color, size: 22),
            ),
            SizedBox(width: context.spacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    style: context.typography.cardTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  SizedBox(height: context.spacing.xs - context.spacing.xs / 4),
                  Text(
                    item.body,
                    style: context.typography.meta.copyWith(
                      color: context.colors.neutralTextMuted,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: context.spacing.xs + context.spacing.xs / 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 108),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(
                  item.value,
                  textAlign: TextAlign.right,
                  style: context.typography.cardTitle.copyWith(
                    color: item.color,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageCard extends StatelessWidget {
  const _MessageCard({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      child: _InlineNotice(icon: icon, title: title, body: body),
    );
  }
}

class _InlineNotice extends StatelessWidget {
  const _InlineNotice({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 42,
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: context.colors.primaryContainer,
            borderRadius: BorderRadius.circular(context.radius.rMd),
          ),
          child: Icon(icon, color: context.colors.primary),
        ),
        SizedBox(width: context.spacing.sm + context.spacing.xs / 4),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: context.typography.cardTitle),
              SizedBox(height: context.spacing.xs - context.spacing.xs / 4),
              Text(
                body,
                style: context.typography.body.copyWith(
                  color: context.colors.neutralTextMuted,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionExplanation extends StatelessWidget {
  const _SectionExplanation({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: context.spacing.md),
      child: Text(
        text,
        style: context.typography.body.copyWith(
          color: context.colors.neutralTextMuted,
          height: 1.35,
        ),
      ),
    );
  }
}

class _ExpandableSubsectionHeader extends StatelessWidget {
  const _ExpandableSubsectionHeader({
    required this.title,
    required this.subtitle,
    required this.count,
    required this.isExpanded,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final int count;
  final bool isExpanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(context.radius.rMd),
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.all(context.spacing.sm + context.spacing.xs / 4),
        decoration: BoxDecoration(
          color: context.colors.neutralSurfaceRaised,
          borderRadius: BorderRadius.circular(context.radius.rMd),
          border: Border.all(color: context.colors.neutralOutline),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          style: context.typography.cardTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      SizedBox(width: context.spacing.xs),
                      MoneyfyBadge(
                        label: '$count',
                        size: MoneyfyPillSize.sm,
                        variant: MoneyfyPillVariant.outline,
                        backgroundColor: context.colors.neutralSurfaceBase,
                        borderColor: context.colors.neutralOutline,
                        textColor: context.colors.neutralTextMuted,
                      ),
                    ],
                  ),
                  SizedBox(height: context.spacing.xs - context.spacing.xs / 4),
                  Text(
                    subtitle,
                    style: context.typography.meta.copyWith(
                      color: context.colors.neutralTextMuted,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: context.spacing.sm),
            AnimatedRotation(
              turns: isExpanded ? 0.5 : 0,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              child: const Icon(Icons.keyboard_arrow_down_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({
    required this.metrics,
    this.maxColumns = 3,
    this.minTileWidth = 140,
  });

  final List<_MetricTileData> metrics;
  final int maxColumns;
  final double minTileWidth;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final gap = context.spacing.xs + context.spacing.xs / 4;
        final columns = ((constraints.maxWidth + gap) / (minTileWidth + gap))
            .floor()
            .clamp(1, maxColumns);
        final tileWidth =
            (constraints.maxWidth - (gap * (columns - 1))) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: metrics
              .map(
                (metric) => SizedBox(
                  width: tileWidth,
                  child: _MetricTile(data: metric),
                ),
              )
              .toList(),
        );
      },
    );
  }
}

class _HhiGauge extends StatelessWidget {
  const _HhiGauge({required this.score, required this.level});

  final int score;
  final _HhiLevel level;

  @override
  Widget build(BuildContext context) {
    final markerPosition = (score / 10000).clamp(0.0, 1.0);

    return AppInnerPanel(
      tone: AppInnerPanelTone.raised,
      padding: EdgeInsets.all(context.spacing.sm + context.spacing.xs / 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '현재 HHI',
                      style: context.typography.meta.copyWith(
                        color: context.colors.neutralTextMuted,
                      ),
                    ),
                    SizedBox(height: context.spacing.xs / 2),
                    Text(
                      '$score',
                      style: context.typography.pageTitle.copyWith(
                        color: level.color,
                      ),
                    ),
                  ],
                ),
              ),
              MoneyfyBadge(
                label: level.label,
                size: MoneyfyPillSize.sm,
                variant: MoneyfyPillVariant.tonal,
                backgroundColor: level.background,
                borderColor: level.color.withValues(alpha: 0.28),
                textColor: level.color,
              ),
            ],
          ),
          SizedBox(height: context.spacing.sm + context.spacing.xs / 4),
          LayoutBuilder(
            builder: (context, constraints) {
              const markerSize = 16.0;
              const markerRadius = markerSize / 2;
              final trackLeft = markerRadius;
              final trackWidth = math.max(
                0.0,
                constraints.maxWidth - markerSize,
              );
              double gaugeX(double ratio) => trackLeft + (trackWidth * ratio);
              final markerCenter = gaugeX(markerPosition);
              return SizedBox(
                height: 76,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: trackLeft,
                      width: trackWidth,
                      top: 17,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          context.radius.rPill,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 10,
                              child: ColoredBox(
                                color: context.colors.positiveContainer,
                                child: const SizedBox(height: 10),
                              ),
                            ),
                            Expanded(
                              flex: 8,
                              child: ColoredBox(
                                color: context.colors.warningContainer,
                                child: const SizedBox(height: 10),
                              ),
                            ),
                            Expanded(
                              flex: 82,
                              child: ColoredBox(
                                color: context.colors.negativeContainer,
                                child: const SizedBox(height: 10),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      left: gaugeX(0.10) - 1,
                      top: 10,
                      height: 34,
                      child: const _GaugeThresholdLine(),
                    ),
                    Positioned(
                      left: gaugeX(0.18) - 1,
                      top: 10,
                      height: 34,
                      child: const _GaugeThresholdLine(),
                    ),
                    Positioned(
                      left: markerCenter - markerRadius,
                      top: 6,
                      child: Column(
                        children: [
                          Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: level.color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: context.colors.neutralSurfaceBase,
                                width: 3,
                              ),
                            ),
                          ),
                          Container(width: 2, height: 22, color: level.color),
                        ],
                      ),
                    ),
                    _GaugeThresholdLabel(
                      left: gaugeX(0.10),
                      top: 46,
                      width: constraints.maxWidth,
                      label: '1,000',
                    ),
                    _GaugeThresholdLabel(
                      left: gaugeX(0.18),
                      top: 58,
                      width: constraints.maxWidth,
                      label: '1,800',
                    ),
                  ],
                ),
              );
            },
          ),
          Row(
            children: [
              SizedBox(width: context.spacing.xs),
              Expanded(
                flex: 10,
                child: Text(
                  '낮음',
                  style: context.typography.meta.copyWith(
                    color: context.colors.positiveOn,
                    fontWeight: AppFontWeights.bold,
                  ),
                ),
              ),
              Expanded(
                flex: 8,
                child: Text(
                  '중간',
                  textAlign: TextAlign.center,
                  style: context.typography.meta.copyWith(
                    color: context.colors.warningOn,
                    fontWeight: AppFontWeights.bold,
                  ),
                ),
              ),
              Expanded(
                flex: 82,
                child: Text(
                  '높음',
                  textAlign: TextAlign.right,
                  style: context.typography.meta.copyWith(
                    color: context.colors.negativeOn,
                    fontWeight: AppFontWeights.bold,
                  ),
                ),
              ),
              SizedBox(width: context.spacing.xs),
            ],
          ),
        ],
      ),
    );
  }
}

class _MddGauge extends StatelessWidget {
  const _MddGauge({required this.percent, required this.level});

  static const _axisMax = 50;

  final double percent;
  final _MddLevel level;

  @override
  Widget build(BuildContext context) {
    final drawdown = percent.abs();
    final markerPosition = (drawdown / _axisMax).clamp(0.0, 1.0);
    final colors = context.colors;
    final segments = [
      _GaugeSegment(0, _MddLevel.lowLimit, '낮음', colors.positiveOn, 0.66),
      _GaugeSegment(
        _MddLevel.lowLimit,
        _MddLevel.cautionLimit,
        '주의',
        colors.warningOn,
        0.60,
      ),
      _GaugeSegment(
        _MddLevel.cautionLimit,
        _MddLevel.highLimit,
        '높음',
        colors.negativeOn,
        0.52,
      ),
      _GaugeSegment(_MddLevel.highLimit, _axisMax, '심각', colors.negativeOn, 1),
    ];

    return AppInnerPanel(
      tone: AppInnerPanelTone.raised,
      padding: EdgeInsets.all(context.spacing.sm + context.spacing.xs / 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '기간 내 최대 낙폭',
                      style: context.typography.meta.copyWith(
                        color: context.colors.neutralTextMuted,
                      ),
                    ),
                    SizedBox(height: context.spacing.xs / 2),
                    Text(
                      '${percent.toStringAsFixed(1)}%',
                      style: context.typography.pageTitle.copyWith(
                        color: level.color,
                      ),
                    ),
                  ],
                ),
              ),
              MoneyfyBadge(
                label: level.label,
                size: MoneyfyPillSize.sm,
                variant: MoneyfyPillVariant.tonal,
                backgroundColor: level.background,
                borderColor: level.color.withValues(alpha: 0.28),
                textColor: level.color,
              ),
            ],
          ),
          SizedBox(height: context.spacing.sm + context.spacing.xs / 4),
          LayoutBuilder(
            builder: (context, constraints) {
              const markerSize = 16.0;
              const markerRadius = markerSize / 2;
              final trackWidth = math.max(
                0.0,
                constraints.maxWidth - markerSize,
              );
              double gaugeX(int value) =>
                  markerRadius + trackWidth * value / _axisMax;
              final thresholds = segments
                  .skip(1)
                  .map((segment) => segment.start);
              final captionStyle = context.typography.caption.copyWith(
                color: colors.neutralTextMuted,
              );
              final captionHeight =
                  MediaQuery.textScalerOf(
                    context,
                  ).scale(captionStyle.fontSize ?? 12) *
                  (captionStyle.height ?? 1.4);
              final showTicks = trackWidth >= captionHeight * 13;

              return SizedBox(
                height: showTicks ? 46 + captionHeight : 44,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: markerRadius,
                      width: trackWidth,
                      top: 17,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          context.radius.rPill,
                        ),
                        child: SizedBox(
                          height: 10,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final segment in segments)
                                Expanded(
                                  flex: segment.end - segment.start,
                                  child: ColoredBox(
                                    color: segment.color.withValues(
                                      alpha: segment.opacity,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    for (final threshold in thresholds)
                      Positioned(
                        left: gaugeX(threshold) - 1,
                        top: 13,
                        height: 22,
                        width: 2,
                        child: ColoredBox(color: colors.neutralTextMuted),
                      ),
                    Positioned(
                      left: trackWidth * markerPosition,
                      top: 6,
                      child: Column(
                        children: [
                          Container(
                            width: markerSize,
                            height: markerSize,
                            decoration: BoxDecoration(
                              color: level.color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: context.colors.neutralSurfaceBase,
                                width: 3,
                              ),
                            ),
                          ),
                          Container(width: 2, height: 22, color: level.color),
                        ],
                      ),
                    ),
                    if (showTicks) ...[
                      for (final threshold in thresholds)
                        _GaugeThresholdLabel(
                          left: gaugeX(threshold),
                          top: 46,
                          width: constraints.maxWidth,
                          labelWidth: captionHeight * 3,
                          label: '$threshold%',
                        ),
                      Positioned(
                        right: 0,
                        top: 46,
                        child: Text('$_axisMax%+', style: captionStyle),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
          SizedBox(height: context.spacing.xs),
          Wrap(
            spacing: context.spacing.md,
            runSpacing: context.spacing.xs,
            children: [
              for (final segment in segments)
                Text(
                  '${segment.label} ${segment.rangeLabel}',
                  style: context.typography.meta.copyWith(
                    color: colors.neutralText,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MddDetailGrid extends StatelessWidget {
  const _MddDetailGrid({required this.dates, required this.amount});

  final ({String peak, String trough}) dates;
  final double amount;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: double.infinity,
          padding: EdgeInsets.all(context.spacing.sm + context.spacing.xs / 4),
          decoration: BoxDecoration(
            color: context.colors.neutralSurfaceRaised,
            borderRadius: BorderRadius.circular(context.radius.rMd),
            border: Border.all(color: context.colors.neutralOutline),
          ),
          child: Row(
            children: [
              Expanded(
                child: _DateMetricText(label: '고점', value: dates.peak),
              ),
              Container(
                width: 1,
                height: 44,
                margin: EdgeInsets.symmetric(horizontal: context.spacing.sm),
                color: context.colors.neutralOutline,
              ),
              Expanded(
                child: _DateMetricText(label: '저점', value: dates.trough),
              ),
            ],
          ),
        ),
        SizedBox(height: context.spacing.xs + context.spacing.xs / 4),
        _CompactMetricBlock(
          label: '고점 평가액 기준 환산 손실',
          value: _formatSignedAmount(amount),
          color: context.colors.lossOn,
        ),
      ],
    );
  }
}

class _GaugeSegment {
  const _GaugeSegment(
    this.start,
    this.end,
    this.label,
    this.color,
    this.opacity,
  );

  final int start;
  final int end;
  final String label;
  final Color color;
  final double opacity;

  String get rangeLabel => switch (start) {
    0 => '$end% 이하',
    _MddLevel.highLimit => '$start% 초과',
    _ => '$start% 초과–$end% 이하',
  };
}

class _DateMetricText extends StatelessWidget {
  const _DateMetricText({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: context.typography.meta.copyWith(
            color: context.colors.neutralTextMuted,
          ),
        ),
        SizedBox(height: context.spacing.xs - context.spacing.xs / 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            style: context.typography.body.copyWith(
              color: context.colors.neutralText,
              fontWeight: AppFontWeights.bold,
            ),
          ),
        ),
      ],
    );
  }
}

class _GaugeThresholdLine extends StatelessWidget {
  const _GaugeThresholdLine();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 2,
      decoration: BoxDecoration(
        color: context.colors.neutralOutline,
        borderRadius: BorderRadius.circular(context.radius.rPill),
      ),
    );
  }
}

class _GaugeThresholdLabel extends StatelessWidget {
  const _GaugeThresholdLabel({
    required this.left,
    required this.top,
    required this.width,
    required this.label,
    this.labelWidth = 52,
  });

  final double left;
  final double top;
  final double width;
  final String label;
  final double labelWidth;

  @override
  Widget build(BuildContext context) {
    final resolvedLeft = (left - (labelWidth / 2))
        .clamp(0.0, math.max(0.0, width - labelWidth))
        .toDouble();

    return Positioned(
      left: resolvedLeft,
      top: top,
      width: labelWidth,
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: context.typography.caption.copyWith(
          color: context.colors.neutralTextMuted,
        ),
      ),
    );
  }
}

class _HhiLevel {
  const _HhiLevel({
    required this.label,
    required this.color,
    required this.background,
  });

  final String label;
  final Color color;
  final Color background;

  static _HhiLevel fromScore(BuildContext context, int score) {
    if (score <= 1000) {
      return _HhiLevel(
        label: '낮은 집중',
        color: context.colors.positiveOn,
        background: context.colors.neutralSurfaceBase,
      );
    }
    if (score <= 1800) {
      return _HhiLevel(
        label: '중간 집중',
        color: context.colors.warningOn,
        background: context.colors.neutralSurfaceBase,
      );
    }
    return _HhiLevel(
      label: '높은 집중',
      color: context.colors.negativeOn,
      background: context.colors.neutralSurfaceBase,
    );
  }
}

class _MddLevel {
  const _MddLevel({
    required this.label,
    required this.color,
    required this.background,
  });

  final String label;
  final Color color;
  final Color background;

  static const lowLimit = 5;
  static const cautionLimit = 15;
  static const highLimit = 30;

  static _MddLevel fromPercent(BuildContext context, double percent) {
    final drawdown = percent.abs();
    if (drawdown <= lowLimit) {
      return _MddLevel(
        label: '낮은 낙폭',
        color: context.colors.positiveOn,
        background: context.colors.neutralSurfaceBase,
      );
    }
    if (drawdown <= cautionLimit) {
      return _MddLevel(
        label: '주의 구간',
        color: context.colors.warningOn,
        background: context.colors.neutralSurfaceBase,
      );
    }
    if (drawdown <= highLimit) {
      return _MddLevel(
        label: '높은 낙폭',
        color: context.colors.negativeOn,
        background: context.colors.neutralSurfaceBase,
      );
    }
    return _MddLevel(
      label: '심각한 낙폭',
      color: context.colors.negativeOn,
      background: context.colors.neutralSurfaceBase,
    );
  }
}

class _MetricTileData {
  const _MetricTileData({
    required this.label,
    required this.value,
    required this.accent,
    this.caption,
  });

  final String label;
  final String value;
  final Color accent;
  final String? caption;
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({required this.data});

  final _MetricTileData data;

  @override
  Widget build(BuildContext context) {
    return AppMetricTile(
      label: data.label,
      value: data.value,
      caption: data.caption,
      valueColor: data.accent,
      minHeight: 86,
    );
  }
}

class _RebalanceRow extends StatelessWidget {
  const _RebalanceRow({required this.item, required this.totalValue});

  final _AssetMetric item;
  final double totalValue;

  @override
  Widget build(BuildContext context) {
    final gapAmount = totalValue * (item.targetGap / 100);
    final action = item.targetGap.abs() <= 3
        ? '정상 범위'
        : item.targetGap > 0
        ? '축소 후보'
        : '확대 후보';
    final color = item.targetGap.abs() < 1
        ? context.colors.neutralTextMuted
        : item.targetGap > 0
        ? context.colors.warningOn
        : context.colors.primary;
    return _AnalysisRowShell(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _InfoPairRow(
            label: item.label,
            value: action,
            valueColor: color,
            dense: true,
          ),
          SizedBox(height: context.spacing.xs),
          _ProgressLine(gapPercent: item.targetGap, color: color),
          SizedBox(height: context.spacing.xs),
          Text(
            '현재 ${item.ratio.toStringAsFixed(1)}% · 목표 ${item.targetRatio!.toStringAsFixed(1)}% · 차이 ${item.targetGap >= 0 ? '+' : ''}${item.targetGap.toStringAsFixed(1)}%p (${_formatSignedAmount(gapAmount)})',
            style: context.typography.meta.copyWith(
              color: context.colors.neutralTextMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _ContributionRow extends StatelessWidget {
  const _ContributionRow({
    required this.rank,
    required this.label,
    required this.value,
    required this.ratio,
    required this.contributionRatio,
  });

  final int rank;
  final String label;
  final double value;
  final double ratio;
  final double contributionRatio;

  @override
  Widget build(BuildContext context) {
    final color = _valueColor(context, value);
    return Padding(
      padding: EdgeInsets.only(bottom: context.spacing.sm),
      child: AppInnerPanel(
        tone: AppInnerPanelTone.raised,
        padding: EdgeInsets.all(context.spacing.sm + context.spacing.xs / 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.colors.neutralSurfaceBase,
                    borderRadius: BorderRadius.circular(context.radius.rSm),
                    border: Border.all(color: context.colors.neutralOutline),
                  ),
                  child: Text(
                    '$rank',
                    style: context.typography.meta.copyWith(
                      color: context.colors.neutralText,
                      fontWeight: AppFontWeights.bold,
                    ),
                  ),
                ),
                SizedBox(width: context.spacing.sm),
                Expanded(
                  child: Text(
                    label,
                    style: context.typography.body.copyWith(
                      color: context.colors.neutralText,
                      fontWeight: AppFontWeights.bold,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(width: context.spacing.sm),
                Text(
                  _formatSignedAmount(value),
                  style: context.typography.body.copyWith(
                    color: color,
                    fontWeight: AppFontWeights.bold,
                  ),
                ),
              ],
            ),
            SizedBox(height: context.spacing.sm),
            Row(
              children: [
                Expanded(
                  child: _CompactMetricBlock(
                    label: '수익률',
                    value: _formatSignedPercent(ratio),
                    color: color,
                  ),
                ),
                SizedBox(width: context.spacing.xs + context.spacing.xs / 4),
                Expanded(
                  child: _CompactMetricBlock(
                    label: '기여율',
                    value: '${contributionRatio.toStringAsFixed(1)}%',
                    color: color,
                  ),
                ),
              ],
            ),
            SizedBox(height: context.spacing.xs),
            Text(
              value >= 0 ? '전체 손익을 끌어올린 자산입니다.' : '전체 손익을 낮춘 자산입니다.',
              style: context.typography.meta.copyWith(
                color: context.colors.neutralTextMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CauseRow extends StatelessWidget {
  const _CauseRow({
    required this.label,
    required this.value,
    required this.note,
  });

  final String label;
  final double value;
  final String note;

  @override
  Widget build(BuildContext context) {
    final color = _valueColor(context, value);
    return Padding(
      padding: EdgeInsets.only(
        bottom: context.spacing.xs + context.spacing.xs / 4,
      ),
      child: AppInnerPanel(
        tone: AppInnerPanelTone.raised,
        padding: EdgeInsets.all(context.spacing.sm + context.spacing.xs / 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: context.typography.body.copyWith(
                color: context.colors.neutralText,
                fontWeight: AppFontWeights.semibold,
              ),
            ),
            SizedBox(height: context.spacing.xs),
            Text(
              _formatSignedAmount(value),
              style: context.typography.cardTitle.copyWith(color: color),
            ),
            SizedBox(height: context.spacing.xs - context.spacing.xs / 4),
            Text(
              note,
              style: context.typography.meta.copyWith(
                color: context.colors.neutralTextMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HoldingConcentrationRow extends StatelessWidget {
  const _HoldingConcentrationRow({required this.metric});

  final _HoldingConcentrationMetric metric;

  @override
  Widget build(BuildContext context) {
    final level = metric.level(context);
    final topHoldingColor = metric.topHoldingRatio >= 50
        ? context.colors.warningOn
        : context.colors.primary;
    return Padding(
      padding: EdgeInsets.only(bottom: context.spacing.sm),
      child: AppInnerPanel(
        tone: AppInnerPanelTone.raised,
        padding: EdgeInsets.all(context.spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    metric.assetLabel,
                    style: context.typography.body.copyWith(
                      color: context.colors.neutralText,
                      fontWeight: AppFontWeights.bold,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(width: context.spacing.xs + context.spacing.xs / 4),
                MoneyfyBadge(
                  label: level.label,
                  size: MoneyfyPillSize.sm,
                  variant: MoneyfyPillVariant.tonal,
                  backgroundColor: level.background,
                  borderColor: level.color.withValues(alpha: 0.28),
                  textColor: level.color,
                ),
              ],
            ),
            SizedBox(height: context.spacing.sm + context.spacing.xs / 4),
            Row(
              children: [
                Expanded(
                  child: _CompactMetricBlock(
                    label: '내부 HHI',
                    value: '${metric.hhiScore}',
                    color: level.color,
                  ),
                ),
                SizedBox(width: context.spacing.sm),
                Expanded(
                  child: _CompactMetricBlock(
                    label: '1위 비중',
                    value: '${metric.topHoldingRatio.toStringAsFixed(1)}%',
                    color: topHoldingColor,
                  ),
                ),
              ],
            ),
            SizedBox(height: context.spacing.sm),
            Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(
                horizontal: context.spacing.sm,
                vertical: context.spacing.xs + context.spacing.xs / 4,
              ),
              decoration: BoxDecoration(
                color: context.colors.neutralSurfaceBase,
                borderRadius: BorderRadius.circular(context.radius.rMd),
                border: Border.all(color: context.colors.neutralOutline),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '1위 홀딩',
                    style: context.typography.meta.copyWith(
                      color: context.colors.neutralTextMuted,
                    ),
                  ),
                  SizedBox(height: context.spacing.xs / 2),
                  Text(
                    metric.topHoldingLabel,
                    style: context.typography.body.copyWith(
                      color: context.colors.neutralText,
                      fontWeight: AppFontWeights.bold,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            SizedBox(height: context.spacing.xs + context.spacing.xs / 4),
            Text(
              '홀딩 ${metric.holdingCount}개 기준으로 계산',
              style: context.typography.meta.copyWith(
                color: context.colors.neutralTextMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompactMetricBlock extends StatelessWidget {
  const _CompactMetricBlock({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: context.spacing.sm,
        vertical: context.spacing.xs + context.spacing.xs / 4,
      ),
      decoration: BoxDecoration(
        color: context.colors.neutralSurfaceBase,
        borderRadius: BorderRadius.circular(context.radius.rMd),
        border: Border.all(color: context.colors.neutralOutline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: context.typography.meta.copyWith(
              color: context.colors.neutralTextMuted,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          SizedBox(height: context.spacing.xs - context.spacing.xs / 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: context.typography.cardTitle.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _AnalysisRowShell extends StatelessWidget {
  const _AnalysisRowShell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: context.spacing.sm + context.spacing.xs / 4,
        ),
        child: child,
      ),
    );
  }
}

class _InfoPairRow extends StatelessWidget {
  const _InfoPairRow({
    required this.label,
    required this.value,
    this.valueColor,
    this.dense = false,
  });

  final String label;
  final String value;
  final Color? valueColor;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final labelStyle = context.typography.body.copyWith(
      color: context.colors.neutralText,
    );
    final valueStyle = context.typography.body.copyWith(
      color: valueColor ?? context.colors.neutralText,
      fontWeight: AppFontWeights.bold,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 360) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: labelStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              SizedBox(height: context.spacing.xs / 2),
              Text(value, style: valueStyle, maxLines: 2),
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                label,
                style: labelStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            SizedBox(width: context.spacing.xs + context.spacing.xs / 4),
            Flexible(
              child: Text(
                value,
                textAlign: TextAlign.right,
                style: valueStyle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ProgressLine extends StatelessWidget {
  const _ProgressLine({required this.gapPercent, required this.color});

  final double gapPercent;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 14,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final center = constraints.maxWidth / 2;
          final fillWidth = center * (gapPercent.abs() / 20).clamp(0.0, 1.0);
          final fillLeft = gapPercent >= 0 ? center : center - fillWidth;

          return Stack(
            alignment: Alignment.centerLeft,
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: 3,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(context.radius.rPill),
                  child: ColoredBox(
                    color: context.colors.neutralOutline,
                    child: const SizedBox(height: 8),
                  ),
                ),
              ),
              Positioned(
                left: fillLeft,
                top: 3,
                width: fillWidth,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(context.radius.rPill),
                  child: ColoredBox(
                    color: color,
                    child: const SizedBox(height: 8),
                  ),
                ),
              ),
              Positioned(
                left: center - 1,
                top: 0,
                bottom: 0,
                child: Container(
                  width: 2,
                  decoration: BoxDecoration(
                    color: context.colors.neutralText.withValues(alpha: 0.42),
                    borderRadius: BorderRadius.circular(context.radius.rPill),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _PortfolioDiagnosis {
  const _PortfolioDiagnosis({
    required this.label,
    required this.message,
    required this.reason,
    required this.icon,
    required this.color,
    required this.background,
  });

  final String label;
  final String message;
  final String reason;
  final IconData icon;
  final Color color;
  final Color background;

  static _PortfolioDiagnosis fromData(
    BuildContext context,
    _PortfolioAnalysisMvpData data,
  ) {
    final topThreeRatio = _topThreeRatio(data.assetMetrics);
    final hhiScore = _hhiScore(data.assetMetrics);
    final drawdown = data.drawdown;
    final maxTargetGap = _maxTargetGap(data.assetMetrics)?.abs();
    final drawdownAbs = drawdown?.percent.abs() ?? 0;
    final colors = context.colors;

    if (topThreeRatio >= 80 || hhiScore > 2500 || drawdownAbs >= 30) {
      return _PortfolioDiagnosis(
        label: '위험',
        message: '포트폴리오 쏠림이나 낙폭을 먼저 점검해야 해요.',
        reason: '상위 자산 비중, 집중도, 기간 내 최대 낙폭 중 하나 이상이 높은 구간에 있어요.',
        icon: VisualSpec.icon.danger,
        color: colors.negativeOn,
        background: colors.neutralSurfaceRaised,
      );
    }

    if (topThreeRatio >= 70 || hhiScore > 1800 || drawdownAbs >= 15) {
      return _PortfolioDiagnosis(
        label: '주의',
        message: '상위 자산 비중이 높아 변동성에 취약할 수 있어요.',
        reason: '집중도와 낙폭 지표를 함께 보고, 목표 비중과 크게 벗어난 자산이 있는지 확인해 보세요.',
        icon: VisualSpec.icon.warning,
        color: colors.warningOn,
        background: colors.neutralSurfaceRaised,
      );
    }

    if (maxTargetGap != null && maxTargetGap >= 5) {
      return _PortfolioDiagnosis(
        label: '주의',
        message: '목표 비중과 크게 벗어난 자산이 있어요.',
        reason: '전체 위험은 높지 않지만, 목표 대비 초과 또는 부족한 자산을 조정 후보로 점검할 수 있어요.',
        icon: VisualSpec.icon.warning,
        color: colors.warningOn,
        background: colors.neutralSurfaceRaised,
      );
    }

    if (data.totalProfit < 0) {
      return _PortfolioDiagnosis(
        label: '점검',
        message: '손실 자산이 전체 성과를 낮추고 있어요.',
        reason: '집중도 위험은 제한적이지만, 성과 기여도에서 손실 영향이 큰 자산을 확인해 보세요.',
        icon: VisualSpec.icon.info,
        color: colors.primary,
        background: colors.neutralSurfaceRaised,
      );
    }

    return _PortfolioDiagnosis(
      label: '양호',
      message: '큰 위험 신호는 낮은 편이에요.',
      reason: '현재 기준으로 집중도와 낙폭이 과도하지 않습니다. 목표 비중을 설정해두면 조정 후보를 더 정확히 볼 수 있어요.',
      icon: Icons.check_circle_outline_rounded,
      color: colors.positiveOn,
      background: colors.neutralSurfaceRaised,
    );
  }
}

List<_AttentionItem> _buildAttentionItems(
  BuildContext context,
  _PortfolioAnalysisMvpData data,
) {
  final metrics = data.assetMetrics;
  final topOne = metrics.isEmpty ? 0.0 : metrics.first.ratio;
  final topThree = _topThreeRatio(metrics);
  final hhi = _hhiScore(metrics);
  final drawdown = data.drawdown;
  final targetAsset = _largestTargetGapAsset(metrics);
  final maxGap = targetAsset?.targetGap;
  final worstAsset = metrics.isEmpty
      ? null
      : ([...metrics]..sort((a, b) => a.profit.compareTo(b.profit))).first;
  final colors = context.colors;

  final concentrationColor = topThree >= 70 || hhi > 1800
      ? colors.warningOn
      : colors.positiveOn;
  final drawdownColor = drawdown == null
      ? colors.neutralTextMuted
      : drawdown.percent.abs() >= 15
      ? colors.warningOn
      : colors.positiveOn;
  final targetColor = maxGap == null
      ? colors.neutralTextMuted
      : maxGap.abs() >= 5
      ? colors.warningOn
      : colors.positiveOn;
  final performanceColor = worstAsset == null
      ? colors.neutralTextMuted
      : _valueColor(context, worstAsset.profit);

  return [
    _AttentionItem(
      icon: Icons.donut_large_rounded,
      title: '집중도',
      body: topThree >= 70
          ? '상위 자산이 전체 변동을 크게 좌우할 수 있어요.'
          : '상위 자산 쏠림은 과도하지 않은 편이에요.',
      value: '${topThree.toStringAsFixed(1)}%',
      color: concentrationColor,
    ),
    _AttentionItem(
      icon: Icons.show_chart_rounded,
      title: '최대 낙폭',
      body: drawdown == null
          ? '2개 이상의 스냅샷이 쌓이면 낙폭을 계산할 수 있어요.'
          : '전체 스냅샷에서 외부 입출금을 보정한 최대 낙폭이에요.',
      value: drawdown == null
          ? '부족'
          : '${drawdown.percent.toStringAsFixed(1)}%',
      color: drawdownColor,
    ),
    _AttentionItem(
      icon: Icons.flag_outlined,
      title: '목표 비중 이탈',
      body: maxGap == null
          ? '목표 비중을 설정하면 조정 후보를 볼 수 있어요.'
          : '${targetAsset!.label} 비중이 목표보다 ${maxGap.abs().toStringAsFixed(1)}%p ${maxGap >= 0 ? '높아요' : '낮아요'}.',
      value: maxGap == null ? '미설정' : '${maxGap.abs().toStringAsFixed(1)}%p',
      color: targetColor,
    ),
    _AttentionItem(
      icon: Icons.trending_down_rounded,
      title: '성과 영향',
      body: worstAsset == null || worstAsset.profit >= 0
          ? '전체 성과를 크게 낮추는 자산은 아직 뚜렷하지 않아요.'
          : '${worstAsset.label}의 손익 영향이 가장 큽니다.',
      value: worstAsset == null ? '-' : _formatSignedAmount(worstAsset.profit),
      color: performanceColor,
    ),
    _AttentionItem(
      icon: VisualSpec.icon.pieChart,
      title: '상위 1개 비중',
      body: topOne >= 50
          ? '단일 자산 비중이 높아 포트폴리오 체감 변동이 커질 수 있어요.'
          : '단일 자산 비중은 관리 가능한 수준이에요.',
      value: '${topOne.toStringAsFixed(1)}%',
      color: topOne >= 50 ? colors.warningOn : colors.primary,
    ),
  ];
}

double _topThreeRatio(List<_AssetMetric> metrics) {
  return metrics.take(3).fold<double>(0, (sum, item) => sum + item.ratio);
}

int _hhiScore(List<_AssetMetric> metrics) {
  final hhi = metrics.fold<double>(
    0,
    (sum, item) => sum + math.pow(item.ratio / 100, 2).toDouble(),
  );
  return (hhi * 10000).round();
}

double? _maxTargetGap(List<_AssetMetric> metrics) =>
    _largestTargetGapAsset(metrics)?.targetGap;

_AssetMetric? _largestTargetGapAsset(List<_AssetMetric> metrics) {
  final entries = metrics
      .where((item) => item.targetRatio != null)
      .toList(growable: false);
  if (entries.isEmpty) return null;
  entries.sort((a, b) => b.targetGap.abs().compareTo(a.targetGap.abs()));
  return entries.first;
}

Color _valueColor(BuildContext context, double value) {
  if (value > 0) return context.colors.gainOn;
  if (value < 0) return context.colors.lossOn;
  return context.colors.neutralTextMuted;
}

String _formatAmount(double amount) {
  return MoneyfyDisplayCurrencySettings.formatAmountFromKrw(amount);
}

String _formatSignedAmount(double amount) {
  return MoneyfyDisplayCurrencySettings.formatSignedAmountFromKrw(amount);
}

String _formatSignedPercent(double value) {
  final sign = value > 0 ? '+' : '';
  return '$sign${value.toStringAsFixed(1)}%';
}

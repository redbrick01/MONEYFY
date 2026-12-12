import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'package:moneyfy/components/chips/moneyfy_pill.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/features/portfolio/services/market_data_service.dart';
import 'package:moneyfy/features/portfolio/services/snapshot_visibility.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/analysis/services/benchmark_price_service.dart';
import 'package:moneyfy/features/analysis/services/investment_performance/performance_judgment.dart';
import 'package:moneyfy/features/analysis/services/portfolio_drawdown.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/widgets/moneyfy_ui.dart';

class InvestmentPerformancePage extends StatefulWidget {
  const InvestmentPerformancePage({super.key});

  @override
  State<InvestmentPerformancePage> createState() =>
      _InvestmentPerformancePageState();
}

class _InvestmentPerformancePageState extends State<InvestmentPerformancePage> {
  late _PerformanceDateRange _selectedRange;
  late Future<_InvestmentPerformanceReport> _reportFuture;
  _HoldingSortMode _holdingSortMode = _HoldingSortMode.totalDesc;
  _HoldingFilterMode _holdingFilterMode = _HoldingFilterMode.all;

  @override
  void initState() {
    super.initState();
    _selectedRange = _PerformanceDateRange.yearToDate(DateTime.now());
    _reportFuture = _loadInvestmentPerformanceReport(_selectedRange);
  }

  void _selectRange(_PerformanceDateRange range) {
    setState(() {
      _selectedRange = range;
      _reportFuture = _loadInvestmentPerformanceReport(range);
    });
  }

  @override
  Widget build(BuildContext context) {
    return MoneyfyPage(
      title: '투자성과 분석',
      children: [
        FutureBuilder<_InvestmentPerformanceReport>(
          key: ValueKey(_selectedRange.preset),
          future: _reportFuture,
          builder: (context, snapshot) {
            final report =
                snapshot.data ?? const _InvestmentPerformanceReport.empty();
            final viewModel = _InvestmentPerformanceViewModel.fromReport(
              report,
              selectedRange: _selectedRange,
            );
            return Column(
              children: [
                _PerformanceScoreboardHeader(
                  viewModel: viewModel,
                  selectedRange: _selectedRange,
                  onRangeSelected: _selectRange,
                ),
                SizedBox(height: context.spacing.sectionGap),
                _PerformanceAttributionCard(viewModel: viewModel),
                SizedBox(height: context.spacing.sectionGap),
                _PerformanceReconciliationCard(viewModel: viewModel),
                SizedBox(height: context.spacing.sectionGap),
                _MonthlyTrendCard(items: report.monthlyPerformance),
                SizedBox(height: context.spacing.sectionGap),
                _HoldingContributionCard(
                  items: report.holdings,
                  totalPerformanceBasis: report.pureInvestmentPerformance,
                  filterMode: _holdingFilterMode,
                  sortMode: _holdingSortMode,
                  onFilterModeChanged: (mode) {
                    setState(() => _holdingFilterMode = mode);
                  },
                  onSortModeChanged: (mode) {
                    setState(() => _holdingSortMode = mode);
                  },
                ),
                SizedBox(height: context.spacing.sectionGap),
                _DataBasisCard(viewModel: viewModel),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _DateRangeSelector extends StatelessWidget {
  const _DateRangeSelector({
    required this.selectedRange,
    required this.onSelected,
  });

  final _PerformanceDateRange selectedRange;
  final ValueChanged<_PerformanceDateRange> onSelected;

  @override
  Widget build(BuildContext context) {
    final ranges = _PerformanceDateRange.presets(DateTime.now());
    return Wrap(
      spacing: context.spacing.xs,
      runSpacing: context.spacing.xs,
      children: [
        for (final range in ranges)
          _InvestmentChoiceChip(
            label: range.label,
            selected: range.preset == selectedRange.preset,
            onSelected: () => onSelected(range),
          ),
      ],
    );
  }
}

class _PerformanceScoreboardHeader extends StatelessWidget {
  const _PerformanceScoreboardHeader({
    required this.viewModel,
    required this.selectedRange,
    required this.onRangeSelected,
  });

  final _InvestmentPerformanceViewModel viewModel;
  final _PerformanceDateRange selectedRange;
  final ValueChanged<_PerformanceDateRange> onRangeSelected;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      title: '성과 스코어보드',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _DateRangeSelector(
            selectedRange: selectedRange,
            onSelected: onRangeSelected,
          ),
          if (viewModel.report.advancedPerformance.observedDates
              case final dates?) ...[
            SizedBox(height: context.spacing.xs),
            _EvidenceSubtitle('수익률 관측 기간  $dates'),
          ],
          SizedBox(height: context.spacing.md),
          _PerformanceScoreboardGrid(viewModel: viewModel),
        ],
      ),
    );
  }
}

class _PerformanceScoreboardGrid extends StatelessWidget {
  const _PerformanceScoreboardGrid({required this.viewModel});

  final _InvestmentPerformanceViewModel viewModel;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columnCount = constraints.maxWidth < 520 ? 2 : 4;
        final tileHeight = MediaQuery.textScalerOf(context).scale(146) + 12;
        final tiles = [
          _PerformanceScoreboardTile(
            label: '순 투자성과',
            value: viewModel.report.pureInvestmentPerformance == null
                ? _missingOpening
                : _formatSignedCurrency(
                    viewModel.report.pureInvestmentPerformance!,
                  ),
            caption: viewModel.report.missingOpeningReason ?? '입출금과 이체를 제외한 성과',
            numericValue: viewModel.report.pureInvestmentPerformance,
          ),
          _PerformanceScoreboardTile(
            label: '수익률',
            value: viewModel.periodReturn.displayText,
            caption: viewModel.periodReturn.reasonText ?? '입출금 보정 누적수익률',
            numericValue: viewModel.periodReturn.value,
          ),
          _PerformanceScoreboardTile(
            label: '${viewModel.report.advancedPerformance.benchmarkLabel} 대비',
            value: viewModel.excessReturn.displayText,
            caption:
                viewModel.excessReturn.reasonText ??
                '지수 수익률 ${viewModel.benchmarkReturn.displayText}',
            numericValue: viewModel.excessReturn.value,
          ),
          _PerformanceScoreboardTile(
            label: '리스크',
            value: viewModel.riskStatusLabel,
            caption: viewModel.riskCaption,
          ),
        ];
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: tiles.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columnCount,
            crossAxisSpacing: context.spacing.sm,
            mainAxisSpacing: context.spacing.sm,
            mainAxisExtent: tileHeight,
          ),
          itemBuilder: (context, index) => tiles[index],
        );
      },
    );
  }
}

class _PerformanceScoreboardTile extends StatelessWidget {
  const _PerformanceScoreboardTile({
    required this.label,
    required this.value,
    required this.caption,
    this.numericValue,
  });

  final String label;
  final String value;
  final String caption;
  final double? numericValue;

  @override
  Widget build(BuildContext context) {
    final valueColor = numericValue == null
        ? context.colors.neutralTextMuted
        : _valueColor(context, numericValue!);
    return Container(
      padding: EdgeInsets.all(context.spacing.sm),
      decoration: BoxDecoration(
        color: context.colors.neutralSurfaceRaised,
        borderRadius: BorderRadius.circular(context.radius.rMd),
        border: Border.all(
          color: context.colors.neutralOutline.withValues(alpha: 0.72),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.typography.meta.copyWith(
              color: context.colors.neutralTextMuted,
              fontWeight: AppFontWeights.semibold,
            ),
          ),
          SizedBox(height: context.spacing.xs),
          Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.typography.cardTitle.copyWith(color: valueColor),
          ),
          SizedBox(height: context.spacing.xs / 2),
          Text(
            caption,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.typography.caption.copyWith(
              color: context.colors.neutralTextMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _EvidenceSubtitle extends StatelessWidget {
  const _EvidenceSubtitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: context.typography.meta.copyWith(
        color: context.colors.neutralTextMuted,
      ),
    );
  }
}

class _PerformanceAttributionCard extends StatelessWidget {
  const _PerformanceAttributionCard({required this.viewModel});

  final _InvestmentPerformanceViewModel viewModel;

  @override
  Widget build(BuildContext context) {
    final report = viewModel.report;
    final entries = [
      _AttributionData(label: '실현손익', amount: report.realizedProfit),
      if (report.unrealizedProfit != null)
        _AttributionData(label: '미실현손익', amount: report.unrealizedProfit!),
      _AttributionData(label: '배당/이자', amount: report.incomeAmount),
    ];
    final expenseEntries = [
      _AttributionData(label: '수수료', amount: -report.feeAmount),
      _AttributionData(label: '세금', amount: -report.taxAmount),
    ];

    return SectionCard(
      dense: true,
      title: '성과 구성',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _EvidenceSubtitle('순성과를 만든 실현, 평가, 배당/이자, 비용 요인입니다.'),
          SizedBox(height: context.spacing.md),
          if (report.unrealizedProfit == null)
            Text(report.missingOpeningReason ?? _missingOpening)
          else
            _AttributionInterpretation(entries: entries),
          SizedBox(height: context.spacing.md),
          _AttributionComposition(
            entries: entries,
            total: report.pureInvestmentPerformance,
          ),
          SizedBox(height: context.spacing.md),
          _ExpenseImpactLine(entries: expenseEntries),
          SizedBox(height: context.spacing.md),
          _AttributionBasisFootnote(report: report),
        ],
      ),
    );
  }
}

class _AttributionInterpretation extends StatelessWidget {
  const _AttributionInterpretation({required this.entries});

  final List<_AttributionData> entries;

  @override
  Widget build(BuildContext context) {
    final leading = _leadingAttribution(entries);
    final text = leading == null
        ? '이번 기간에는 두드러진 성과 요인이 없습니다.'
        : '${leading.label}이 성과의 가장 큰 비중을 차지합니다.';
    return Text(
      text,
      style: context.typography.meta.copyWith(
        color: context.colors.neutralTextMuted,
        fontWeight: AppFontWeights.semibold,
      ),
    );
  }
}

class _AttributionComposition extends StatelessWidget {
  const _AttributionComposition({required this.entries, required this.total});

  final List<_AttributionData> entries;
  final double? total;

  @override
  Widget build(BuildContext context) {
    final visibleEntries = entries
        .where((entry) => entry.amount.abs() > 0.000001)
        .toList(growable: false);
    if (visibleEntries.isEmpty) {
      return Text(
        '표시할 성과 구성 항목이 아직 없습니다.',
        style: context.typography.meta.copyWith(
          color: context.colors.neutralTextMuted,
        ),
      );
    }

    visibleEntries.sort((a, b) => b.amount.abs().compareTo(a.amount.abs()));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = 0; index < visibleEntries.length; index++) ...[
          _AttributionCompositionRow(item: visibleEntries[index], total: total),
          if (index != visibleEntries.length - 1)
            SizedBox(height: context.spacing.xs),
        ],
        SizedBox(height: context.spacing.sm),
        Divider(height: context.spacing.sm),
        SizedBox(height: context.spacing.sm),
        if (total != null) _AttributionTotalRow(total: total!),
      ],
    );
  }
}

class _AttributionCompositionRow extends StatelessWidget {
  const _AttributionCompositionRow({required this.item, required this.total});

  final _AttributionData item;
  final double? total;

  @override
  Widget build(BuildContext context) {
    final contribution = _formatContribution(item.amount, total);
    final valueColor = item.amount < 0
        ? context.colors.lossOn
        : item.amount > 0
        ? context.colors.gainOn
        : context.colors.neutralText;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: context.spacing.xs,
          height: context.spacing.xs,
          decoration: BoxDecoration(
            color: valueColor,
            borderRadius: BorderRadius.circular(context.radius.rPill),
          ),
        ),
        SizedBox(width: context.spacing.sm),
        Expanded(
          child: Text(
            item.label,
            style: context.typography.meta.copyWith(
              color: context.colors.neutralText,
            ),
          ),
        ),
        SizedBox(width: context.spacing.sm),
        Flexible(
          flex: 0,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(
                  _formatSignedCurrency(item.amount),
                  maxLines: 1,
                  textAlign: TextAlign.right,
                  style: context.typography.meta.copyWith(
                    color: valueColor,
                    fontWeight: AppFontWeights.semibold,
                  ),
                ),
              ),
              if (contribution != null) ...[
                SizedBox(width: context.spacing.xs),
                MoneyfyBadge(
                  label: contribution,
                  size: MoneyfyPillSize.sm,
                  variant: MoneyfyPillVariant.outline,
                  backgroundColor: context.colors.neutralSurfaceOverlay
                      .withValues(alpha: 0.56),
                  borderColor: context.colors.neutralOutline.withValues(
                    alpha: 0.52,
                  ),
                  textColor: context.colors.neutralTextMuted,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _AttributionTotalRow extends StatelessWidget {
  const _AttributionTotalRow({required this.total});

  final double total;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Text('순 투자성과 합계', style: context.typography.cardTitle)),
        SizedBox(width: context.spacing.sm),
        Text(
          _formatSignedCurrency(total),
          textAlign: TextAlign.right,
          style: context.typography.cardTitle.copyWith(
            color: _valueColor(context, total),
            fontWeight: AppFontWeights.semibold,
          ),
        ),
      ],
    );
  }
}

class _ExpenseImpactLine extends StatelessWidget {
  const _ExpenseImpactLine({required this.entries});

  final List<_AttributionData> entries;

  @override
  Widget build(BuildContext context) {
    final visibleEntries = entries
        .where((entry) => entry.amount.abs() > 0.000001)
        .toList(growable: false);
    final total = visibleEntries.fold<double>(
      0,
      (sum, entry) => sum + entry.amount,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Divider(height: context.spacing.md),
        SizedBox(height: context.spacing.xs),
        Row(
          children: [
            Expanded(
              child: Text(
                '비용 영향',
                style: context.typography.meta.copyWith(
                  color: context.colors.neutralTextMuted,
                  fontWeight: AppFontWeights.semibold,
                ),
              ),
            ),
            SizedBox(width: context.spacing.sm),
            Text(
              visibleEntries.isEmpty ? '없음' : _formatSignedCurrency(total),
              textAlign: TextAlign.right,
              style: context.typography.meta.copyWith(
                color: visibleEntries.isEmpty
                    ? context.colors.neutralTextMuted
                    : _valueColor(context, total),
                fontWeight: AppFontWeights.semibold,
              ),
            ),
          ],
        ),
        if (visibleEntries.isNotEmpty) ...[
          SizedBox(height: context.spacing.sm),
          for (var index = 0; index < visibleEntries.length; index++) ...[
            _AttributionCompositionRow(
              item: visibleEntries[index],
              total: total,
            ),
            if (index != visibleEntries.length - 1)
              SizedBox(height: context.spacing.xs),
          ],
        ],
      ],
    );
  }
}

class _AttributionBasisFootnote extends StatelessWidget {
  const _AttributionBasisFootnote({required this.report});

  final _InvestmentPerformanceReport report;

  @override
  Widget build(BuildContext context) {
    final realizedRate = _formatSignedPercent(
      report.pureRealizedPerformanceRate,
    );
    final details = [
      '월별 확정 성과 ${_formatSignedCurrency(report.pureRealizedPerformance)}${realizedRate == null ? '' : ' · $realizedRate'}',
      '매수 원금 ${_formatCurrency(report.buyAmount)}',
      '매도 회수금 ${_formatCurrency(report.sellAmount)}',
    ];
    return Text(
      '계산 기준  ${details.join(' · ')}',
      style: context.typography.caption.copyWith(
        color: context.colors.neutralTextMuted,
      ),
    );
  }
}

class _AttributionData {
  const _AttributionData({required this.label, required this.amount});

  final String label;
  final double amount;
}

_AttributionData? _leadingAttribution(List<_AttributionData> entries) {
  _AttributionData? leading;
  for (final entry in entries) {
    if (entry.amount.abs() <= 0.000001) continue;
    if (leading == null || entry.amount.abs() > leading.amount.abs()) {
      leading = entry;
    }
  }
  return leading;
}

@visibleForTesting
Widget buildPerformanceAttributionForTesting(Map<String, double> amounts) =>
    _AttributionComposition(
      entries: [
        for (final entry in amounts.entries)
          _AttributionData(label: entry.key, amount: entry.value),
      ],
      total: amounts.values.fold<double>(0.0, (sum, amount) => sum + amount),
    );

class _PerformanceReconciliationCard extends StatelessWidget {
  const _PerformanceReconciliationCard({required this.viewModel});

  final _InvestmentPerformanceViewModel viewModel;

  @override
  Widget build(BuildContext context) {
    final report = viewModel.report;
    final reconciliation = viewModel.reconciliation;
    final rows = reconciliation.rows;

    return SectionCard(
      title: '자산 변화 대조',
      footer: Text(
        reconciliation.caption,
        style: context.typography.caption.copyWith(
          color: context.colors.neutralTextMuted,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _EvidenceSubtitle('총자산 변화와 투자성과가 왜 다른지 분리해 봅니다.'),
          SizedBox(height: context.spacing.md),
          for (var index = 0; index < rows.length; index++) ...[
            _MetricRow(
              label: rows[index].label,
              value: rows[index].formattedValue,
              trailing: rows[index].caption,
            ),
            if (index != rows.length - 1) const Divider(height: 20),
          ],
          const Divider(height: 24),
          if (report.boundaryFlow != 0)
            _MetricRow(
              label: '숨김 자산과의 순이동',
              value: _formatSignedCurrency(report.boundaryFlow),
            ),
          _MetricRow(
            label: '외부 입출금 합계',
            value: _formatSignedCurrency(report.externalCashFlowAmount),
          ),
          const Divider(height: 20),
          _MetricRow(
            label: '투자 결제 현금흐름',
            value: _formatSignedCurrency(report.tradeSettlementCashFlowAmount),
          ),
          const Divider(height: 20),
          _MetricRow(
            label: '내부 이동',
            value: _formatCurrency(report.internalCashMovementAmount),
          ),
        ],
      ),
    );
  }
}

class _DataBasisCard extends StatelessWidget {
  const _DataBasisCard({required this.viewModel});

  final _InvestmentPerformanceViewModel viewModel;

  @override
  Widget build(BuildContext context) {
    final report = viewModel.report;
    final items = [
      '기간: ${viewModel.rangeLabel}',
      '현재 숨김 설정을 과거 평가액과 거래에도 적용합니다.',
      if (report.unrealizedProfit == null)
        '기초 평가손익을 확인할 수 없는 종목은 기여도에서 제외했습니다.',
      '입출금 보정 수익률과 매수 원금 대비 수익률은 서로 다른 기준입니다.',
      '월별 확정 성과에는 미실현 평가 변화가 포함되지 않습니다.',
      '수수료와 세금은 종목별로 배분하지 않고 전체 비용으로 표시합니다.',
      '참고 벤치마크는 ${report.advancedPerformance.benchmarkLabel} 단일 기준입니다.',
    ];
    return SectionCard(
      title: '데이터 신뢰도',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _EvidenceSubtitle('계산 기준과 누락 가능성을 확인합니다.'),
          SizedBox(height: context.spacing.md),
          for (var index = 0; index < items.length; index++) ...[
            Text(
              items[index],
              style: context.typography.caption.copyWith(
                color: context.colors.neutralTextMuted,
              ),
            ),
            if (index != items.length - 1) SizedBox(height: context.spacing.xs),
          ],
        ],
      ),
    );
  }
}

class _MonthlyTrendCard extends StatelessWidget {
  const _MonthlyTrendCard({required this.items});

  final List<_MonthlyPerformance> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return SectionCard(
        title: '월별 성과 신호',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _EvidenceSubtitle('성과가 강했던 달과 약했던 달을 확인합니다.'),
            SizedBox(height: context.spacing.md),
            Text(
              '월별로 집계할 확정 성과가 아직 없습니다.',
              style: context.typography.meta.copyWith(
                color: context.colors.neutralTextMuted,
              ),
            ),
          ],
        ),
      );
    }

    final visibleItems = items.take(12).toList(growable: false);
    final chartItems = visibleItems.reversed.toList(growable: false);
    return SectionCard(
      title: '월별 성과 신호',
      headerTrailing: Text(
        '최근 ${visibleItems.length}개월',
        style: context.typography.meta.copyWith(
          color: context.colors.neutralTextMuted,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _EvidenceSubtitle('성과가 강했던 달과 약했던 달을 확인합니다.'),
          SizedBox(height: context.spacing.md),
          Text(
            '미실현 평가 변화는 포함하지 않습니다.',
            style: context.typography.caption.copyWith(
              color: context.colors.neutralTextMuted,
            ),
          ),
          SizedBox(height: context.spacing.md),
          _MonthlyBarStrip(items: chartItems),
          SizedBox(height: context.spacing.md),
          for (var index = 0; index < visibleItems.length; index++) ...[
            _MonthlyTrendRow(item: visibleItems[index]),
            if (index != visibleItems.length - 1) const Divider(height: 24),
          ],
        ],
      ),
    );
  }
}

class _MonthlyBarStrip extends StatelessWidget {
  const _MonthlyBarStrip({required this.items});

  final List<_MonthlyPerformance> items;

  @override
  Widget build(BuildContext context) {
    final maxAbs = items.fold<double>(
      0,
      (maxValue, item) => item.pureRealizedPerformance.abs() > maxValue
          ? item.pureRealizedPerformance.abs()
          : maxValue,
    );
    final extent = maxAbs > 0 ? maxAbs : 1.0;
    return SizedBox(
      height: 88,
      child: BarChart(
        BarChartData(
          minY: items.any((item) => item.pureRealizedPerformance < 0)
              ? -extent
              : 0,
          maxY:
              items.any((item) => item.pureRealizedPerformance > 0) ||
                  maxAbs == 0
              ? extent
              : 0,
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          extraLinesData: ExtraLinesData(
            horizontalLines: [
              HorizontalLine(
                y: 0,
                color: context.colors.neutralOutline,
                strokeWidth: 1,
              ),
            ],
          ),
          titlesData: FlTitlesData(
            leftTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            topTitles: const AxisTitles(),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 20,
                interval: 1,
                getTitlesWidget: (value, meta) {
                  final month = items[value.toInt()].month;
                  return Text(
                    month.length >= 7 ? month.substring(5, 7) : month,
                    style: context.typography.caption,
                  );
                },
              ),
            ),
          ),
          barGroups: [
            for (final (index, item) in items.indexed)
              BarChartGroupData(
                x: index,
                barRods: [
                  BarChartRodData(
                    toY: item.pureRealizedPerformance,
                    width: 12,
                    borderRadius: BorderRadius.circular(3),
                    color: _valueColor(context, item.pureRealizedPerformance),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _MonthlyTrendRow extends StatelessWidget {
  const _MonthlyTrendRow({required this.item});

  final _MonthlyPerformance item;

  @override
  Widget build(BuildContext context) {
    final resultText = _formatSignedCurrency(item.pureRealizedPerformance);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.month, style: context.typography.cardTitle),
              SizedBox(height: context.spacing.xs / 2),
              Text(
                '실현 ${_formatSignedCurrency(item.realizedProfit)} · 수입 ${_formatSignedCurrency(item.incomeAmount)} · 비용 ${_formatSignedCurrency(-item.totalExpenseAmount)}',
                style: context.typography.meta.copyWith(
                  color: context.colors.neutralTextMuted,
                ),
              ),
            ],
          ),
        ),
        SizedBox(width: context.spacing.sm),
        Text(
          resultText,
          textAlign: TextAlign.right,
          style: context.typography.cardTitle.copyWith(
            color: _valueColor(context, item.pureRealizedPerformance),
          ),
        ),
      ],
    );
  }
}

class _HoldingContributionCard extends StatelessWidget {
  const _HoldingContributionCard({
    required this.items,
    required this.totalPerformanceBasis,
    required this.filterMode,
    required this.sortMode,
    required this.onFilterModeChanged,
    required this.onSortModeChanged,
  });

  final List<_HoldingPerformance> items;
  final double? totalPerformanceBasis;
  final _HoldingFilterMode filterMode;
  final _HoldingSortMode sortMode;
  final ValueChanged<_HoldingFilterMode> onFilterModeChanged;
  final ValueChanged<_HoldingSortMode> onSortModeChanged;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return SectionCard(
        title: '종목별 성과 영향',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _EvidenceSubtitle('상위와 하위 기여 종목을 기준으로 판단 근거를 확인합니다.'),
            SizedBox(height: context.spacing.md),
            Text(
              totalPerformanceBasis == null
                  ? _missingOpening
                  : '분석할 투자 거래가 아직 없습니다.',
              style: context.typography.meta.copyWith(
                color: context.colors.neutralTextMuted,
              ),
            ),
          ],
        ),
      );
    }

    final filteredItems = _filterHoldingPerformance(items, filterMode);
    final sortedItems = _sortHoldingPerformance(filteredItems, sortMode);

    return SectionCard(
      title: '종목별 성과 영향',
      headerTrailing: DropdownButtonHideUnderline(
        child: DropdownButton<_HoldingSortMode>(
          value: sortMode,
          isDense: true,
          items: [
            for (final mode in _HoldingSortMode.values)
              DropdownMenuItem(value: mode, child: Text(mode.label)),
          ],
          onChanged: (mode) {
            if (mode != null) onSortModeChanged(mode);
          },
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _EvidenceSubtitle('상위와 하위 기여 종목을 기준으로 판단 근거를 확인합니다.'),
          SizedBox(height: context.spacing.md),
          Text(
            '수수료와 세금은 전체 비용으로 표시되며 종목별로 배분하지 않습니다.',
            style: context.typography.caption.copyWith(
              color: context.colors.neutralTextMuted,
            ),
          ),
          SizedBox(height: context.spacing.sm),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (
                  var index = 0;
                  index < _HoldingFilterMode.values.length;
                  index++
                ) ...[
                  _InvestmentChoiceChip(
                    label: _HoldingFilterMode.values[index].label,
                    selected: _HoldingFilterMode.values[index] == filterMode,
                    onSelected: () =>
                        onFilterModeChanged(_HoldingFilterMode.values[index]),
                  ),
                  if (index != _HoldingFilterMode.values.length - 1)
                    SizedBox(width: context.spacing.xs),
                ],
              ],
            ),
          ),
          SizedBox(height: context.spacing.md),
          if (sortedItems.isEmpty)
            Text(
              _emptyHoldingFilterText(filterMode),
              style: context.typography.meta.copyWith(
                color: context.colors.neutralTextMuted,
              ),
            )
          else
            for (var index = 0; index < sortedItems.length; index++) ...[
              _HoldingContributionRow(
                item: sortedItems[index],
                totalPerformanceBasis: totalPerformanceBasis,
              ),
              if (index != sortedItems.length - 1) const Divider(height: 24),
            ],
        ],
      ),
    );
  }
}

class _HoldingContributionRow extends StatelessWidget {
  const _HoldingContributionRow({
    required this.item,
    required this.totalPerformanceBasis,
  });

  final _HoldingPerformance item;
  final double? totalPerformanceBasis;

  @override
  Widget build(BuildContext context) {
    final resultText = _formatSignedCurrency(item.totalPerformance);
    final contributionText = _formatContribution(
      item.totalPerformance,
      totalPerformanceBasis,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.name, style: context.typography.cardTitle),
              SizedBox(height: context.spacing.xs / 2),
              Text(
                [
                  item.assetName,
                  if (item.symbol.trim().isNotEmpty) item.symbol,
                  item.currencyCode,
                ].join(' · '),
                style: context.typography.meta.copyWith(
                  color: context.colors.neutralTextMuted,
                ),
              ),
              SizedBox(height: context.spacing.xs),
              Wrap(
                spacing: context.spacing.xs,
                runSpacing: context.spacing.xs,
                children: [
                  _MetricPill(label: '실현', value: item.realizedProfit),
                  _MetricPill(label: '미실현', value: item.unrealizedProfit),
                  _MetricPill(label: '수입', value: item.incomeAmount),
                ],
              ),
            ],
          ),
        ),
        SizedBox(width: context.spacing.sm),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: context.spacing.xxxl * 1.4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(
                  resultText,
                  textAlign: TextAlign.right,
                  style: context.typography.cardTitle.copyWith(
                    color: _valueColor(context, item.totalPerformance),
                  ),
                ),
              ),
              if (contributionText != null) ...[
                SizedBox(height: context.spacing.xs / 2),
                Text(
                  '전체 대비 $contributionText',
                  textAlign: TextAlign.right,
                  style: context.typography.caption.copyWith(
                    color: context.colors.neutralTextMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _MetricPill extends StatelessWidget {
  const _MetricPill({required this.label, required this.value});

  final String label;
  final double value;

  @override
  Widget build(BuildContext context) {
    return MoneyfyBadge(
      label: '$label ${_formatSignedCurrency(value)}',
      size: MoneyfyPillSize.sm,
      backgroundColor: context.colors.neutralSurfaceOverlay.withValues(
        alpha: 0.56,
      ),
      textColor: _valueColor(context, value),
    );
  }
}

class _InvestmentChoiceChip extends StatelessWidget {
  const _InvestmentChoiceChip({
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final style = MoneyfyPillStyle.resolve(
      context,
      size: MoneyfyPillSize.lg,
      tone: selected ? MoneyfyPillTone.primary : MoneyfyPillTone.neutral,
      variant: selected
          ? MoneyfyPillVariant.selected
          : MoneyfyPillVariant.outline,
    );

    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onSelected(),
      showCheckmark: false,
      backgroundColor: style.background,
      selectedColor: style.background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(style.radius),
      ),
      side: BorderSide(color: style.border, width: style.borderWidth),
      padding: style.padding,
      labelPadding: EdgeInsets.zero,
      labelStyle: style.textStyle.copyWith(
        fontWeight: selected ? AppFontWeights.semibold : AppFontWeights.regular,
      ),
    );
  }
}

class _MetricRow extends StatelessWidget {
  const _MetricRow({required this.label, required this.value, this.trailing});

  final String label;
  final String value;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [Text(label, style: theme.textTheme.titleMedium)],
          ),
        ),
        SizedBox(width: context.spacing.sm),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              value,
              textAlign: TextAlign.right,
              style: theme.textTheme.titleMedium?.copyWith(
                color: _valueTextColor(context, value),
                fontWeight: AppFontWeights.semibold,
              ),
            ),
            if (trailing != null) ...[
              SizedBox(height: context.spacing.xs / 2),
              Text(
                trailing!,
                textAlign: TextAlign.right,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _valueTextColor(
                    context,
                    trailing!,
                    defaultColor: context.colors.neutralTextMuted,
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

Future<double?> loadMonthInvestmentPerformance(
  AppDatabase db,
  DateTime today,
  List<AssetItem> assets, {
  Future<double?> Function(HoldingItem, DateTime)? historicalClose,
}) async {
  final report = await _loadInvestmentPerformanceReport(
    _PerformanceDateRange.monthToDate(today),
    database: db,
    loadedAssets: assets,
    includeBenchmarks: false,
    historicalClose: historicalClose,
  );
  return report.pureInvestmentPerformance;
}

Future<_InvestmentPerformanceReport> _loadInvestmentPerformanceReport(
  _PerformanceDateRange range, {
  bool includeBenchmarks = true,
  AppDatabase? database,
  List<AssetItem>? loadedAssets,
  Future<double?> Function(HoldingItem, DateTime)? historicalClose,
}) async {
  final db = database ?? AppDatabase.instance;
  final assets = loadedAssets ?? await db.fetchAssets(includeClosed: true);
  final ledgerPerformanceByHoldingId = await db
      .fetchLedgerHoldingPerformanceByHoldingId(from: range.from, to: range.to);
  final ledgerPortfolioPerformanceByCurrency = await db
      .fetchLedgerPortfolioPerformanceByCurrency(
        from: range.from,
        to: range.to,
      );
  final ledgerMonthlyPerformanceByCurrency = await db
      .fetchLedgerMonthlyPerformanceByCurrency(from: range.from, to: range.to);
  final usdKrwRate = await db.fetchLatestExchangeRate() ?? 1.0;
  final snapshots = includeBenchmarks
      ? await loadInvestmentPeriodSnapshots(
          db,
          from: range.from,
          to: range.to == null ? null : _dateKey(range.to!),
          assets: assets,
        )
      : const <DailyPortfolioSnapshot>[];
  final boundaryFlows = includeBenchmarks && _hasHiddenAssets(assets)
      ? await db.fetchVisibilityBoundaryFlows(from: range.from, to: range.to)
      : const <String, double>{};

  final holdings = assets
      .where(
        (asset) =>
            (asset.isClosed || !asset.isHidden) && asset.assetType != '현금',
      )
      .expand((asset) => asset.holdings)
      .where(
        (holding) =>
            !holding.isHidden &&
            holding.assetType != '현금' &&
            (holding.id == null || holding.id! >= 0 || !holding.isCashLike) &&
            ((holding.id != null &&
                    ledgerPerformanceByHoldingId.containsKey(holding.id)) ||
                !holding.isClosedInvestmentPosition),
      )
      .toList(growable: false);

  final from = range.from;
  final baselineDate = from == null
      ? null
      : _dateKey(DateTime(from.year, from.month, from.day - 1));
  final openingProfits = await _fetchBaselineUnrealizedProfitByHoldingId(
    db,
    baselineDate,
    holdings,
  );
  final items = <_HoldingPerformance>[];
  final missingNames = <String>[];
  Map<int, LedgerHoldingPerformanceRecord>? openingLedger;
  DailyPortfolioSnapshot? baselineSnapshot;
  var checkedBaseline = false;
  for (final holding in holdings) {
    final ledger = ledgerPerformanceByHoldingId[holding.id];
    final startedEmpty =
        ledger != null &&
        (holding.quantity - ledger.quantity).abs() <=
            holding.quantity.abs() * 1e-12;
    var openingProfit = range.from == null
        ? 0.0
        : openingProfits[holding.id] ?? (startedEmpty ? 0.0 : null);
    if (openingProfit == null && baselineDate != null) {
      if (!checkedBaseline) {
        baselineSnapshot = await db.fetchPortfolioSnapshotByDate(baselineDate);
        checkedBaseline = true;
      }
      if (baselineSnapshot != null) {
        final day = DateTime.parse('${baselineDate}T00:00:00Z');
        openingLedger ??= await db.fetchLedgerHoldingPerformanceByHoldingId(
          to: day,
        );
        final position = openingLedger[holding.id];
        final quantity = holding.quantity - (ledger?.quantity ?? 0);
        final fx = holding.currencyCode == 'USD'
            ? baselineSnapshot.exchangeRate
            : 1.0;
        if (position != null &&
            quantity > 0 &&
            position.remainingCost > 0 &&
            fx.isFinite &&
            fx > 0 &&
            (position.quantity - quantity).abs() <= quantity * 1e-10) {
          final price = await (historicalClose ?? _historicalClose)(
            holding,
            day,
          );
          if (price != null && price.isFinite && price > 0) {
            openingProfit =
                position.quantity * price * fx - position.remainingCost;
          }
        }
      }
    }
    if (openingProfit == null) {
      missingNames.add(holding.name);
      continue;
    }
    items.add(
      _analyzeHoldingPerformance(
        holding,
        ledger,
        baselineUnrealizedProfit: openingProfit,
      ),
    );
  }
  items.sort((a, b) => b.totalPerformance.compareTo(a.totalPerformance));

  String? missingReason;
  if (missingNames.isNotEmpty && baselineDate != null) {
    final date = baselineDate.replaceAll('-', '.');
    final additional = missingNames.length - 1;
    final names = additional == 0
        ? missingNames.first
        : '${missingNames.first} 외 $additional개';
    missingReason = baselineSnapshot == null
        ? '$date 기초 스냅샷 없음'
        : '$date $names 기초 평가 확인 불가';
  }
  return _InvestmentPerformanceReport(
    missingOpeningReason: missingReason,
    holdings: items,
    monthlyPerformance: _mergeMonthlyPerformanceAsKrw(
      ledgerMonthlyPerformanceByCurrency,
      usdKrwRate,
    ),
    realizedProfit: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.realizedPnl,
    ),
    unrealizedProfit: missingNames.isNotEmpty
        ? null
        : items.fold<double>(0, (sum, item) => sum + item.unrealizedProfit),
    incomeAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.incomeAmount,
    ),
    feeAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.feeAmount,
    ),
    taxAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.taxAmount,
    ),
    externalCashFlowAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.externalCashFlowAmount,
    ),
    externalDepositAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.externalDepositAmount,
    ),
    externalWithdrawalAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.externalWithdrawalAmount,
    ),
    tradeSettlementCashFlowAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.tradeSettlementCashFlowAmount,
    ),
    internalCashMovementAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.internalCashMovementAmount,
    ),
    buyAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.buyAmount,
    ),
    sellAmount: _sumLedgerPortfolioFieldAsKrw(
      ledgerPortfolioPerformanceByCurrency,
      usdKrwRate,
      (record) => record.sellAmount,
    ),
    advancedPerformance: includeBenchmarks
        ? await _loadAdvancedPerformanceReport(db, snapshots, boundaryFlows)
        : const _AdvancedPerformanceReport.empty(),
    startSnapshot: snapshots.firstOrNull,
    endSnapshot: snapshots.lastOrNull,
    boundaryFlow: boundaryFlows.values.fold<double>(
      0,
      (sum, flow) => sum + flow,
    ),
  );
}

Future<List<DailyPortfolioSnapshot>> loadInvestmentPeriodSnapshots(
  AppDatabase db, {
  DateTime? from,
  String? to,
  List<AssetItem>? assets,
}) async {
  final snapshots = await db.fetchAllPortfolioSnapshots(
    from: from == null
        ? null
        : _dateKey(DateTime(from.year, from.month, from.day - 1)),
    to: to,
  );
  final currentAssets = assets ?? await db.fetchAssets(includeClosed: true);
  if (!_hasHiddenAssets(currentAssets)) return snapshots;
  final visibility = SnapshotVisibility(currentAssets);
  final result = <DailyPortfolioSnapshot>[];
  // Keep date and ID lists within SQLite's bound-parameter limit.
  for (var offset = 0; offset < snapshots.length; offset += 400) {
    final batch = snapshots.skip(offset).take(400);
    final dates = batch.map((s) => s.snapshotDate).toList();
    final (items, holdings, cash) = await (
      db.fetchPortfolioSnapshotItemsByDates(dates),
      db.fetchPortfolioSnapshotHoldingItemsByDates(dates),
      db.fetchPortfolioSnapshotCashAccountsByDates(dates),
    ).wait;
    final groups = _bySnapshot(items, (row) => row.snapshotId);
    final positions = _bySnapshot(holdings, (row) => row.snapshotId);
    final accounts = _bySnapshot(cash, (row) => row.snapshotId);
    for (final snapshot in batch) {
      final rows = groups[snapshot.id];
      if (rows == null) continue;
      final displayed = visibility.buildItems(
        snapshot: snapshot,
        items: rows,
        holdings: positions[snapshot.id] ?? const [],
        cashAccounts: accounts[snapshot.id] ?? const [],
      );
      if (displayed.any((item) => !item.hasVisibleTotal)) continue;
      final purchase = displayed.fold<double>(
        0,
        (v, item) => v + item.totalPurchaseAmount,
      );
      final value = displayed.fold<double>(
        0,
        (v, item) => v + item.totalValuationAmount,
      );
      result.add(
        snapshot.copyWith(
          totalPurchaseAmount: purchase,
          totalValuationAmount: value,
          profitAmount: value - purchase,
          profitRate: purchase == 0 ? 0 : (value - purchase) / purchase * 100,
        ),
      );
    }
  }
  return result;
}

bool _hasHiddenAssets(List<AssetItem> assets) => assets.any(
  (asset) =>
      !asset.isClosed &&
      (asset.isHidden || asset.holdings.any((holding) => holding.isHidden)),
);

Map<int, List<T>> _bySnapshot<T>(List<T> rows, int Function(T) id) {
  final grouped = <int, List<T>>{};
  for (final row in rows) {
    (grouped[id(row)] ??= []).add(row);
  }
  return grouped;
}

Future<_AdvancedPerformanceReport> _loadAdvancedPerformanceReport(
  AppDatabase db,
  List<DailyPortfolioSnapshot> snapshots,
  Map<String, double> boundaryFlows,
) async {
  final flows = snapshots.length < 2
      ? <String, double>{}
      : await db.fetchExternalCashFlowKrwByDate(
          from: snapshots.first.snapshotDate,
          to: snapshots.last.snapshotDate,
          visibleOnly: true,
        );
  for (final entry in boundaryFlows.entries) {
    flows[entry.key] = (flows[entry.key] ?? 0) + entry.value;
  }
  final metrics = calculatePortfolioPerformanceMetrics(snapshots, flows);
  final drawdown = metrics.drawdown;
  final benchmarkComparison = metrics.periodReturn == null
      ? null
      : await BenchmarkPriceService.instance.compareObservedPeriod(
          benchmarkCode: _defaultBenchmarkCode,
          from: snapshots.first.snapshotDate,
          to: snapshots.last.snapshotDate,
          portfolioReturn: metrics.periodReturn!,
        );
  return _AdvancedPerformanceReport(
    benchmarkCode: _defaultBenchmarkCode,
    benchmarkLabel: _defaultBenchmarkLabel,
    observedDates: snapshots.length < 2
        ? null
        : '${snapshots.first.snapshotDate} ~ ${snapshots.last.snapshotDate}',
    periodReturn: metrics.periodReturn,
    benchmarkReturn: benchmarkComparison?.benchmarkPeriodReturn,
    excessReturn: benchmarkComparison?.excessReturn,
    dailyReturnCount: metrics.dailyReturnCount,
    annualizedVolatility: metrics.annualizedVolatility,
    maxDrawdown: drawdown == null ? null : drawdown.percent / 100,
  );
}

_HoldingPerformance _analyzeHoldingPerformance(
  HoldingItem holding,
  LedgerHoldingPerformanceRecord? ledgerPerformance, {
  required double baselineUnrealizedProfit,
}) {
  final realizedProfit = _toKrw(
    ledgerPerformance?.realizedPnl ?? 0,
    holding.currencyCode,
    holding.exchangeRate,
  );
  final incomeAmount = _toKrw(
    ledgerPerformance?.incomeAmount ?? 0,
    holding.currencyCode,
    holding.exchangeRate,
  );
  final buyAmount = _toKrw(
    ledgerPerformance?.buyAmount ?? 0,
    holding.currencyCode,
    holding.exchangeRate,
  );
  final sellAmount = _toKrw(
    ledgerPerformance?.sellAmount ?? 0,
    holding.currencyCode,
    holding.exchangeRate,
  );
  final unrealizedProfit = calculatePeriodUnrealizedProfit(
    currentUnrealizedProfit: holding.profitAmount,
    baselineUnrealizedProfit: baselineUnrealizedProfit,
  );

  return _HoldingPerformance(
    assetName: holding.assetTitle ?? '-',
    name: holding.name,
    symbol: holding.symbol,
    currencyCode: holding.currencyCode,
    realizedProfit: realizedProfit,
    unrealizedProfit: unrealizedProfit,
    incomeAmount: incomeAmount,
    buyAmount: buyAmount,
    sellAmount: sellAmount,
  );
}

Future<double?> _historicalClose(HoldingItem holding, DateTime day) async {
  try {
    final closes = await MarketDataService.instance.fetchDailyCloses(
      holding,
      from: day,
      through: day,
    );
    return closes.where((close) => close.date == day).singleOrNull?.price;
  } on Exception {
    return null;
  } on StateError {
    return null;
  }
}

Future<Map<int, double>> _fetchBaselineUnrealizedProfitByHoldingId(
  AppDatabase db,
  String? baselineDate,
  List<HoldingItem> holdings,
) async {
  if (baselineDate == null) return const {};
  final rows = await db.fetchPortfolioSnapshotHoldingItemsByDates([
    baselineDate,
  ]);
  final idsByClient = {
    for (final h in holdings)
      if (h.clientId?.isNotEmpty == true) h.clientId!: h.id,
  };
  final result = <int, double>{};
  for (final row in rows) {
    final holdingId = row.holdingClientId?.isNotEmpty == true
        ? idsByClient[row.holdingClientId]
        : row.holdingId;
    if (holdingId == null) continue;
    result[holdingId] = (result[holdingId] ?? 0) + row.profitAmount;
  }
  return result;
}

@visibleForTesting
double calculatePeriodUnrealizedProfit({
  required double currentUnrealizedProfit,
  required double baselineUnrealizedProfit,
}) {
  return currentUnrealizedProfit - baselineUnrealizedProfit;
}

@visibleForTesting
double? calculatePerformanceRate(double performanceAmount, double basisAmount) {
  if (basisAmount.abs() < 0.000001) return null;
  return performanceAmount / basisAmount * 100;
}

String _dateKey(DateTime date) {
  final normalized = DateUtils.dateOnly(date);
  final year = normalized.year.toString().padLeft(4, '0');
  final month = normalized.month.toString().padLeft(2, '0');
  final day = normalized.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

class _InvestmentPerformanceReport {
  const _InvestmentPerformanceReport({
    required this.missingOpeningReason,
    required this.holdings,
    required this.monthlyPerformance,
    required this.advancedPerformance,
    required this.realizedProfit,
    required this.unrealizedProfit,
    required this.incomeAmount,
    required this.feeAmount,
    required this.taxAmount,
    required this.externalCashFlowAmount,
    required this.externalDepositAmount,
    required this.externalWithdrawalAmount,
    required this.tradeSettlementCashFlowAmount,
    required this.internalCashMovementAmount,
    required this.buyAmount,
    required this.sellAmount,
    required this.boundaryFlow,
    required this.startSnapshot,
    required this.endSnapshot,
  });

  const _InvestmentPerformanceReport.empty()
    : missingOpeningReason = null,
      holdings = const [],
      monthlyPerformance = const [],
      advancedPerformance = const _AdvancedPerformanceReport.empty(),
      realizedProfit = 0,
      unrealizedProfit = null,
      incomeAmount = 0,
      feeAmount = 0,
      taxAmount = 0,
      externalCashFlowAmount = 0,
      externalDepositAmount = 0,
      externalWithdrawalAmount = 0,
      tradeSettlementCashFlowAmount = 0,
      internalCashMovementAmount = 0,
      buyAmount = 0,
      sellAmount = 0,
      boundaryFlow = 0,
      startSnapshot = null,
      endSnapshot = null;

  final String? missingOpeningReason;
  final List<_HoldingPerformance> holdings;
  final List<_MonthlyPerformance> monthlyPerformance;
  final _AdvancedPerformanceReport advancedPerformance;
  final double realizedProfit;
  final double? unrealizedProfit;
  final double incomeAmount;
  final double feeAmount;
  final double taxAmount;
  final double externalCashFlowAmount;
  final double externalDepositAmount;
  final double externalWithdrawalAmount;
  final double tradeSettlementCashFlowAmount;
  final double internalCashMovementAmount;
  final double buyAmount;
  final double sellAmount;
  final double boundaryFlow;
  final DailyPortfolioSnapshot? startSnapshot;
  final DailyPortfolioSnapshot? endSnapshot;

  double get pureRealizedPerformance =>
      realizedProfit + incomeAmount - feeAmount - taxAmount;

  double? get pureInvestmentPerformance => unrealizedProfit == null
      ? null
      : pureRealizedPerformance + unrealizedProfit!;

  double? get pureRealizedPerformanceRate =>
      calculatePerformanceRate(pureRealizedPerformance, buyAmount);

  double get totalExpenseAmount => feeAmount + taxAmount;

  List<_HoldingPerformance> get realizedRankings {
    final items = holdings
        .where((item) => item.realizedProfit.abs() > 0.000001)
        .toList(growable: false);
    return items..sort((a, b) => b.realizedProfit.compareTo(a.realizedProfit));
  }
}

class _AdvancedPerformanceReport {
  const _AdvancedPerformanceReport({
    required this.observedDates,
    required this.benchmarkCode,
    required this.benchmarkLabel,
    required this.periodReturn,
    required this.benchmarkReturn,
    required this.excessReturn,
    required this.dailyReturnCount,
    required this.annualizedVolatility,
    required this.maxDrawdown,
  });

  const _AdvancedPerformanceReport.empty()
    : observedDates = null,
      benchmarkCode = _defaultBenchmarkCode,
      benchmarkLabel = _defaultBenchmarkLabel,
      periodReturn = null,
      benchmarkReturn = null,
      excessReturn = null,
      dailyReturnCount = 0,
      annualizedVolatility = null,
      maxDrawdown = null;

  final String? observedDates;
  final String benchmarkCode;
  final String benchmarkLabel;
  final double? periodReturn;
  final double? benchmarkReturn;
  final double? excessReturn;
  final int dailyReturnCount;
  final double? annualizedVolatility;
  final double? maxDrawdown;
}

class _MonthlyPerformance {
  const _MonthlyPerformance({
    required this.month,
    required this.realizedProfit,
    required this.incomeAmount,
    required this.feeAmount,
    required this.taxAmount,
  });

  final String month;
  final double realizedProfit;
  final double incomeAmount;
  final double feeAmount;
  final double taxAmount;

  double get pureRealizedPerformance =>
      realizedProfit + incomeAmount - feeAmount - taxAmount;

  double get totalExpenseAmount => feeAmount + taxAmount;
}

class _HoldingPerformance {
  const _HoldingPerformance({
    required this.assetName,
    required this.name,
    required this.symbol,
    required this.currencyCode,
    required this.realizedProfit,
    required this.unrealizedProfit,
    required this.incomeAmount,
    required this.buyAmount,
    required this.sellAmount,
  });

  final String assetName;
  final String name;
  final String symbol;
  final String currencyCode;
  final double realizedProfit;
  final double unrealizedProfit;
  final double incomeAmount;
  final double buyAmount;
  final double sellAmount;

  double get totalPerformance =>
      realizedProfit + unrealizedProfit + incomeAmount;
}

enum _PerformanceDatePreset {
  monthToDate,
  oneMonth,
  threeMonths,
  sixMonths,
  year,
  all,
}

class _PerformanceDateRange {
  const _PerformanceDateRange({
    required this.preset,
    required this.label,
    required this.from,
    required this.to,
  });

  factory _PerformanceDateRange.monthToDate(DateTime date) =>
      _PerformanceDateRange(
        preset: _PerformanceDatePreset.monthToDate,
        label: '이번 달',
        from: DateTime(date.year, date.month),
        to: DateUtils.dateOnly(date),
      );

  factory _PerformanceDateRange.yearToDate(DateTime today) {
    final normalizedToday = DateUtils.dateOnly(today);
    return _PerformanceDateRange(
      preset: _PerformanceDatePreset.year,
      label: '올해',
      from: DateTime(normalizedToday.year),
      to: normalizedToday,
    );
  }

  final _PerformanceDatePreset preset;
  final String label;
  final DateTime? from;
  final DateTime? to;

  static List<_PerformanceDateRange> presets(DateTime today) {
    final normalizedToday = DateUtils.dateOnly(today);
    return [
      _PerformanceDateRange.monthToDate(today),
      _monthsBack(
        preset: _PerformanceDatePreset.oneMonth,
        label: '1개월',
        today: normalizedToday,
        months: 1,
      ),
      _monthsBack(
        preset: _PerformanceDatePreset.threeMonths,
        label: '3개월',
        today: normalizedToday,
        months: 3,
      ),
      _monthsBack(
        preset: _PerformanceDatePreset.sixMonths,
        label: '6개월',
        today: normalizedToday,
        months: 6,
      ),
      _PerformanceDateRange.yearToDate(normalizedToday),
      _PerformanceDateRange(
        preset: _PerformanceDatePreset.all,
        label: '전체',
        from: null,
        to: null,
      ),
    ];
  }

  static _PerformanceDateRange _monthsBack({
    required _PerformanceDatePreset preset,
    required String label,
    required DateTime today,
    required int months,
  }) {
    return _PerformanceDateRange(
      preset: preset,
      label: label,
      from: DateTime(today.year, today.month - months, today.day),
      to: today,
    );
  }
}

enum _HoldingSortMode {
  totalDesc('총 성과'),
  totalAsc('손실'),
  realizedDesc('실현'),
  unrealizedDesc('미실현'),
  incomeDesc('배당/이자');

  const _HoldingSortMode(this.label);

  final String label;
}

enum _HoldingFilterMode {
  all('전체'),
  realized('실현'),
  loss('손실'),
  income('수입');

  const _HoldingFilterMode(this.label);

  final String label;
}

List<_HoldingPerformance> _filterHoldingPerformance(
  List<_HoldingPerformance> items,
  _HoldingFilterMode filterMode,
) {
  switch (filterMode) {
    case _HoldingFilterMode.all:
      return items;
    case _HoldingFilterMode.realized:
      return items
          .where((item) => item.realizedProfit.abs() > 0.000001)
          .toList(growable: false);
    case _HoldingFilterMode.loss:
      return items
          .where((item) => item.totalPerformance < -0.000001)
          .toList(growable: false);
    case _HoldingFilterMode.income:
      return items
          .where((item) => item.incomeAmount.abs() > 0.000001)
          .toList(growable: false);
  }
}

String _emptyHoldingFilterText(_HoldingFilterMode filterMode) {
  return switch (filterMode) {
    _HoldingFilterMode.all => '분석할 투자 거래가 아직 없습니다.',
    _HoldingFilterMode.realized => '실현손익이 발생한 매도 거래가 아직 없습니다.',
    _HoldingFilterMode.loss => '손실이 발생한 종목이 없습니다.',
    _HoldingFilterMode.income => '배당이나 이자가 발생한 종목이 없습니다.',
  };
}

double _toKrw(double amount, String currencyCode, double exchangeRate) {
  return currencyCode.toUpperCase() == 'USD' ? amount * exchangeRate : amount;
}

double _sumLedgerPortfolioFieldAsKrw(
  Map<String, LedgerPortfolioPerformanceRecord> recordsByCurrency,
  double usdKrwRate,
  double Function(LedgerPortfolioPerformanceRecord record) selectAmount,
) {
  return recordsByCurrency.entries.fold<double>(0, (sum, entry) {
    return sum + _toKrw(selectAmount(entry.value), entry.key, usdKrwRate);
  });
}

List<_MonthlyPerformance> _mergeMonthlyPerformanceAsKrw(
  List<LedgerMonthlyPerformanceRecord> records,
  double usdKrwRate,
) {
  final byMonth = <String, _MutableMonthlyPerformance>{};
  for (final record in records) {
    final bucket = byMonth.putIfAbsent(
      record.month,
      () => _MutableMonthlyPerformance(month: record.month),
    );
    bucket.realizedProfit += _toKrw(
      record.realizedPnl,
      record.currencyCode,
      usdKrwRate,
    );
    bucket.incomeAmount += _toKrw(
      record.incomeAmount,
      record.currencyCode,
      usdKrwRate,
    );
    bucket.feeAmount += _toKrw(
      record.feeAmount,
      record.currencyCode,
      usdKrwRate,
    );
    bucket.taxAmount += _toKrw(
      record.taxAmount,
      record.currencyCode,
      usdKrwRate,
    );
  }

  final items = byMonth.values
      .map(
        (item) => _MonthlyPerformance(
          month: item.month,
          realizedProfit: item.realizedProfit,
          incomeAmount: item.incomeAmount,
          feeAmount: item.feeAmount,
          taxAmount: item.taxAmount,
        ),
      )
      .toList(growable: false);
  return items..sort((a, b) => b.month.compareTo(a.month));
}

List<_HoldingPerformance> _sortHoldingPerformance(
  List<_HoldingPerformance> items,
  _HoldingSortMode sortMode,
) {
  final sorted = items.toList(growable: false);
  switch (sortMode) {
    case _HoldingSortMode.totalDesc:
      sorted.sort((a, b) => b.totalPerformance.compareTo(a.totalPerformance));
      break;
    case _HoldingSortMode.totalAsc:
      sorted.sort((a, b) => a.totalPerformance.compareTo(b.totalPerformance));
      break;
    case _HoldingSortMode.realizedDesc:
      sorted.sort((a, b) => b.realizedProfit.compareTo(a.realizedProfit));
      break;
    case _HoldingSortMode.unrealizedDesc:
      sorted.sort((a, b) => b.unrealizedProfit.compareTo(a.unrealizedProfit));
      break;
    case _HoldingSortMode.incomeDesc:
      sorted.sort((a, b) => b.incomeAmount.compareTo(a.incomeAmount));
      break;
  }
  return sorted;
}

String? _formatContribution(double amount, double? basis) {
  if (basis == null || basis.abs() < 0.000001) return null;
  final percent = amount / basis * 100;
  return '${percent.toStringAsFixed(1)}%';
}

Color _valueColor(BuildContext context, double value) {
  if (value > 0) return context.colors.gainOn;
  if (value < 0) return context.colors.lossOn;
  return context.colors.neutralTextMuted;
}

Color _valueTextColor(
  BuildContext context,
  String value, {
  Color? defaultColor,
}) {
  final trimmed = value.trim();
  if (trimmed.startsWith('+')) return context.colors.gainOn;
  if (trimmed.startsWith('-') || trimmed.startsWith('−')) {
    return context.colors.lossOn;
  }
  if (trimmed.contains('-') || trimmed.contains('−')) {
    return context.colors.lossOn;
  }
  if (trimmed.contains('+')) return context.colors.gainOn;
  return defaultColor ?? context.colors.neutralText;
}

String? _formatSignedPercent(double? percent) {
  if (percent == null) return null;
  final sign = percent >= 0 ? '+' : '';
  return '$sign${percent.toStringAsFixed(1)}%';
}

class _MutableMonthlyPerformance {
  _MutableMonthlyPerformance({required this.month});

  final String month;
  double realizedProfit = 0;
  double incomeAmount = 0;
  double feeAmount = 0;
  double taxAmount = 0;
}

class _InvestmentPerformanceViewModel {
  const _InvestmentPerformanceViewModel({
    required this.report,
    required this.selectedRange,
    required this.periodReturn,
    required this.benchmarkReturn,
    required this.excessReturn,
    required this.reconciliation,
    required this.judgment,
  });

  factory _InvestmentPerformanceViewModel.fromReport(
    _InvestmentPerformanceReport report, {
    required _PerformanceDateRange selectedRange,
  }) {
    final advanced = report.advancedPerformance;
    final judgment = resolvePerformanceJudgment(
      netPerformance: report.pureInvestmentPerformance,
      periodReturn: advanced.periodReturn,
      benchmarkDelta: advanced.excessReturn,
      volatility: advanced.annualizedVolatility,
      maxDrawdown: advanced.maxDrawdown,
      dailyReturnCount: advanced.dailyReturnCount,
    );
    return _InvestmentPerformanceViewModel(
      report: report,
      selectedRange: selectedRange,
      periodReturn: _MetricValue.rate(
        advanced.periodReturn,
        reason: advanced.periodReturn == null
            ? _MetricUnavailableReason.insufficientDailyReturns
            : null,
      ),
      benchmarkReturn: _MetricValue.rate(
        advanced.benchmarkReturn,
        reason: advanced.benchmarkReturn == null
            ? _MetricUnavailableReason.benchmarkMissing
            : null,
      ),
      excessReturn: _MetricValue.percentagePoint(
        advanced.excessReturn,
        reason: advanced.excessReturn == null
            ? advanced.periodReturn == null
                  ? _MetricUnavailableReason.insufficientDailyReturns
                  : _MetricUnavailableReason.benchmarkMissing
            : null,
      ),
      reconciliation: _ReconciliationState.fromReport(report),
      judgment: judgment,
    );
  }

  final _InvestmentPerformanceReport report;
  final _PerformanceDateRange selectedRange;
  final _MetricValue periodReturn;
  final _MetricValue benchmarkReturn;
  final _MetricValue excessReturn;
  final _ReconciliationState reconciliation;
  final PerformanceJudgment judgment;

  String get rangeLabel => selectedRange.label;

  String get riskStatusLabel => switch (judgment.riskStatus) {
    RiskStatus.low => '낮음',
    RiskStatus.normal => '보통',
    RiskStatus.elevated => '높음',
    RiskStatus.unavailable => '계산 불가',
  };

  String get riskCaption {
    final metrics = report.advancedPerformance;
    if (metrics.dailyReturnCount < minimumRiskObservationCount) {
      return '일간 수익률 ${metrics.dailyReturnCount}/$minimumRiskObservationCount개';
    }
    final volatility = metrics.annualizedVolatility;
    final drawdown = metrics.maxDrawdown;
    if (volatility == null || drawdown == null) return '변동성·낙폭 자료 부족';
    final elevated = judgment.riskStatus == RiskStatus.elevated;
    return [
      if (!elevated || volatility >= elevatedVolatilityThreshold)
        '연환산 변동성 ${(volatility * 100).toStringAsFixed(1)}%',
      if (!elevated || drawdown <= elevatedDrawdownThreshold)
        '최대 낙폭 ${(drawdown * 100).toStringAsFixed(1)}%',
    ].join('\n');
  }
}

class _MetricValue {
  const _MetricValue({
    required this.value,
    required this.displayText,
    required this.reason,
  });

  factory _MetricValue.rate(double? value, {_MetricUnavailableReason? reason}) {
    return _MetricValue(
      value: value,
      displayText: _formatSignedRatePercent(value) ?? '데이터 부족',
      reason: reason,
    );
  }

  factory _MetricValue.percentagePoint(
    double? value, {
    _MetricUnavailableReason? reason,
  }) {
    return _MetricValue(
      value: value,
      displayText: _formatSignedPercentagePoint(value) ?? '데이터 부족',
      reason: reason,
    );
  }

  final double? value;
  final String displayText;
  final _MetricUnavailableReason? reason;

  bool get isAvailable => value != null;
  String? get reasonText => reason?.label;
}

enum _MetricUnavailableReason {
  insufficientDailyReturns('최소 기간 데이터가 더 필요합니다.'),
  benchmarkMissing('벤치마크 데이터가 아직 없습니다.'),
  snapshotMissing('스냅샷이 부족해 총자산 검산은 제한됩니다.');

  const _MetricUnavailableReason(this.label);

  final String label;
}

class _ReconciliationState {
  const _ReconciliationState({required this.rows, required this.caption});

  factory _ReconciliationState.fromReport(_InvestmentPerformanceReport report) {
    if (report.pureInvestmentPerformance == null) {
      return _ReconciliationState(
        rows: const [],
        caption: report.missingOpeningReason ?? _missingOpening,
      );
    }
    final explainedLabel = report.boundaryFlow == 0
        ? '성과 + 외부 입출금'
        : '성과 + 외부 입출금 + 표시 범위 간 이동';
    final start = report.startSnapshot;
    final end = report.endSnapshot;
    if (start != null &&
        end != null &&
        start.snapshotDate != end.snapshotDate) {
      final assetChange = end.totalValuationAmount - start.totalValuationAmount;
      final explainedChange =
          report.pureInvestmentPerformance! +
          report.externalCashFlowAmount +
          report.boundaryFlow;
      final difference = assetChange - explainedChange;
      return _ReconciliationState(
        rows: [
          _ReconciliationRow(
            label: '시작 총자산',
            value: start.totalValuationAmount,
            caption: start.snapshotDate,
            signed: false,
          ),
          _ReconciliationRow(
            label: '종료 총자산',
            value: end.totalValuationAmount,
            caption: end.snapshotDate,
            signed: false,
          ),
          _ReconciliationRow(label: '총자산 변화', value: assetChange),
          _ReconciliationRow(label: explainedLabel, value: explainedChange),
          _ReconciliationRow(label: '차이', value: difference),
        ],
        caption: '스냅샷 기준 총자산 변화와 성과/현금흐름을 연결했습니다.',
      );
    }

    return _ReconciliationState(
      rows: [
        _ReconciliationRow(
          label: '순 투자성과',
          value: report.pureInvestmentPerformance!,
        ),
        _ReconciliationRow(
          label: '외부 입출금',
          value: report.externalCashFlowAmount,
        ),
        _ReconciliationRow(
          label: explainedLabel,
          value:
              report.pureInvestmentPerformance! +
              report.externalCashFlowAmount +
              report.boundaryFlow,
        ),
      ],
      caption: _MetricUnavailableReason.snapshotMissing.label,
    );
  }

  final List<_ReconciliationRow> rows;
  final String caption;
}

class _ReconciliationRow {
  const _ReconciliationRow({
    required this.label,
    required this.value,
    this.caption,
    this.signed = true,
  });

  final String label;
  final double value;
  final String? caption;
  final bool signed;

  String get formattedValue =>
      signed ? _formatSignedCurrency(value) : _formatCurrency(value);
}

const _missingOpening = '기초 데이터 부족';
const String _defaultBenchmarkCode = 'SP500';
const String _defaultBenchmarkLabel = 'S&P 500';

String _formatCurrency(double amount) {
  return MoneyfyDisplayCurrencySettings.formatAmountFromKrw(amount);
}

String _formatSignedCurrency(double amount) {
  return MoneyfyDisplayCurrencySettings.formatSignedAmountFromKrw(amount);
}

String? _formatSignedRatePercent(double? rate) {
  if (rate == null) return null;
  return _formatSignedPercent(rate * 100);
}

String? _formatPercentagePoint(double? rate) {
  if (rate == null) return null;
  final percent = rate * 100;
  final sign = percent >= 0 ? '+' : '';
  return '$sign${percent.toStringAsFixed(1)}%p';
}

String? _formatSignedPercentagePoint(double? rate) =>
    _formatPercentagePoint(rate);

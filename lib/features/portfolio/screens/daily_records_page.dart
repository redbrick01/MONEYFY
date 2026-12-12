import 'package:flutter/material.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/features/account/widgets/snapshot_calendar_section.dart';
import 'package:moneyfy/features/auth/services/app_data_lifecycle_service.dart';
import 'package:moneyfy/features/portfolio/screens/snapshot_detail_page.dart';
import 'package:moneyfy/features/portfolio/services/snapshot_visibility.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/widgets/moneyfy_ui.dart';

class DailyRecordsPage extends StatelessWidget {
  const DailyRecordsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: AppDataLifecycleService.state,
      builder: (context, scope, _) {
        if (scope.isReplacing) {
          return MoneyfyPage(
            title: '일별 기록',
            children: [Text(scope.message ?? '계정 확인 중입니다.')],
          );
        }
        return _Records(key: ValueKey(scope.version));
      },
    );
  }
}

typedef _Data = (List<DailyPortfolioSnapshot>, Set<String>);

class _Records extends StatefulWidget {
  const _Records({super.key});

  @override
  State<_Records> createState() => _RecordsState();
}

class _RecordsState extends State<_Records> {
  late Future<_Data> _data = _load();

  Future<_Data> _load() => (
    AppDatabase.instance.fetchAllPortfolioSnapshots(),
    AppDatabase.instance.fetchTransactionDates(),
  ).wait;

  Future<void> _refresh() async {
    setState(() => _data = _load());
    // FutureBuilder displays the error and offers a retry.
    await _data.then<void>((_) {}, onError: (Object _, StackTrace _) {});
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_Data>(
      future: _data,
      builder: (context, result) {
        final snapshots = result.data?.$1 ?? const <DailyPortfolioSnapshot>[];
        return MoneyfyPage(
          title: '일별 기록',
          onRefresh: _refresh,
          children: [
            if (!result.hasData && !result.hasError)
              const LinearProgressIndicator()
            else
              SnapshotCalendarSection(
                snapshots: snapshots,
                transactionDates: result.data?.$2 ?? const {},
                sectionError: result.error,
                onRetry: _refresh,
              ),
            if (snapshots.isNotEmpty) ...[
              SizedBox(height: context.spacing.sectionGap),
              Text('날짜별 기록', style: context.typography.sectionTitle),
              _SnapshotList(key: ObjectKey(snapshots), snapshots: snapshots),
            ],
          ],
        );
      },
    );
  }
}

class _SnapshotList extends StatefulWidget {
  const _SnapshotList({super.key, required this.snapshots});
  final List<DailyPortfolioSnapshot> snapshots;

  @override
  State<_SnapshotList> createState() => _SnapshotListState();
}

class _SnapshotListState extends State<_SnapshotList> {
  static const _pageSize = 30;
  int _offset = 0;
  late Future<Map<int, double>> _totals = _loadTotals(_page);

  List<DailyPortfolioSnapshot> get _page =>
      widget.snapshots.reversed.skip(_offset).take(_pageSize).toList();

  void _showPage(int offset) {
    setState(() {
      _offset = offset;
      _totals = _loadTotals(_page);
    });
  }

  // Use the same hidden-asset rules as the daily detail screen.
  Future<Map<int, double>> _loadTotals(
    List<DailyPortfolioSnapshot> page,
  ) async {
    final db = AppDatabase.instance;
    final dates = page.map((s) => s.snapshotDate).toList();
    final (assets, items, holdings, cash) = await (
      db.fetchAssets(includeClosed: true),
      db.fetchPortfolioSnapshotItemsByDates(dates),
      db.fetchPortfolioSnapshotHoldingItemsByDates(dates),
      db.fetchPortfolioSnapshotCashAccountsByDates(dates),
    ).wait;
    final visibility = SnapshotVisibility(assets);
    return {
      for (final day in page)
        day.id: visibility
            .buildItems(
              snapshot: day,
              items: items.where((e) => e.snapshotId == day.id).toList(),
              holdings: holdings.where((e) => e.snapshotId == day.id).toList(),
              cashAccounts: cash.where((e) => e.snapshotId == day.id).toList(),
            )
            .fold<double>(0, (sum, item) => sum + item.totalValuationAmount),
    };
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<int, double>>(
      future: _totals,
      builder: (context, result) => Column(
        children: [
          if (widget.snapshots.length > _pageSize)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: _offset == 0
                      ? null
                      : () => _showPage(_offset - _pageSize),
                  child: const Text('최근 기록'),
                ),
                TextButton(
                  onPressed: _offset + _pageSize >= widget.snapshots.length
                      ? null
                      : () => _showPage(_offset + _pageSize),
                  child: const Text('이전 기록'),
                ),
              ],
            ),
          if (result.hasError)
            TextButton(
              onPressed: () => _showPage(_offset),
              child: const Text('평가액 다시 불러오기'),
            ),
          for (final snapshot in _page)
            ListTile(
              title: Text(snapshot.snapshotDate),
              subtitle: switch (result.data?[snapshot.id]) {
                final amount? => Text(
                  MoneyfyDisplayCurrencySettings.formatAmountFromKrw(amount),
                ),
                null => null,
              },
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => SnapshotDetailPage(snapshot: snapshot),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

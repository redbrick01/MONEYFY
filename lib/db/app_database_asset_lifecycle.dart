part of 'app_database.dart';

extension AssetLifecycleDatabase on AppDatabase {
  Future<List<TransactionItem>> fetchAssetHistory(int assetId) async {
    final investment = await _fetchLedgerInvestmentTransactionsByHoldingId();
    final cash = await _fetchLedgerCashTransactionsByCashAccountId();
    final seen = <int>{};
    final records = <TransactionItem>[];
    for (final transactions in [...investment.values, ...cash.values]) {
      for (final item in transactions) {
        if (item.assetId != assetId) continue;
        final eventId = item.ledgerEventId;
        if (eventId == null || seen.add(eventId)) records.add(item);
      }
    }
    return records..sort(TransactionItem.compareNewestFirst);
  }

  Future<bool> canDeleteEmptyAsset(int assetId) async {
    final row = await customSelect(
      '''
      SELECT a.id FROM assets a
      WHERE a.id = ? AND a.deleted_at IS NULL AND a.pending_closed IS NULL
        AND NOT EXISTS (SELECT 1 FROM holdings h WHERE h.asset_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM cash_accounts c WHERE c.asset_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM transactions t WHERE t.asset_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM cash_transactions t WHERE t.asset_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM transaction_lines l WHERE l.asset_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM daily_portfolio_snapshot_items s
          WHERE s.asset_id = a.id OR s.asset_client_id = a.client_id)
        AND NOT EXISTS (SELECT 1 FROM daily_portfolio_snapshot_holding_items s
          WHERE s.asset_id = a.id OR s.asset_client_id = a.client_id)
        AND NOT EXISTS (SELECT 1 FROM daily_portfolio_snapshot_cash_accounts s
          WHERE s.asset_id = a.id OR s.asset_client_id = a.client_id)
      ''',
      variables: [Variable.withInt(assetId)],
    ).getSingleOrNull();
    return row != null;
  }

  Future<void> setAssetClosed(
    int assetId, {
    required bool closed,
    required bool awaitRemoteConfirmation,
  }) => transaction(() async {
    final asset =
        await (select(assets)
              ..where((row) => row.id.equals(assetId) & row.deletedAt.isNull()))
            .getSingleOrNull();
    if (asset == null) throw StateError('자산군을 찾을 수 없습니다.');
    if (closed && asset.closedAt == null) {
      final positions =
          await (select(holdings)..where(
                (row) => row.assetId.equals(assetId) & row.deletedAt.isNull(),
              ))
              .get();
      final accounts =
          await (select(cashAccounts)..where(
                (row) => row.assetId.equals(assetId) & row.deletedAt.isNull(),
              ))
              .get();
      final remaining = [
        for (final row in positions)
          if (!isEffectivelyZeroQuantity(row.quantity))
            '${row.name} ${row.quantity}',
        for (final row in accounts)
          if (!isEffectivelyZeroQuantity(row.balance))
            '${row.name} ${row.balance} ${row.currencyCode}',
      ];
      if (positions.isEmpty &&
          accounts.isEmpty &&
          !isEffectivelyZeroQuantity(_parseTransactionNumber(asset.value))) {
        remaining.add('${asset.title} ${asset.value}');
      }
      if (remaining.isNotEmpty) {
        throw StateError('사용 종료 전에 정리해 주세요.\n${remaining.join('\n')}');
      }
    }
    await (update(assets)..where((row) => row.id.equals(assetId))).write(
      awaitRemoteConfirmation
          ? AssetsCompanion(
              pendingClosed: Value(
                (asset.closedAt != null) == closed ? null : closed,
              ),
            )
          : AssetsCompanion(
              closedAt: Value(
                closed
                    ? asset.closedAt ?? DateTime.now().toUtc().toIso8601String()
                    : null,
              ),
              pendingClosed: const Value(null),
            ),
    );
  });

  Future<List<Asset>> fetchPendingAssetClosures() =>
      (select(assets)..where(
            (row) => row.pendingClosed.isNotNull() & row.deletedAt.isNull(),
          ))
          .get();

  Future<void> completeAssetClosure(
    String clientId, {
    required bool requestedClosed,
    required String? closedAt,
  }) async {
    await (update(assets)..where(
          (row) =>
              row.clientId.equals(clientId) &
              row.deletedAt.isNull() &
              row.pendingClosed.equals(requestedClosed),
        ))
        .write(
          AssetsCompanion(
            closedAt: Value(closedAt),
            pendingClosed: const Value(null),
          ),
        );
  }

  Future<void> applyRemoteAssetClosures(Map<String, String> closures) =>
      transaction(() async {
        for (final entry in closures.entries) {
          await (update(assets)..where(
                (row) =>
                    row.clientId.equals(entry.key) & row.deletedAt.isNull(),
              ))
              .write(AssetsCompanion(closedAt: Value(entry.value)));
        }
      });

  Future<void> _requireActiveAssets(Iterable<int?> ids) async {
    final assetIds = ids.whereType<int>().toSet();
    if (assetIds.isEmpty) return;
    final blocked =
        await (select(assets)..where(
              (row) =>
                  row.id.isIn(assetIds) &
                  (row.closedAt.isNotNull() | row.pendingClosed.equals(true)),
            ))
            .get();
    if (blocked.isNotEmpty) {
      throw StateError('사용 종료한 자산군은 다시 사용한 뒤 거래를 변경해 주세요.');
    }
  }

  Future<void> _requireActiveHolding(int holdingId) async {
    final assetId = holdingId < 0
        ? (await (select(
                cashAccounts,
              )..where((row) => row.id.equals(-holdingId))).getSingleOrNull())
              ?.assetId
        : (await (select(
                holdings,
              )..where((row) => row.id.equals(holdingId))).getSingleOrNull())
              ?.assetId;
    await _requireActiveAssets([assetId]);
  }

  Future<void> _requireActiveLedgerEvent(int eventId) async {
    final affectedAssets = await customSelect(
      '''
      SELECT DISTINCT a.id FROM transaction_lines l
      LEFT JOIN holdings h ON h.id = l.holding_id
      LEFT JOIN cash_accounts c ON c.id = l.cash_account_id
      JOIN assets a ON a.id IN (l.asset_id, h.asset_id, c.asset_id)
      WHERE l.event_id = ? AND l.deleted_at IS NULL
        AND (a.closed_at IS NOT NULL OR a.pending_closed = 1)
      LIMIT 1
      ''',
      variables: [Variable.withInt(eventId)],
    ).getSingleOrNull();
    if (affectedAssets != null) {
      throw StateError('이 거래에 연결된 자산군을 다시 사용한 뒤 변경해 주세요.');
    }
  }
}

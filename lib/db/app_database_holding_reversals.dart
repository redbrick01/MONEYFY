part of 'app_database.dart';

const _originalHoldingMoveKinds = {
  'holding_move',
  'holding_split',
  'holding_merge',
};
const _holdingMoveKinds = {
  ..._originalHoldingMoveKinds,
  'holding_reversal',
  'holding_return',
};

class HoldingMoveReturn {
  const HoldingMoveReturn({
    required this.originalClientId,
    required this.donor,
    required this.receiver,
    required this.fromAsset,
    required this.toAsset,
    required this.exact,
    required this.maxQuantity,
    required this.costKrw,
    required this.costSource,
  });

  final String originalClientId;
  final Holding donor;
  final Holding receiver;
  final Asset fromAsset;
  final Asset toAsset;
  final bool exact;
  final double maxQuantity;
  final double costKrw;
  final double costSource;

  bool get relabel => donor.id == receiver.id;
  bool get fixedQuantity => exact || relabel;

  double krwFor(double quantity) =>
      fixedQuantity ? costKrw : costKrw * (quantity / donor.quantity);

  double sourceFor(double quantity) =>
      fixedQuantity ? costSource : costSource * (quantity / donor.quantity);

  bool matches(HoldingMoveReturn other) {
    bool samePosition(Holding a, Holding b) =>
        a.id == b.id &&
        a.clientId == b.clientId &&
        a.assetId == b.assetId &&
        a.quantity == b.quantity &&
        a.costBasisKrw == b.costBasisKrw &&
        a.averagePrice == b.averagePrice &&
        a.averagePriceSource == b.averagePriceSource &&
        a.currencyCode == b.currencyCode &&
        a.symbol == b.symbol &&
        a.exchangeCode == b.exchangeCode;
    return exact == other.exact &&
        maxQuantity == other.maxQuantity &&
        samePosition(donor, other.donor) &&
        samePosition(receiver, other.receiver) &&
        fromAsset.id == other.fromAsset.id &&
        toAsset.id == other.toAsset.id;
  }
}

extension HoldingMoveReversals on AppDatabase {
  Future<void> _ensureHoldingMoveReturnIndexes() async {
    await customStatement('''
      CREATE INDEX IF NOT EXISTS transaction_events_related_move_idx
      ON transaction_events(related_move_client_id)
      WHERE related_move_client_id IS NOT NULL
    ''');
    await customStatement('''
      CREATE UNIQUE INDEX IF NOT EXISTS transaction_events_one_exact_holding_reversal
      ON transaction_events(related_move_client_id)
      WHERE kind = 'holding_reversal' AND deleted_at IS NULL
    ''');
  }

  Future<TransactionEvent?> findOriginalHoldingMove(String clientId) =>
      (select(transactionEvents)..where(
            (row) =>
                row.clientId.equals(clientId) &
                row.kind.isIn(_originalHoldingMoveKinds) &
                row.deletedAt.isNull(),
          ))
          .getSingleOrNull();

  Future<HoldingMoveReturn> prepareHoldingMoveReturn(String originalClientId) =>
      transaction(() => _prepareHoldingMoveReturn(originalClientId));

  Future<HoldingMoveReturn> _prepareHoldingMoveReturn(
    String originalClientId,
  ) async {
    final original =
        await (select(transactionEvents)..where(
              (row) =>
                  row.clientId.equals(originalClientId) &
                  row.deletedAt.isNull() &
                  row.kind.isIn(_originalHoldingMoveKinds) &
                  row.relatedMoveClientId.isNull(),
            ))
            .getSingleOrNull();
    if (original == null) throw StateError('원래 이동 기록을 찾을 수 없습니다.');

    final related =
        await (select(transactionEvents)..where(
              (row) =>
                  row.relatedMoveClientId.equals(originalClientId) &
                  row.deletedAt.isNull(),
            ))
            .get();
    if (related.any((event) => event.kind == 'holding_reversal')) {
      throw StateError('이미 취소한 이동입니다.');
    }
    const noBalance = '목적지에 되옮길 수량이 없습니다.';
    final lines =
        await (select(transactionLines)..where(
              (row) => row.eventId.equals(original.id) & row.deletedAt.isNull(),
            ))
            .get();
    final outgoing = lines
        .where((line) => line.action.endsWith('_out'))
        .singleOrNull;
    final incoming = lines
        .where((line) => line.action.endsWith('_in'))
        .singleOrNull;
    final donorId = incoming?.holdingId;
    final originId = outgoing?.holdingId;
    final fromId = incoming?.assetId;
    final toId = outgoing?.assetId;
    if (donorId == null ||
        originId == null ||
        fromId == null ||
        toId == null ||
        fromId == toId ||
        lines.length != 2) {
      throw StateError('원래 이동의 출발지와 목적지를 확인할 수 없습니다.');
    }

    await _requireActiveAssets([fromId, toId]);
    final groups =
        await (select(assets)..where(
              (row) => row.id.isIn([fromId, toId]) & row.deletedAt.isNull(),
            ))
            .get();
    final fromAsset = groups.where((row) => row.id == fromId).firstOrNull;
    final toAsset = groups.where((row) => row.id == toId).firstOrNull;
    if (fromAsset == null || toAsset == null) {
      throw StateError('원래 이동에 연결된 자산군을 찾을 수 없습니다.');
    }
    final positions =
        await (select(holdings)..where(
              (row) =>
                  (row.id.isIn([donorId, originId]) |
                      row.assetId.equals(toId)) &
                  row.deletedAt.isNull(),
            ))
            .get();
    final donor = positions.where((row) => row.id == donorId).firstOrNull;
    var receiver = positions.where((row) => row.id == originId).firstOrNull;
    if (donor == null ||
        receiver == null ||
        donor.assetId != fromId ||
        (donorId != originId && receiver.assetId != toId)) {
      throw StateError('이동에 연결된 종목의 현재 자산군이 바뀌었습니다.');
    }
    if (donor.quantity <= moneyfyQuantityTolerance) throw StateError(noBalance);
    if (donor.currencyCode != incoming!.currencyCode ||
        receiver.currencyCode != outgoing!.currencyCode ||
        donor.currencyCode != receiver.currencyCode ||
        donor.symbol.trim().toUpperCase() !=
            receiver.symbol.trim().toUpperCase()) {
      throw StateError('이동에 연결된 종목의 종목 코드 또는 거래 통화가 바뀌었습니다.');
    }

    if (donorId == originId) {
      final instrument = _investmentHoldingItem(donor, fromAsset);
      final matches = positions
          .where(
            (row) =>
                row.assetId == toId &&
                instrument.matchesMergeInstrument(
                  _investmentHoldingItem(row, toAsset),
                ),
          )
          .toList();
      if (matches.length > 1 ||
          (matches.isEmpty &&
              positions.any(
                (row) =>
                    row.assetId == toId &&
                    row.currencyCode == donor.currencyCode &&
                    (donor.symbol.trim().isEmpty ||
                        row.symbol.trim().isEmpty) &&
                    row.name.trim().toLowerCase() ==
                        donor.name.trim().toLowerCase(),
              ))) {
        throw StateError('되옮길 자산군에서 같은 종목을 확인해 주세요.');
      }
      receiver = matches.singleOrNull ?? donor;
    }

    final after = await customSelect(
      '''
      SELECT 1 AS changed
      FROM transaction_lines line
      JOIN transaction_events event ON event.id = line.event_id
      WHERE event.id <> ? AND line.holding_id IN (?, ?)
        AND event.source <> 'record_only'
        AND (
          event.kind IN ('holding_move', 'holding_split', 'holding_merge', 'holding_reversal', 'holding_return')
          OR ((line.quantity_delta <> 0 OR line.cost_basis_delta <> 0 OR line.cost_basis_source_delta <> 0)
            AND NOT (line.action = 'opening_quantity' AND event.occurred_at = '1900-01-01'))
        )
        AND (
          COALESCE(JULIANDAY(event.last_modified_at) >= JULIANDAY(?), 1)
          OR COALESCE(JULIANDAY(COALESCE(line.last_modified_at, event.last_modified_at)) > JULIANDAY(?), 1)
          OR event.occurred_at > ?
        )
      LIMIT 1
      ''',
      variables: [
        Variable.withInt(original.id),
        Variable.withInt(donorId),
        Variable.withInt(originId),
        Variable<String>(original.lastModifiedAt),
        Variable<String>(original.lastModifiedAt),
        Variable.withString(original.occurredAt),
      ],
      readsFrom: {transactionEvents, transactionLines},
    ).getSingleOrNull();

    final whole = donorId == originId;
    final exact =
        after == null && related.isEmpty && (!whole || receiver.id == donorId);
    var maxQuantity = donor.quantity;
    if (!whole) {
      final returned = related.isEmpty
          ? 0.0
          : (await (select(transactionLines)..where(
                      (row) =>
                          row.eventId.isIn(related.map((event) => event.id)) &
                          row.action.equals('holding_return_in') &
                          row.deletedAt.isNull(),
                    ))
                    .get())
                .fold<double>(0, (sum, row) => sum + row.quantityDelta);
      final remaining = incoming.quantityDelta - returned;
      if (exact &&
          exceedsAvailableQuantity(
            requested: remaining,
            available: donor.quantity,
          )) {
        throw StateError(noBalance);
      }
      maxQuantity = remaining < donor.quantity ? remaining : donor.quantity;
      if (maxQuantity <= moneyfyQuantityTolerance) throw StateError(noBalance);
    }
    return HoldingMoveReturn(
      originalClientId: originalClientId,
      donor: donor,
      receiver: receiver,
      fromAsset: fromAsset,
      toAsset: toAsset,
      exact: exact,
      maxQuantity: maxQuantity,
      costKrw: exact && !whole
          ? incoming.costBasisDelta
          : _holdingCostBasisKrw(donor),
      costSource: exact && !whole
          ? incoming.costBasisSourceDelta
          : _holdingSourceCostBasis(donor),
    );
  }

  Future<void> reverseHoldingMove(
    HoldingMoveReturn preview,
    double quantity,
  ) async {
    await transaction(() async {
      final plan = await _prepareHoldingMoveReturn(preview.originalClientId);
      if (!plan.matches(preview)) throw HoldingMoveChangedError();
      if (!quantity.isFinite ||
          quantity <= moneyfyQuantityTolerance ||
          exceedsAvailableQuantity(
            requested: quantity,
            available: plan.maxQuantity,
          ) ||
          (plan.fixedQuantity &&
              !isEffectivelyZeroQuantity(quantity - plan.maxQuantity))) {
        throw StateError('되옮길 수량을 다시 확인해 주세요.');
      }
      final units = isEffectivelyZeroQuantity(quantity - plan.maxQuantity)
          ? plan.maxQuantity
          : quantity;
      final krw = plan.krwFor(units);
      final source = plan.sourceFor(units);
      if (krw < 0 ||
          source < 0 ||
          krw > _holdingCostBasisKrw(plan.donor) + 0.0001 ||
          source > _holdingSourceCostBasis(plan.donor) + 0.0001) {
        throw StateError('되옮길 원가를 확인할 수 없습니다.');
      }
      if (!plan.relabel) {
        await _ensureHoldingOpeningLedgerLine(plan.donor.id);
        await _ensureHoldingOpeningLedgerLine(plan.receiver.id);
      }
      final timestamp = _syncTimestamp();
      final kind = plan.exact ? 'holding_reversal' : 'holding_return';
      String name(Asset row) => row.alias.isEmpty ? row.title : row.alias;
      final eventId = await into(transactionEvents).insert(
        TransactionEventsCompanion.insert(
          clientId: Value(_uuid.v4()),
          dirty: const Value(true),
          lastModifiedAt: Value(timestamp),
          occurredAt: _normalizeStoredDateKey(timestamp),
          kind: kind,
          relatedMoveClientId: Value(plan.originalClientId),
          title: Value(plan.donor.name),
          memo: Value('${name(plan.fromAsset)} → ${name(plan.toAsset)}'),
          source: Value(plan.relabel ? 'history_display' : 'ledger'),
        ),
      );
      await batch(
        (batch) => batch.insertAll(transactionLines, [
          for (final (asset, holding, side, direction, order) in [
            (plan.fromAsset, plan.donor, 'out', -1, 0),
            (plan.toAsset, plan.receiver, 'in', 1, 1),
          ])
            TransactionLinesCompanion.insert(
              eventId: eventId,
              assetId: Value(asset.id),
              holdingId: Value(holding.id),
              clientId: Value(_uuid.v4()),
              dirty: const Value(true),
              lastModifiedAt: Value(timestamp),
              action: '${kind}_$side',
              sortOrder: Value(order),
              currencyCode: Value(holding.currencyCode),
              quantityDelta: Value(plan.relabel ? 0 : direction * units),
              costBasisDelta: Value(plan.relabel ? 0 : direction * krw),
              costBasisSourceDelta: Value(
                plan.relabel ? 0 : direction * source,
              ),
            ),
        ]),
      );
      if (plan.relabel) {
        await (update(transactionLines)..where(
              (row) =>
                  row.holdingId.equals(plan.donor.id) &
                  row.assetId.isNull() &
                  row.deletedAt.isNull(),
            ))
            .write(
              TransactionLinesCompanion(
                assetId: Value(plan.fromAsset.id),
                dirty: const Value(true),
                lastModifiedAt: Value(timestamp),
              ),
            );
        await (update(
          holdings,
        )..where((row) => row.id.equals(plan.donor.id))).write(
          HoldingsCompanion(
            assetId: Value(plan.toAsset.id),
            dirty: const Value(true),
            lastModifiedAt: Value(timestamp),
          ),
        );
        final from = await fetchAssetById(plan.fromAsset.id);
        if (from != null && from.holdings.every((item) => item.isHidden)) {
          await (update(
            assets,
          )..where((row) => row.id.equals(plan.fromAsset.id))).write(
            const AssetsCompanion(
              value: Value('0'),
              change: Value(''),
              quantityValue: Value('0개'),
              averageValue: Value(''),
            ),
          );
        }
      } else {
        for (final (before, direction) in [
          (plan.donor, -1),
          (plan.receiver, 1),
        ]) {
          await _checkHoldingSplitBalance(before.id);
          await _recalculateHoldingFromLedgerLines(
            before.id,
            refreshAssetSummary: false,
          );
          final updated = await (select(
            holdings,
          )..where((row) => row.id.equals(before.id))).getSingle();
          if (!isEffectivelyZeroQuantity(
                updated.quantity - before.quantity - direction * units,
              ) ||
              (updated.costBasisKrw -
                          _holdingCostBasisKrw(before) -
                          direction * krw)
                      .abs() >
                  0.0001 ||
              (updated.averagePriceSource * updated.quantity -
                          _holdingSourceCostBasis(before) -
                          direction * source)
                      .abs() >
                  0.0001) {
            throw StateError('보유 수량 또는 원가가 거래 내역과 일치하지 않습니다.');
          }
        }
      }
    });
  }
}

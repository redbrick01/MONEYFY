import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moneyfy/db/app_database.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<int> group(String title, {String assetType = '주식'}) async {
    final id = await db.createAsset(
      assetType: assetType,
      title: title,
      alias: '',
      hidden: false,
      currencyCode: 'KRW',
      value: '0',
      change: '',
      icon: Icons.wallet,
      quantityLabel: '',
      quantityValue: '',
      averageLabel: '',
      averageValue: '',
      note: '',
    );
    await db.createCashAccount(
      assetId: id,
      currencyCode: 'KRW',
      name: '예수금',
      note: '',
      balance: 1000000,
    );
    return id;
  }

  Future<void> trade(
    int asset,
    int id,
    String type,
    int units,
    int price,
  ) async {
    await db.createTransaction(
      assetId: asset,
      holdingId: id,
      date: '2026-11-20',
      type: type,
      name: '되돌리기 종목',
      amount: '$price',
      quantity: '$units',
    );
  }

  Future<int> position(int asset, int units, int price) async {
    final id = await db.createHolding(
      assetId: asset,
      currencyCode: 'KRW',
      exchangeCode: '',
      name: '되돌리기 종목',
      symbol: '000001',
      quantity: 0,
      averagePrice: 0,
      currentPrice: 70000,
      note: '',
    );
    await trade(asset, id, '매수', units, price);
    return id;
  }

  Future<({int from, int to, int source, int destination, String move})>
  merge() async {
    final from = await group('출발');
    final to = await group('목적지');
    final source = await position(from, 4, 60000);
    final destination = await position(to, 6, 50000);
    await db.moveHolding(
      holdingId: source,
      sourceAssetId: from,
      destinationAssetId: to,
      expectedMergeTarget: await db.fetchHoldingById(destination),
    );
    final moved = (await db.fetchHoldingById(
      destination,
    ))!.transactions.singleWhere((item) => item.ledgerKind == 'holding_merge');
    return (
      from: from,
      to: to,
      source: source,
      destination: destination,
      move: moved.clientId!,
    );
  }

  test(
    'exact reversal restores original basis instead of blended basis and links once',
    () async {
      final ids = await merge();
      final plan = await db.prepareHoldingMoveReturn(ids.move);
      expect(plan.exact, isTrue);
      expect(plan.maxQuantity, 4);
      expect(plan.krwFor(4), 240000);
      await db.reverseHoldingMove(plan, 4);

      final source = (await db.fetchHoldingById(ids.source))!;
      final destination = (await db.fetchHoldingById(ids.destination))!;
      expect(source.quantity, 4);
      expect(source.averagePrice, 60000);
      expect(destination.quantity, 6);
      expect(destination.averagePrice, 50000);
      final original = destination.transactions.singleWhere(
        (item) => item.clientId == ids.move,
      );
      final reversal = destination.transactions.singleWhere(
        (item) => item.ledgerKind == 'holding_reversal',
      );
      expect(original.moveReversed, isTrue);
      expect(original.canReverseMove, isFalse);
      expect(reversal.relatedMoveClientId, ids.move);
      expect(
        source.transactions
            .singleWhere((item) => item.ledgerKind == 'holding_reversal')
            .clientId,
        reversal.clientId,
      );
      expect(
        destination.transactions.where((item) => item.type == '매수'),
        hasLength(1),
      );
      await expectLater(db.reverseHoldingMove(plan, 4), throwsStateError);

      await db.replaceLocalSyncData(
        Map<String, dynamic>.of(await db.buildDirtySyncPayload()),
      );
      final pulled = (await db.fetchHoldingByClientId(destination.clientId!))!;
      expect(
        pulled.transactions
            .singleWhere((item) => item.ledgerKind == 'holding_reversal')
            .relatedMoveClientId,
        ids.move,
      );
    },
  );

  test(
    'backdated trades entered after a merge use remaining average basis and keep realized profit',
    () async {
      final ids = await merge();
      final beforeTradePlan = await db.prepareHoldingMoveReturn(ids.move);
      // The trade date is earlier than the move date, but the trades were entered later.
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await trade(ids.to, ids.destination, '매수', 2, 69000);
      await trade(ids.to, ids.destination, '매도', 3, 70000);
      final soldBefore = (await db.fetchHoldingById(
        ids.destination,
      ))!.transactions.singleWhere((item) => item.type == '매도');
      expect(soldBefore.realizedProfitAmount, 40500);
      await expectLater(
        db.reverseHoldingMove(beforeTradePlan, 4),
        throwsStateError,
      );

      final plan = await db.prepareHoldingMoveReturn(ids.move);
      expect(plan.exact, isFalse);
      expect(plan.maxQuantity, 4);
      expect(plan.krwFor(4), closeTo(226000, 0.0001));
      await db.reverseHoldingMove(plan, 4);
      final source = (await db.fetchHoldingById(ids.source))!;
      final destination = (await db.fetchHoldingById(ids.destination))!;
      expect(source.purchaseAmount, closeTo(226000, 0.0001));
      expect(destination.quantity, 5);
      expect(destination.purchaseAmount, closeTo(282500, 0.0001));
      final soldAfter = destination.transactions.singleWhere(
        (item) => item.type == '매도',
      );
      expect(soldAfter.clientId, soldBefore.clientId);
      expect(soldAfter.realizedProfitAmount, soldBefore.realizedProfitAmount);
      expect(
        destination.transactions
            .singleWhere((item) => item.ledgerKind == 'holding_return')
            .relatedMoveClientId,
        ids.move,
      );
      await expectLater(
        db.prepareHoldingMoveReturn(ids.move),
        throwsStateError,
      );
    },
  );

  test(
    'whole reclassification returns the remaining position without rewriting a later trade',
    () async {
      final from = await group('이전 자산군');
      final to = await group('다른 자산군', assetType: '기타');
      final id = await position(from, 4, 60000);
      await db.moveHolding(
        holdingId: id,
        sourceAssetId: from,
        destinationAssetId: to,
      );
      final move = (await db.fetchHoldingById(
        id,
      ))!.transactions.singleWhere((item) => item.isHoldingMove);
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await trade(to, id, '매도', 2, 70000);
      final plan = await db.prepareHoldingMoveReturn(move.clientId!);
      expect(plan.exact, isFalse);
      expect(plan.relabel, isTrue);
      expect(plan.maxQuantity, 2);
      await db.reverseHoldingMove(plan, 2);
      final holding = (await db.fetchHoldingById(id))!;
      expect(holding.assetId, from);
      expect(holding.assetType, '주식');
      expect(holding.quantity, 2);
      expect(holding.averagePrice, 60000);
      final sale = holding.transactions.singleWhere(
        (item) => item.type == '매도',
      );
      expect(sale.assetId, to);
      expect(sale.realizedProfitAmount, 20000);
    },
  );
}

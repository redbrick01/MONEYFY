import 'package:flutter/material.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/portfolio/models/asset_item.dart';
import 'package:moneyfy/features/sync/services/sync_service.dart';
import 'package:moneyfy/utils/display_currency.dart';
import 'package:moneyfy/utils/number_formatters.dart';

Future<bool> showHoldingMoveReturn(
  BuildContext context,
  TransactionItem move,
) async {
  final db = AppDatabase.instance;
  try {
    final plan = await db.prepareHoldingMoveReturn(move.clientId!);
    if (!context.mounted) return false;
    final form = GlobalKey<FormState>();
    var quantity = plan.maxQuantity;
    String name(Asset asset) => asset.alias.isEmpty ? asset.title : asset.alias;
    String krw(double value) =>
        MoneyfyDisplayCurrencySettings.formatAmountFromKrw(value);
    String? invalid(double value) =>
        !value.isFinite || value <= moneyfyQuantityTolerance
        ? '0보다 큰 수량을 입력해 주세요.'
        : exceedsAvailableQuantity(
            requested: value,
            available: plan.maxQuantity,
          )
        ? '되옮길 수 있는 수량을 초과했습니다.'
        : null;
    final confirmed = await showDialog<double>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final valid = invalid(quantity) == null;
          final movedKrw = valid ? plan.krwFor(quantity) : 0.0;
          final fromQty = valid ? plan.donor.quantity - quantity : 0.0;
          final toQty = valid
              ? (plan.relabel ? 0 : plan.receiver.quantity) + quantity
              : 0.0;
          final fromCost = fromQty <= moneyfyQuantityTolerance
              ? 0.0
              : plan.donor.costBasisKrw - movedKrw;
          final toCost =
              (plan.relabel ? 0.0 : plan.receiver.costBasisKrw) + movedKrw;
          String summary(String group, double units, double cost) =>
              '$group · ${formatPlainQuantity(units)} · 원가 ${krw(cost)}'
              '\n평균단가 ${krw(units <= moneyfyQuantityTolerance ? 0 : cost / units)}';
          return AlertDialog(
            title: Text(plan.exact ? '이동 취소' : '현재 보유분 되옮기기'),
            scrollable: true,
            content: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${plan.donor.name}\n${name(plan.fromAsset)} → ${name(plan.toAsset)}',
                  ),
                  const SizedBox(height: 12),
                  if (plan.fixedQuantity)
                    Text('이동 수량 ${formatPlainQuantity(quantity)}')
                  else
                    TextFormField(
                      initialValue: formatPlainQuantity(quantity),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: '되옮길 수량',
                        helperText:
                            '최대 ${formatPlainQuantity(plan.maxQuantity)}',
                      ),
                      onChanged: (value) => setDialogState(() {
                        quantity = double.tryParse(value.trim()) ?? double.nan;
                      }),
                      validator: (_) => invalid(quantity),
                    ),
                  if (valid) ...[
                    const SizedBox(height: 12),
                    Text('이동 원가 ${krw(movedKrw)}'),
                    if (plan.donor.currencyCode == 'USD')
                      Text(
                        '달러 원가 ${MoneyfyDisplayCurrencySettings.formatAmountFromSource(plan.sourceFor(quantity), sourceCurrency: 'USD', exchangeRate: 1)}',
                      ),
                    const SizedBox(height: 12),
                    Text(summary(name(plan.fromAsset), fromQty, fromCost)),
                    const SizedBox(height: 8),
                    Text(summary(name(plan.toAsset), toQty, toCost)),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('닫기'),
              ),
              FilledButton(
                onPressed: () {
                  if (form.currentState?.validate() == true) {
                    Navigator.of(context).pop(quantity);
                  }
                },
                child: Text(plan.exact ? '이동 취소' : '되옮기기'),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed == null || !context.mounted) return false;
    await db.reverseHoldingMove(plan, confirmed);
    SyncService.instance.syncInBackground(reason: 'holding_move_reversal');
    return true;
  } on StateError catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    }
    return false;
  }
}

Future<void> showOriginalHoldingMove(
  BuildContext context,
  String clientId,
) async {
  final event = await AppDatabase.instance.findOriginalHoldingMove(clientId);
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('원래 이동 기록'),
      content: Text(
        event == null
            ? '원래 이동 기록을 찾을 수 없습니다.'
            : '${event.occurredAt}\n${event.title}\n${event.memo}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('닫기'),
        ),
      ],
    ),
  );
}

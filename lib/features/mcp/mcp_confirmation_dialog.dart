import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:moneyfy/design_system/context_extensions.dart';

final _number = NumberFormat('#,##0.########', 'ko_KR');

String _display(Object? value) =>
    value is num && (value * 1e8).round() / 1e8 == value
    ? _number.format(value)
    : '$value';

Future<bool> confirmMcpAccess(NavigatorState navigator) async {
  if (!navigator.mounted) return false;
  return _showApproval(
    navigator,
    DialogRoute<bool>(
      context: navigator.context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('내 자산과 거래 조회를 허용할까요?'),
        content: const Text(
          '이 컴퓨터에서 연결 설정에 접근할 수 있는 프로그램이 이번 연동 중 내 자산과 거래를 조회할 수 있어요. 결과가 AI 서비스에 전달될 수 있어요. 변경은 매번 별도로 승인합니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('거절'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('이번 연동만 허용'),
          ),
        ],
      ),
    ),
  );
}

Future<bool> confirmMcpTransaction(
  NavigatorState? navigator,
  Map<String, dynamic> preview,
) async {
  if (navigator == null || !navigator.mounted) return false;

  final deleting = preview['operation'] == 'delete_transaction';
  final title = switch (preview['operation']) {
    'create_cash_account' => '현금 계좌 추가',
    'create_holding' => '종목 추가',
    'retry_sync' => '동기화 재시도',
    'delete_transaction' => '거래 삭제',
    'update_transaction' => '거래 수정',
    'transfer_cash' => '이체 기록',
    'exchange_cash' => '환전 기록',
    _ => '거래 추가',
  };
  final route = DialogRoute<bool>(
    context: navigator.context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text('MCP $title 확인'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            preview['demo'] == true
                ? '체험 데이터에만 반영합니다.'
                : '내 계정에 반영하며 서버에 동기화합니다.',
          ),
          if (preview['request_id'] case final String id)
            Text('요청 $id 및 동기화 대기 중인 변경 사항을 전송합니다.'),
          if (preview['item'] case final Map item) ...[
            Text("${preview['group']} / ${item['name']} (${item['currency']})"),
            if (item['symbol'] != null) Text("종목 코드 ${item['symbol']}"),
            if (item['exchange_code'] != null)
              Text("거래소 ${item['exchange_code']}"),
            if (item['note'] != null) Text("메모 ${item['note']}"),
          ],
          if (preview['original'] case final Map original)
            _TransactionDetails('기존 거래', original),
          if (preview['proposed'] case final Map transaction)
            _TransactionDetails(
              preview['original'] == null ? '추가할 거래' : '변경 후',
              transaction,
            ),
          if ((preview['balance_changes'] as List?)?.isNotEmpty == true) ...[
            const SizedBox(height: 12),
            const Text('예상 잔액 및 수량'),
            for (final change in preview['balance_changes'] as List)
              Text(
                '${change['name']}  ${_display(change['before'])} → ${_display(change['after'])}'
                ' ${change['is_cash'] == true ? change['currency'] : '단위'}',
              ),
          ],
        ],
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('취소'),
        ),
        FilledButton(
          style: deleting
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                )
              : null,
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(deleting ? '거래 삭제' : '변경 적용'),
        ),
      ],
    ),
  );

  return _showApproval(navigator, route);
}

Future<bool> _showApproval(
  NavigatorState navigator,
  DialogRoute<bool> route,
) async {
  final timer = Timer(const Duration(seconds: 60), () {
    if (navigator.mounted && route.isActive) {
      navigator.removeRoute(route, false);
    }
  });
  try {
    return await navigator.push(route) ?? false;
  } finally {
    timer.cancel();
  }
}

class _TransactionDetails extends StatelessWidget {
  const _TransactionDetails(this.label, this.transaction);

  final String label;
  final Map transaction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: context.spacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.titleSmall),
          Text(
            '${transaction['date']}  ${transaction['type']}  ${transaction['name']}',
          ),
          for (final line in transaction['lines'] as List)
            Text(_lineDescription(line as Map)),
        ],
      ),
    );
  }

  String _lineDescription(Map line) {
    final action = switch (line['action']) {
      'transfer_out' || 'fx_out' => '출금',
      'transfer_in' || 'fx_in' => '입금',
      'settlement' => '결제',
      _ => '',
    };
    final details = [
      if (action.isNotEmpty) action,
      if (line['quantity_delta'] != 0) '수량 ${_display(line['quantity_delta'])}',
      if (line['unit_price'] != 0)
        '단가 ${_display(line['unit_price'])} ${line['currency']}',
      if (line['cash_delta'] != 0 || line['gross_amount'] != 0)
        '${_display(line['cash_delta'] != 0 ? line['cash_delta'] : line['gross_amount'])} ${line['currency']}',
      if (line['fx_rate'] != null) '환율 ${_display(line['fx_rate'])}',
    ];
    final name = [
      line['asset_name'],
      line['holding_name'],
    ].whereType<String>().join(' · ');
    return [if (name.isNotEmpty) name, ...details].join('  ');
  }
}

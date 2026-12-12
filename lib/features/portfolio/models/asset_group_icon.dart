import 'package:flutter/material.dart';

enum AssetGroupIcon {
  stock('선 차트', Icons.show_chart_rounded),
  fund('원형 차트', Icons.pie_chart_rounded),
  bars('막대 차트', Icons.bar_chart_rounded),
  bond(
    '채권 증서',
    Icons.request_quote_rounded,
    storedIcon: Icons.description_rounded,
  ),
  cash('지갑', Icons.account_balance_wallet_rounded),
  bank('은행', Icons.account_balance_rounded),
  savings('저금통', Icons.savings_rounded),
  card('카드', Icons.credit_card_rounded),
  goal('목표', Icons.track_changes_rounded, storedIcon: Icons.flag_rounded),
  calendar('달력', Icons.calendar_month_rounded),
  shield('방패', Icons.verified_user_rounded),
  home('집', Icons.home_rounded),
  global('글로벌', Icons.public_rounded),
  coin('비트코인', Icons.currency_bitcoin_rounded),
  digital('디지털 자산', Icons.token_rounded, storedIcon: Icons.view_in_ar_rounded),
  other('기타', Icons.category_rounded, storedIcon: Icons.widgets_outlined);

  const AssetGroupIcon(this.label, this.icon, {IconData? storedIcon})
    : _storedIcon = storedIcon ?? icon;

  final String label;
  final IconData icon;
  // Keep the original sync code point when the displayed icon changes.
  final IconData _storedIcon;

  int get storageCodePoint => _storedIcon.codePoint;

  static AssetGroupIcon defaultForType(String type) => switch (type.trim()) {
    '주식' => stock,
    '펀드' => fund,
    '코인' || '가상화폐' => coin,
    '현금' => cash,
    _ => other,
  };

  static AssetGroupIcon fromCodePoint(int codePoint) => values.firstWhere(
    (option) =>
        option.storageCodePoint == codePoint ||
        option.icon.codePoint == codePoint,
    orElse: () => other,
  );

  static int codePointForStorage(IconData icon) {
    for (final option in values) {
      if (option.icon == icon) return option.storageCodePoint;
    }
    return icon.codePoint;
  }
}

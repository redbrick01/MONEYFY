import 'package:moneyfy/features/demo/demo_session.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';

part 'company_news_summary_service.g.dart';

Future<List<CompanyNewsSummaryItem>> fetchHoldingNews({
  required String owner,
  String? symbol,
}) async {
  final db = AppDatabase.instance;
  final demo = AppDatabase.isDemo && owner == DemoSession.owner;
  Future<bool> sameAccount() async =>
      await db.localDataOwner() == owner &&
      identical(db, AppDatabase.instance) &&
      (demo || AuthService.currentUser?.id == owner);

  if (!await sameAccount()) throw StateError('계정을 확인해 주세요.');
  final visible = await db.fetchVisibleHoldingSymbolAssetTypes();
  final selected = symbol?.trim().toUpperCase();
  visible.removeWhere(
    (key, type) =>
        (selected != null && key != selected) || (type != '주식' && type != '코인'),
  );
  if (visible.isEmpty) return const [];
  if (!await sameAccount()) throw StateError('계정이 변경됐어요.');
  if (demo) {
    const examples = {
      '005930': ('삼성전자, 메모리 수요 증가', '서버용 메모리 주문이 늘며 다음 분기 생산 계획을 확대했습니다.'),
      'AAPL': ('애플, 구독 서비스 확대', '신규 구독 서비스가 추가되면서 서비스 부문의 매출 비중이 높아졌습니다.'),
      'MSFT': ('마이크로소프트, 클라우드 투자', '기업 고객의 수요 증가에 맞춰 데이터센터를 확장할 계획입니다.'),
      'NVDA': ('엔비디아, 신제품 공개', '새 연산 장치를 선보이며 다음 분기부터 공급을 시작할 예정입니다.'),
      'BTC': ('비트코인 거래량 증가', '주요 거래소에서 주말 거래량이 늘었습니다.'),
      'ETH': ('이더리움 네트워크 업데이트', '거래 처리 비용을 낮추기 위한 업데이트 일정이 공개됐습니다.'),
    };
    return [
      for (final entry in examples.entries)
        if (visible.containsKey(entry.key))
          CompanyNewsSummaryItem(
            symbol: entry.key,
            assetType: visible[entry.key],
            found: true,
            newsCount: 1,
            summary: {
              'company_summary': entry.value.$1,
              'issues': [
                {'title': entry.value.$1, 'summary': entry.value.$2},
              ],
            },
          ),
    ];
  }
  final response = await AuthService.client.functions
      .invoke('get-user-company-news-summaries')
      .timeout(const Duration(seconds: 12));
  final data = response.data;
  if (response.status != 200 ||
      data is! Map ||
      data['ok'] != true ||
      data['items'] is! List ||
      !await sameAccount()) {
    throw StateError('보유 종목 뉴스를 불러오지 못했어요.');
  }
  return (data['items'] as List)
      .whereType<Map>()
      .map(
        (row) =>
            CompanyNewsSummaryItem.fromJson(Map<String, dynamic>.from(row)),
      )
      .where(
        (item) =>
            item.found &&
            item.newsCount != 0 &&
            item.summary?.isNotEmpty == true &&
            item.hasKnownAssetType &&
            visible[item.symbol.trim().toUpperCase()] == item.assetType,
      )
      .toList(growable: false);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class CompanyNewsSummaryItem {
  const CompanyNewsSummaryItem({
    required this.symbol,
    required this.found,
    this.assetType,
    this.summaryDate,
    this.model,
    this.newsCount,
    this.createdAt,
    this.updatedAt,
    this.cachedAt,
    this.summary,
  });

  factory CompanyNewsSummaryItem.fromJson(Map<String, dynamic> json) =>
      _$CompanyNewsSummaryItemFromJson(json);

  @JsonKey(fromJson: _symbol)
  final String symbol;
  @JsonKey(fromJson: _found)
  final bool found;
  @JsonKey(fromJson: _text)
  final String? assetType;
  @JsonKey(fromJson: _text)
  final String? summaryDate;
  @JsonKey(fromJson: _text)
  final String? model;
  @JsonKey(fromJson: _count)
  final int? newsCount;
  @JsonKey(fromJson: _text)
  final String? createdAt;
  @JsonKey(fromJson: _text)
  final String? updatedAt;
  @JsonKey(fromJson: _text)
  final String? cachedAt;
  @JsonKey(fromJson: _summary)
  final Map<String, dynamic>? summary;

  bool get hasKnownAssetType => assetType == '주식' || assetType == '코인';

  Map<String, dynamic> toJson() => _$CompanyNewsSummaryItemToJson(this);

  static String _symbol(Object? value) => value?.toString() ?? '';
  static bool _found(Object? value) => value == true;
  static String? _text(Object? value) => value?.toString();
  static int? _count(Object? value) =>
      value is num ? value.toInt() : int.tryParse('$value');
  static Map<String, dynamic>? _summary(Object? value) =>
      value is Map ? value.map((key, item) => MapEntry('$key', item)) : null;
}

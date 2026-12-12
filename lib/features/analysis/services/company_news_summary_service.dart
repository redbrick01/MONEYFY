import 'package:json_annotation/json_annotation.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';

part 'company_news_summary_service.g.dart';

Future<List<CompanyNewsSummaryItem>> fetchHoldingNews({
  required String owner,
  String? symbol,
}) async {
  final db = AppDatabase.instance;
  Future<bool> sameAccount() async =>
      await db.localDataOwner() == owner &&
      AuthService.currentUser?.id == owner;

  if (!await sameAccount()) throw StateError('계정을 확인해 주세요.');
  final visible = await db.fetchVisibleHoldingSymbolAssetTypes();
  final selected = symbol?.trim().toUpperCase();
  visible.removeWhere(
    (key, type) =>
        (selected != null && key != selected) || (type != '주식' && type != '코인'),
  );
  if (visible.isEmpty) return const [];
  if (!await sameAccount()) throw StateError('계정이 변경됐어요.');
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

import 'package:moneyfy/db/app_database.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';

Future<MarketNewsSummaryResponse> fetchMarketReport() async {
  if (AppDatabase.isDemo) {
    return const MarketNewsSummaryResponse(
      category: 'general',
      found: true,
      newsCount: 2,
      summary: {
        'market_summary':
            '반도체와 기술주가 강세를 보였습니다. 달러 환율도 움직이면서 해외 자산의 원화 평가액이 달라졌습니다.',
        'issues': [
          {
            'title': '반도체 업종 강세',
            'summary': '데이터센터 투자 확대 소식에 반도체 관련 종목이 올랐습니다.',
          },
          {
            'title': '원달러 환율 변동',
            'summary': '원화가 강세를 보이며 달러 자산의 원화 환산액이 줄었습니다.',
          },
        ],
      },
    );
  }
  final response = await AuthService.client.functions
      .invoke('get-market-news-summary', body: {'category': 'general'})
      .timeout(const Duration(seconds: 12));
  final payload = response.data;
  if (response.status != 200 || payload is! Map || payload['ok'] != true) {
    throw StateError('시장 뉴스를 불러오지 못했어요.');
  }
  return MarketNewsSummaryResponse.fromJson(Map<String, dynamic>.from(payload));
}

class MarketNewsSummaryResponse {
  const MarketNewsSummaryResponse({
    required this.category,
    required this.found,
    required this.summary,
    this.model,
    this.newsCount,
    this.summaryDate,
    this.createdAt,
    this.updatedAt,
    this.cachedAt,
  });

  factory MarketNewsSummaryResponse.fromJson(Map<String, dynamic> json) {
    return MarketNewsSummaryResponse(
      category: '${json['category'] ?? 'general'}',
      found: json['found'] == true,
      summary: json['summary'] is Map
          ? Map<String, dynamic>.from(
              (json['summary'] as Map).map(
                (key, value) => MapEntry('$key', value),
              ),
            )
          : null,
      model: json['model']?.toString(),
      newsCount: json['news_count'] is num
          ? (json['news_count'] as num).toInt()
          : int.tryParse('${json['news_count'] ?? ''}'),
      summaryDate: json['summary_date']?.toString(),
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
      cachedAt: json['cached_at']?.toString(),
    );
  }

  final String category;
  final bool found;
  final Map<String, dynamic>? summary;
  final String? model;
  final int? newsCount;
  final String? summaryDate;
  final String? createdAt;
  final String? updatedAt;
  final String? cachedAt;
}

import 'package:flutter/material.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/features/analysis/services/company_news_summary_service.dart';
import 'package:moneyfy/widgets/company_news_summary_card.dart';
import 'package:moneyfy/widgets/market_news_summary_card.dart';

class AnalysisNewsCards extends StatelessWidget {
  const AnalysisNewsCards({super.key, required this.owner, this.symbol});
  final String owner;
  final String? symbol;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (symbol == null) ...[
        _NewsRequest(
          title: '시장 뉴스',
          load: () async =>
              MarketNewsSummaryCard(summary: await fetchMarketNewsSummary()),
        ),
        SizedBox(height: context.spacing.sectionGap),
      ],
      _NewsRequest(
        title: symbol ?? '보유 종목 뉴스',
        load: () async {
          final items = await fetchHoldingNews(owner: owner, symbol: symbol);
          return CompanyNewsSummaryCard(
            title: symbol ?? '보유 종목 뉴스',
            items: items,
            emptyMessage: symbol == null
                ? '현재 보유 중인 주식·코인에 표시할 뉴스가 없어요.'
                : '이 종목에 표시할 뉴스가 없어요.',
          );
        },
      ),
    ],
  );
}

class _NewsRequest extends StatefulWidget {
  const _NewsRequest({required this.title, required this.load});
  final String title;
  final Future<Widget> Function() load;

  @override
  State<_NewsRequest> createState() => _NewsRequestState();
}

class _NewsRequestState extends State<_NewsRequest> {
  late Future<Widget> _request = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<Widget>(
    future: _request,
    builder: (context, result) {
      if (result.hasData) return result.data!;
      return SectionCard(
        title: widget.title,
        child: result.connectionState != ConnectionState.done
            ? const LinearProgressIndicator()
            : Column(
                children: [
                  const Text('뉴스를 불러오지 못했어요.'),
                  TextButton(
                    onPressed: () => setState(() {
                      _request = widget.load();
                    }),
                    child: const Text('다시 시도'),
                  ),
                ],
              ),
      );
    },
  );
}

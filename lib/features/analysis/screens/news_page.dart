import 'package:moneyfy/features/demo/demo_session.dart';
import 'package:moneyfy/db/app_database.dart';
import 'package:flutter/material.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/features/analysis/widgets/analysis_news_cards.dart';
import 'package:moneyfy/features/auth/services/app_data_lifecycle_service.dart';
import 'package:moneyfy/features/auth/services/auth_service.dart';
import 'package:moneyfy/widgets/moneyfy_ui.dart';

class NewsEntry extends StatelessWidget {
  const NewsEntry({super.key, this.symbol});
  final String? symbol;

  @override
  Widget build(BuildContext context) => SectionCard(
    child: ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(VisualSpec.icon.newspaper),
      title: Text(symbol == null ? '뉴스' : '종목 뉴스'),
      subtitle: symbol == null ? const Text('시장과 보유 종목의 주요 소식을 확인해요.') : null,
      trailing: Icon(VisualSpec.icon.chevronRight),
      onTap: () => Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: (_) => NewsPage(symbol: symbol))),
    ),
  );
}

class NewsPage extends StatefulWidget {
  const NewsPage({super.key, this.symbol});
  final String? symbol;

  @override
  State<NewsPage> createState() => _NewsPageState();
}

class _NewsPageState extends State<NewsPage> {
  final _owner = AuthService.currentUser?.id;
  final _version = AppDataLifecycleService.state.value.version;
  final _authChanges = AuthService.authStateChanges;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: _authChanges,
    builder: (context, _) => ValueListenableBuilder(
      valueListenable: AppDataLifecycleService.state,
      builder: (context, scope, _) => MoneyfyPage(
        title: widget.symbol == null ? '뉴스' : '종목 뉴스',
        children: [
          if (AppDatabase.isDemo &&
              scope.version == _version &&
              !scope.isReplacing) ...[
            const SectionCard(child: Text('체험용 예시 뉴스입니다. 실제 보도가 아닙니다.')),
            AnalysisNewsCards(owner: DemoSession.owner, symbol: widget.symbol),
          ] else if (_owner == null)
            const SectionCard(child: Text('My에서 로그인한 뒤 뉴스를 확인해 주세요.'))
          else if (scope.isReplacing ||
              scope.version != _version ||
              _owner != AuthService.currentUser?.id)
            const SectionCard(child: Text('계정 정보가 바뀌었어요. 뉴스를 다시 열어 주세요.'))
          else
            AnalysisNewsCards(owner: _owner, symbol: widget.symbol),
        ],
      ),
    ),
  );
}

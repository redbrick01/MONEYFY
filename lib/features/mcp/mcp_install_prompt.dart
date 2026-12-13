import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

String mcpInstallPrompt({
  required bool demo,
  String? executable,
  bool? windows,
}) {
  final win = windows ?? Platform.isWindows;
  final path = p.Context(style: win ? p.Style.windows : p.Style.posix);
  final folder = path.dirname(executable ?? Platform.resolvedExecutable);
  final assets = win
      ? path.join(folder, 'data', 'flutter_assets')
      : path.join(
          path.dirname(folder),
          'Frameworks',
          'App.framework',
          'Resources',
          'flutter_assets',
        );
  final server = path.join(assets, 'tools', 'moneyfy-mcp', 'server.mjs');
  final system = win ? 'Windows' : 'macOS';
  final config = jsonEncode({
    'mcpServers': {
      'moneyfy-app': {
        'command': 'node',
        'args': [server, '--app'],
      },
    },
  });
  return '''이 $system 컴퓨터에서 지금 사용하는 AI 앱에 MONEYFY의 로컬 MCP 서버를 설치하고 연결을 확인해 줘.

아래 JSON은 표준 입출력(stdio) 연결 설정이야. 이 앱의 사용자별 MCP 설정 형식에 맞춰 적용해 줘.
$config

1. 이 컴퓨터의 파일과 설정에 접근할 수 있는지, 로컬 stdio MCP를 지원하는지 확인해 줘. 권한이나 지원이 없으면 설치했다고 하지 말고, 사용 중인 AI 앱에서 필요한 단계만 안내해 줘.
2. 앱에 포함된 위 서버 파일과 Node.js 18 이상을 확인해 줘. 가능하면 node의 절대 경로를 사용해 줘. Node.js가 없으면 설치 전에 내게 물어봐. 다른 MCP 패키지나 원격 서버는 필요 없어.
3. 기존 설정과 moneyfy 등록은 보존해 줘. moneyfy-app이 이미 같은 경로로 등록돼 있으면 재사용하고, 다른 경로라면 교체 전에 물어봐. 설정을 다시 불러오고, 재시작이 필요하면 알려 줘.
4. moneyfy-app의 get_status만 호출해 bridge_connected=true, data_ready=true, demo=$demo 인지 확인해 줘. 세 조건을 확인한 경우에만 ${demo ? '체험' : '개인'} 계정 연결 성공이라고 알려 줘. 연결되지 않으면 MONEYFY를 열어 My에서 ‘MCP 연동’을 다시 누르도록 안내해 줘.
설치 중에는 자산이나 거래를 조회하거나 변경하지 말고, 인증 토큰이나 계정 정보를 요구하거나 출력하지 마.''';
}

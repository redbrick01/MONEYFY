# MONEYFY

### [앱 다운로드 및 설치 ↗](https://moneyfy-three.vercel.app/)　·　[프로젝트 기획서 보기](docs/submission/MONEYFY_PRD.md)

MONEYFY는 여러 계좌에 흩어진 현금과 투자 자산을 한눈에 보여주는 Flutter 기반 자산관리 앱입니다. 현재 자산 비중과 목표 비중의 차이를 금액으로 확인해 다음 저축액을 어디에 얼마나 배분할지 계획할 수 있습니다.

[![Flutter CI](https://github.com/redbrick01/MONEYFY/actions/workflows/flutter-ci.yml/badge.svg?branch=main)](https://github.com/redbrick01/MONEYFY/actions/workflows/flutter-ci.yml)
[![Release](https://img.shields.io/github/v/release/redbrick01/MONEYFY?label=release)](https://github.com/redbrick01/MONEYFY/releases/latest)

## 회원가입 없이 체험하기

앱을 설치한 뒤 빈 홈 화면이나 **My → 체험 계정으로 시작하기**를 선택하세요. 6개월간의 예시 투자 내역을 바탕으로 거래를 추가하고 목표 비중을 바꿔 볼 수 있습니다.

체험용 시세와 뉴스는 예시입니다. **My → 체험 데이터 초기화**로 처음 상태를 복원할 수 있습니다. 체험 중 변경한 내용은 서버에 저장되지 않으며 체험을 종료하거나 앱을 완전히 닫으면 사라집니다.

## 사용하는 AI에 MONEYFY 연결하기

Windows·macOS v1.1.0에서 로그인하거나 체험 계정으로 시작한 뒤 **My → MCP 연동**을 누르세요. 복사된 설치 프롬프트를 같은 컴퓨터에서 사용하는 AI 앱에 붙여넣고 전송하세요. AI가 연결을 확인하면 “이번 달에 배당금을 얼마나 받았어?”라고 물어볼 수 있습니다.

Node.js 18 이상과 로컬 MCP를 지원하는 AI 앱이 필요합니다. 설정을 바꿀 권한이 없는 AI는 설치 방법만 안내할 수 있습니다. 개인 계정은 첫 조회 전에 접근을 허용해야 하며, 기록 변경은 매번 앱에서 승인합니다. [연결 가이드](tools/moneyfy-mcp/README.md)

## 개발 동기

자산관리 앱은 많지만, 부가 기능이 많고 메뉴가 복잡해 정작 내 자산이 어디에 얼마나 있는지 파악하기 어려웠습니다. MONEYFY를 만들면서 가장 중요하게 생각한 건 단순함이었습니다. 여러 메뉴를 오가지 않고도 총자산과 자산 구성을 한눈에 볼 수 있도록 화면을 설계했습니다.

## 프로젝트 구조

| 경로 | 역할 |
| --- | --- |
| [lib/main.dart](lib/main.dart) · [navigation](lib/navigation) | 앱 초기화와 화면 라우팅 |
| [lib/features](lib/features) | 자산·포트폴리오, 거래, 뉴스, 계정 등 기능별 화면과 서비스 |
| [lib/db](lib/db) | Drift 기반 SQLite 스키마, 거래 원장, 잔고 재계산 |
| [lib/design_system](lib/design_system) · [components](lib/components) | 테마, 디자인 토큰, 공통 UI |
| [supabase](supabase) | PostgreSQL 마이그레이션, Edge Functions, 백엔드 테스트 |
| [test](test) | Flutter 단위 테스트와 위젯 테스트 |
| [distribution](distribution) | Vercel에 배포하는 정적 다운로드 페이지 |

거래와 보유 내역은 기기의 SQLite에 저장합니다. 앱 시작 시 [StartupGate](lib/features/auth/screens/startup_gate.dart)가 로그인 계정과 로컬 데이터 소유자를 확인합니다. [SyncService](lib/features/sync/services/sync_service.dart)는 Supabase Edge Functions를 통해 기기와 서버의 변경 사항을 동기화합니다. 자세한 처리 순서는 [거래 원장과 동기화](docs/data_and_sync.md)를 참고하세요.

[개발 문서 전체 보기](docs/README.md)

## 로컬 실행

Flutter SDK와 대상 플랫폼의 개발 도구가 필요합니다. [CI](.github/workflows/flutter-ci.yml)의 정적 분석과 테스트는 Flutter `3.47.9`에서 실행합니다.

```sh
git clone https://github.com/redbrick01/MONEYFY.git
cd MONEYFY
flutter pub get
flutter devices
flutter run
```

기기가 여러 대라면 `flutter run -d <device-id>`로 지정합니다. 개발용 iPhone의 USB 설치는 [설치 스크립트](scripts/install_ios_usb.command)를 참고하세요.

### Supabase 설정

로그인, 기기 간 동기화, 뉴스 조회를 사용하려면 [설정 예시](assets/config.example.json)를 `assets/config.json`으로 복사합니다. 개발용 프로젝트의 `SUPABASE_URL`과 `SUPABASE_ANON_KEY`를 입력한 뒤 앱을 다시 실행합니다. 백엔드 구성은 [Supabase 문서](supabase/README.md)를 참고하세요.

> [!WARNING]
> `assets/config.json`은 Git에서 제외되지만 빌드한 앱에는 포함됩니다. `service_role` 키나 서버 전용 비밀값을 넣지 마세요.

## 변경 사항 검증

Drift 테이블을 변경했다면 `dart run build_runner build --delete-conflicting-outputs`로 생성 코드를 먼저 갱신합니다. 디자인 토큰 검사에는 `ripgrep`이 필요합니다.

```sh
flutter analyze
tools/check_design_token_guardrails.sh --self-test
tools/check_design_token_guardrails.sh
flutter test
```

## 릴리스

`v1.2.3` 또는 `v1.2.3-build.4` 형식의 태그를 푸시하면 [릴리스 워크플로](.github/workflows/release.yml)가 Android, Windows, macOS, Linux 설치 파일을 빌드해 GitHub Releases 초안에 첨부합니다. 파일 검증 후 초안을 정식 공개하면 [다운로드 페이지](distribution/downloads.js)와 [앱 업데이트 서비스](lib/features/account/services/app_update_service.dart)가 같은 버전을 조회합니다.

Vercel 프로젝트의 Root Directory는 `distribution`입니다. 앱 빌드와 별도로 [정적 페이지 설정](distribution/vercel.json)을 적용합니다.

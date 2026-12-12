# MONEYFY 구현 범위

개발 대상은 MONEYFY Flutter 저장소다. 제품 기획서는 [MONEYFY](docs/submission/MONEYFY_PRD.md)를 참조한다.

## 작업 순서

1. **탭과 경로** — `lib/features/shell/screens/app_shell_page.dart`의 목적지, 페이지 목록, 컨트롤러, 선택 인덱스를 홈·포트폴·거래·My 순서로 맞춘다. My는 인덱스 3이다. 탭 개수와 순서에 의존하는 복원, 재선택, 바로가기, 접근성 테스트를 함께 갱신한다. 분석 경로로 들어오는 이전 링크는 홈으로 돌린다.
2. **일별 기록** — 홈에서 `lib/features/portfolio/screens/daily_records_page.dart`를 연다. `SnapshotCalendarSection`과 최근 날짜순으로 30개씩 표시하는 목록에서 날짜를 선택하면 `SnapshotDetailPage`로 이동한다. 목록과 상세의 평가액은 동일한 숨김 기준을 적용한다.
3. **기능 경계** — 홈의 진단 콜백과 투자 리뷰, 포트폴의 진단·성과 링크, 종목 상세의 리서치 영역을 표시하지 않는다. 해당 화면의 원격 조회, 자동 새로고침, 알림과 라우트도 차단한다. 시세·환율 조회, 자산 비중, 거래 재계산에 함께 쓰이는 서비스는 보존한다.
4. **데이터 계약** — 기존 Supabase Auth와 Drift DB, `sync-local-db`, `get-sync-local-db`, 스냅샷 함수를 사용한다. 현재 계정 ID와 거래·계좌 식별자를 그대로 유지한다. 별도 회원 테이블이나 복사 작업이 필요하지 않다. 공유 서버의 함수·스케줄·테이블을 제거하지 않는다. 앱에서 편집하지 않는 필드를 빈 값으로 덮어쓰지 않는다.
5. **검증** — 격리된 테스트 계정과 가상 원장을 사용해 기존 앱 → MONEYFY → 기존 앱 순서로 거래 생성·변경·삭제를 검증한다. 미전송 데이터, 계정 전환, 사용 종료한 자산, 자산군 이동 기록, 일별 기록의 보존을 확인한다. 네 탭을 순회한 뒤 요청 로그에서 제외 기능의 호출이 없는지 확인한다.

## 포트폴리오 계획

포트폴 탭의 자산 비중과 리밸런싱은 핵심 기능으로 유지한다. `portfolio_page.dart`의 `_RebalancingSectionCard`와 `lib/features/shell/screens/target_allocation_sheet.dart`를 사용한다. 목표 비중 합계 검증, 목표 저장 후 재조회, 거래·시세 변경 후 차액 갱신을 확인한다. 목표 비중 저장과 거래 원장 기록은 분리한다. 기획서 2.2절의 입금 전후 값을 검증에 사용한다.

## 검증 대상 코드

- 앱 진입과 소유자 확인은 `lib/features/auth/screens/startup_gate.dart`와 `lib/features/auth/services/app_data_lifecycle_service.dart`에서 확인한다.
- 화면과 계산은 `lib/features/portfolio/screens/`의 대시보드·포트폴리오·종목 상세, `lib/features/transactions/screens/`의 내역과 입력 폼을 기준으로 한다.
- 로컬 저장과 동기화는 `lib/db/app_database.dart`, `lib/features/sync/services/sync_service.dart`, `docs/data_and_sync.md`에 맞춘다.
- 정적 분석과 Flutter 테스트를 실행하고 탭 이동, 캘린더 진입, 로그인, 동기화, 기존 원장 보존 테스트를 포함한다.

## 뉴스 조회

홈과 보유 종목 상세에서 `NewsPage`를 연다. 홈에서는 `get-market-news-summary`와 `get-user-company-news-summaries`를 각각 호출한다. 종목 상세에서는 후자만 호출하고 선택한 종목으로 결과를 제한한다. 현재 계정과 로컬 데이터 소유자가 일치할 때만 보유 종목 뉴스를 표시한다. 앱 시작과 백그라운드 동기화에서는 뉴스를 요청하지 않는다.

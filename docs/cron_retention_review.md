# Moneyfi Cron 실행 이력 보관 검토

2026-12-12 KST 기준 `cron.job_run_details`는 총 25,805건, 인덱스 포함 약 18 MB다.
종료 후 30일이 지난 성공 기록은 18,033건이고 행 크기 합은 약 8.7 MiB다.
기존 이력 삭제나 자동 정리 작업 등록은 하지 않았다.

## 권장안

- 성공 기록만 30일 보관한다. 실패 기록과 종료 시각이 없는 작업은 그대로 둔다.
- 매일 한국 시간 13시 02분에 오래된 성공 기록부터 최대 500건씩 정리한다.
  현재 하루 289건 수준에서 새 작업까지 고려해도 누적분을 점진적으로 줄일 수 있다.
- 첫 적용 전 보관 요건과 백업을 확인한다. 명령문에는 인증 정보가 있을 수 있어 원문을 보고서나 로그에 복사하지 않는다.
- 삭제는 추가 쓰기를 발생시킨다. 이번 경고의 긴급 대책으로 대량 삭제하거나 VACUUM FULL을 실행할 이유는 없다.
  일반 VACUUM 이후 공간은 재사용될 수 있으며 파일 크기가 바로 감소하지 않을 수 있다.

## 읽기 전용 대상 확인

```sql
select count(*) as eligible, min(end_time), max(end_time)
from cron.job_run_details
where status = 'succeeded' and end_time < now() - interval '30 days';
```

[pg_cron 실행 이력 관리](https://github.com/citusdata/pg_cron#viewing-job-run-details)

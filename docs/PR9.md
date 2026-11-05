# PR9

## 목적

main 마무리 작업입니다. 클러스터 종료 순서를 보완하고, 아키텍처 문서를 추가하고, README와 공시 문서를 정리합니다.

## 변경 내용

| 파일 | 변경 |
|---|---|
| `scripts/stop-cluster.sh` (신규) | 정상 종료 순서: driver 중지 → `hbase master stop`으로 HBase 클러스터 종료 → HDFS·ZooKeeper 정리 → 모니터링 중지. 180초 안에 끝나지 않으면 `docker compose stop`으로 중지 |
| `scripts/start-node.sh` | HBase 프로세스(HMaster·RegionServer)가 코드 0으로 끝나면 나머지를 정리하고 0으로 종료. 다른 프로세스가 먼저 끝나거나 비정상 종료하면 1 |
| `docs/ARCHITECTURE.md` (신규) | 실행 환경 결정, 설계에 영향을 준 규격 조항, 전체 구조, 기술 스택, 컴포넌트별 설계, 데이터·키트 실행 흐름, 리전 분할 설계, 완료 기준과 검증 결과, 한계와 가정 |
| `README.md` | 저장소 설명과 주요 문서 위치만 남김 |
| `docs/DISCLOSURE.md` | 공시 대상 설정 변경만 남김. HBase의 Hadoop JAR 교체(2.5.1 → 2.7.7)를 공시 항목으로 추가 |
| `docs/AWS_MIGRATION.md` | 이미 반영된 작업 기록(5절) 삭제 |
| `docs/RUN_GUIDE.md` | 종료 방법을 `stop-cluster.sh`로 변경, exit 137 문제 해결 항목 보완 |

## 종료 순서를 바꾼 이유

`docker compose stop`은 worker들을 동시에 내립니다. RegionServer가 하나씩 내려가는 것으로 처리되어 HMaster가 리전을 남은 서버로 옮기려 하고, 먼저 꺼진 DataNode 때문에 다른 RegionServer의 flush가 막혀 종료 유예 시간(60초)을 넘기면 강제 종료(exit 137)됐습니다(PR8에서 관찰).
`hbase master stop`은 클러스터 종료(`admin.shutdown()`)라서 HDFS가 살아 있는 동안 모든 RegionServer가 리전 이동 없이 flush 후 종료합니다.

## 검증

- 셸 스크립트 문법 검사 통과
- `start-node.sh` 종료 처리를 가짜 프로세스로 시험: RegionServer 정상 종료 → 0, 비정상 종료 → 1, DataNode가 먼저 종료 → 1, SIGTERM → 0 (남은 프로세스 없음)
- 실제 클러스터에서 `stop-cluster.sh` 실행 결과는 아직 확인하지 않음. 확인 기준: master·worker가 `Exited (0)`

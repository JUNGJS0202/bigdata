# PR6

## 목적

AWS 이전 체크리스트와 설정 변경 공시 문서를 추가하고, PR5 리뷰에서 나온 작은 문제를 고칩니다.
로컬 값은 그대로 두고, AWS에서 바꿀 값은 문서로만 정리합니다.

## 추가한 문서

| 문서 | 내용 | 언제 보나 |
|---|---|---|
| `docs/AWS_MIGRATION.md` | AWS EC2로 옮길 때 바꿔야 할 것. 인스턴스·EBS 구성, `compose.aws.yaml` 오버라이드 예시, worker별 EBS 분리 방법, JVM 힙 분리, 리전 분할·레코드 수·디스크 용량 계산식, 측정 순서, 보고서에 적을 한계 | AWS 측정 준비할 때 |
| `docs/DISCLOSURE.md` | 기본값에서 바꾼 모든 설정의 공시 목록(규격 2.4, 6.4). 키트 파라미터, HDFS, HBase, ZooKeeper, 로그, driver 클라이언트 설정, 컨테이너 자원을 기본값·변경값·변경 이유와 함께 정리 | 설정을 바꿀 때마다 갱신, 보고서 작성 시 |

설정 값을 바꾸면 `DISCLOSURE.md`를 함께 고칩니다. AWS에서 값이 바뀌면 두 문서를 모두 갱신합니다.

## 수정한 파일

| 파일 | 변경 |
|---|---|
| `scripts/start-node.sh` | HMaster를 띄우기 전에 DataNode가 복제 수만큼 살아날 때까지 대기. 첫 기동 때 HMaster가 HDFS에 쓰지 못하고 종료되던 경쟁 조건 해결 |
| `scripts/start-node.sh` | worker가 공유 볼륨에 쓰지 않는 `/data/hdfs` 폴더를 만들던 부분 제거 |
| `scripts/prepare-worker.sh` | MemStore flush 크기를 세 번째 인자로 지정 가능. 생략하면 기존 동작(분할 기준의 절반, 최대 64 MiB) |
| `scripts/smoke-test.sh` | worker 수를 호스트 `python3` 대신 `docker compose ps`로 확인. Windows Git Bash에서도 실행됨 |
| `compose.yaml` | worker `command` 세 번째 인자 설명 주석 추가 (값 변경 없음) |

## 검증 결과

2026-11-03, Windows(amd64) Docker Desktop에서 볼륨을 새로 만든 뒤 `bash scripts/smoke-test.sh`를 실행했습니다.

- worker 3개의 RegionServer 등록, HBase 테이블 생성·저장·조회·삭제 성공
- `fsck` 결과 HEALTHY, 평균 복제 수 2.0, DataNode 3개

## 주의: PR4 이전 볼륨에서 넘어올 때

PR5에서 worker 저장소가 `worker1-data`·`worker2-data`에서 `workers-data`로 바뀌었습니다.
예전 `master-data`를 그대로 두면 NameNode는 이전 블록을 기억하지만 새 DataNode에는 블록이 없어서, safe mode가 풀리지 않고 HMaster가 초기화되지 않습니다(`ServerNotRunningYetException`).
로컬 데이터를 버려도 된다면 아래처럼 초기화합니다.

```sh
docker compose down -v
docker volume rm bigdata-hbase_worker1-data bigdata-hbase_worker2-data
docker compose up -d --build
```

# PR5

## 목적

PR4에서 확인한 **리전 1개로 실행되는 문제**를 해결합니다.
Kit는 테이블 생성 시 리전 41개를 만들지만, 매 Run 시작 시 `truncate`로 초기 분할을 없앱니다.
PR4의 작은 테스트에서는 이후에도 리전 1개로 남았습니다.

Kit 코드는 그대로 두고, 데이터가 쌓이면 HBase가 자동으로 리전을 나누도록 설정합니다.
초기 리전 41개를 보존하는 방식은 아닙니다. 실행 중 자동 분할과 여러 worker로의 배치를 확인하는 것이 목적입니다.
또한 EC2 한 대의 자원에 맞춰 worker 수와 분할 기준을 Compose의 숫자만으로 조절할 수 있게 만듭니다.

## 수정한 파일

| 파일 | 변경 | 이유 |
|---|---|---|
| `compose.yaml` | worker 서비스를 하나로 통합하고 수·분할 크기 지정 | 아래 1, 2 |
| `scripts/prepare-worker.sh` | 자동 분할 설정과 worker별 주소·저장 경로 생성 | 아래 1, 2 |
| `scripts/start-node.sh` | worker 시작 시 생성한 설정 적용 | 아래 1, 2 |
| `scripts/start-driver.sh` | driver의 동적 JAR 로딩 비활성화 | 아래 3 |
| `images/base/Dockerfile` | DNS 조회·저장 폴더 잠금 도구와 준비 스크립트 추가 | 아래 2 |
| `config/hbase/regionservers` | 고정 worker 목록 제거 | 아래 2 |
| `config/driver/clush-groups.cfg` | 고정 worker 이름이 들어간 주석 정리 | 아래 2 |
| `scripts/smoke-test.sh` | Compose의 worker 수를 기준으로 기본 검사 | 확장 검증 |
| `scripts/cluster-status.sh` | 리전 위치·요청 수·DataNode 상태 조회 추가 | 분할·분산 검증 |

### 1. Kit 실행 중 리전이 자동으로 나뉘도록 설정

Kit의 `truncate`·데이터 생성·조회 로직은 변경하지 않습니다.
리전 1개로 시작해도 데이터가 쌓이면 나뉘도록 HBase에 크기 기반 자동 분할 정책(`ConstantSizeRegionSplitPolicy`)을 적용합니다.

- 분할 기준은 Compose에서 MiB 단위로 지정하며, 크기의 무작위 변동은 끕니다.
- 데이터를 메모리에서 파일로 내리는 flush 기준은 분할 크기의 절반(최대 64 MiB)으로 설정합니다.
- 따라서 분할 기준을 바꾸면 flush 기준도 함께 달라집니다.

분할된 리전을 다른 worker로 옮기는 작업은 HMaster의 자동 균형 조정이 담당합니다.
검증 중 수동 `split`·`move`·`balance`는 호출하지 않았습니다.

### 2. worker 수와 분할 기준을 Compose에서 조절

```yaml
worker:
  scale: 3                    # worker 수
  command: ["worker", "16"]   # 자동 분할 기준: 16 MiB
```

환경변수나 worker별 서비스 정의를 추가하지 않아도 됩니다.
`scale`을 늘리면 같은 이미지·설정으로 worker가 추가됩니다. 두 번째 실행 인수는 리전 개수가 아닌 분할 크기입니다.

worker는 Docker DNS에서 `bigdata-hbase-worker-1` 같은 고유 이름을 확인하고, 이 이름으로 DataNode와 RegionServer를 등록합니다.
`workers-data` 볼륨 안에 이름별 전용 폴더를 사용하며, 같은 폴더를 동시에 열지 못하도록 잠급니다.
같은 프로젝트 이름으로 worker를 재생성하면 기존 데이터를 다시 사용합니다.
각 컨테이너가 직접 RegionServer를 시작하므로 고정 목록인 `config/hbase/regionservers`는 제거했습니다.

```sh
docker compose up -d --build                  # 최초 실행
# Compose에서 숫자를 바꾼 뒤 적용
docker compose up -d --no-deps worker
bash scripts/smoke-test.sh                     # 기본 동작 검사 (호스트 Python 3 필요)
bash scripts/cluster-status.sh                 # 리전 배치·요청 수 조회
```

### 3. 불필요한 추가 JAR 탐색 경고 제거

Kit의 HBase 클라이언트는 기본 설정에 따라 `hdfs://master:9000/hbase/lib`에서 추가 JAR를 탐색합니다.
하지만 Kit의 `hbase12-binding`에는 HDFS 접근 구현이 없어 `No FileSystem for scheme: hdfs` 경고가 발생했습니다.
PR4의 로컬 JAR 경로 오류와는 별개입니다.

추가 JAR를 사용하지 않으므로 driver 전용 설정에 `hbase.use.dynamic.jars=false`를 넣었습니다.
Kit 코드·기본 JAR와 서버의 HDFS 설정은 그대로 유지하며, PR4의 `fs.defaultFS=file:///`도 유지합니다.

## 검증 결과

ARM64 Docker Desktop에서 worker 3개, 분할 기준 16 MiB로 `./TPCx-IoT-master.sh Hbase`를 실행했습니다.
PR4와 같이 레코드 4만 건, 인스턴스 4개의 작은 테스트입니다.

| 항목 | Run 1 | Run 2 |
|---|---|---|
| 시작 리전 수 | 1개 | 1개 |
| RowCounter 실행 시 리전 수 | 7개 | 6개 |
| 행 수 (목표 40,000 이상) | 83,194 | 83,189 |
| RowCounter | 성공 | 성공 |
| 복제 수 검사 | Success | Success |
| IoTps | 없음 (30분 미만) | 없음 (30분 미만) |

행 수가 4만보다 많은 이유는 PR4에서 설명한 Kit의 추가 insert와 워밍업 데이터 유지 동작 때문입니다.

- Run 2 이후 HMaster가 자동으로 리전을 이동해 worker 1·2·3에 각각 1·3·2개가 배치됐습니다.
- 이동 후 다시 RowCounter를 실행해 83,189행을 확인했습니다.
- 실제 테이블의 HDFS 검사 결과는 HEALTHY, 평균 복제 수 2.0이며 미복제·누락·손상 블록은 없었습니다.
- worker를 2 → 3개로 늘릴 때 기존 컨테이너는 유지되고 worker 3만 추가됐습니다.
- 분할 기준을 32 → 16 MiB로 바꿔 worker를 재생성해도 기존 HBase 행과 HDFS 파일이 유지됐습니다.
- 2개/3개 worker의 기본 검사와 잘못된 분할 값·저장 폴더 중복 사용 거부를 확인했습니다.

Kit 원본 파일 170개가 일치하는 것을 확인했습니다. 설정 덮어쓰기와 Kit가 직접 생성하는 workload 파일은 비교에서 제외했습니다.
로그는 Git에서 제외되는 `logs/pr5/`에 보관합니다.

동적 JAR 로딩을 끈 뒤 같은 Kit를 다시 실행했습니다.
해당 HDFS 탐색 경고는 기존 16회에서 0회로 줄었으며, Run 1·2에서 각각 83,197행·83,195행을 조회했습니다.
두 Run 모두 RowCounter와 복제 수 검증을 통과했습니다. 재검증 로그는 `logs/pr5/kit-dynamic-jars-disabled.log`입니다.

## 확인된 사항

- **PR4 문제의 해결 범위**: 초기 분할은 여전히 `truncate`로 사라지지만, 실행 중 자동 분할과 여러 worker로의 배치를 확인했습니다. 시작부터 여러 worker가 부하를 나눠 받는 것을 보장하지는 않습니다.
- **분할과 분산에는 시간이 필요**: 분할 기준은 저장 파일 크기이며 즉시 분할을 보장하지 않습니다. HMaster의 기본 균형 조정 주기는 5분입니다. 시스템 테이블도 조정 대상이므로 대상 테이블의 리전 수만 균등하지는 않을 수 있습니다.
- **설정 변경 시 주의**: 복제 수 2를 위해 worker는 최소 2개를 사용합니다. 분할 기준 변경은 worker를 재생성하므로 Kit 종료 후 적용합니다. worker 축소 시 안전한 데이터 이전은 구현하지 않았습니다.
- **저장 공간**: 모든 컨테이너는 한 EC2의 자원을 공유합니다. 프로젝트 이름을 유지해야 기존 저장 경로를 재사용하며, `down -v`는 데이터를 삭제합니다.
- **검증의 한계**: 30분 미만의 기능 테스트이므로 공식 IoTps 결과는 아닙니다.

## 이후 진행

Kit 코드와 행 키 구조를 유지하고, 현재 구성을 기준으로 IoT workload에 맞는 DB 설정을 비교합니다.
worker 수 → 분할 크기 → 쓰기 버퍼(MemStore)·읽기 캐시 → 압축·파일 병합(compaction) 순으로 조정합니다.
한 번에 한 항목씩 바꾸며 처리량, 읽기·쓰기 지연시간, worker별 CPU·메모리·디스크 사용량을 확인합니다.
현재 16 MiB는 분할 확인용 값이며 최적값은 아닙니다. 분할 크기 실험에서는 함께 바뀌는 flush 기준도 기록합니다.

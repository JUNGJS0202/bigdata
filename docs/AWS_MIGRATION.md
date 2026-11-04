# AWS 이전 체크리스트

로컬 저장소는 로컬 리허설용 값으로 유지합니다. AWS EC2 한 대에서 측정할 때 아래 항목을 반영합니다.
바꾼 값은 `DISCLOSURE.md`에도 함께 반영합니다.

## 1. 인스턴스와 호스트

| 항목 | 할 일 |
|---|---|
| 아키텍처 | amd64(Windows), ARM64(Mac, PR5) 모두 키트 스모크 실행을 통과했습니다. Graviton(ARM64)은 저렴하지만 Hadoop 네이티브 라이브러리가 없어 short-circuit read를 쓸 수 없습니다 |
| Docker | Docker Engine 27.x + Compose v2.17 이상 (`additional_contexts: service:` 사용) |
| 보안 그룹 | 인바운드는 SSH만 허용합니다. 웹 UI 포트는 `127.0.0.1`에 묶여 있으므로 SSH 터널로 접속합니다 |
| EBS | master 1개 + worker마다 1개 + driver/로그용 1개. worker끼리 EBS를 공유하면 복제본 2벌이 같은 매체에 놓입니다(규격 2.2) |

## 2. Compose 오버라이드 (`compose.aws.yaml` 새로 작성)

로컬 `compose.yaml`은 그대로 두고 오버라이드 파일로 덮어씁니다.

```sh
docker compose -f compose.yaml -f compose.aws.yaml up -d --build
```

```yaml
services:
  master:
    mem_limit: <값>
    cpuset: "<SUT 코어>"
    ulimits: { nofile: 65536 }
    volumes:
      - /srv/bigdata/master:/data                 # master용 EBS
  worker:
    scale: <worker 수>
    command: ["worker", "<분할 MiB>", "<flush MiB>"]   # 4절 참고
    mem_limit: <값>
    cpuset: "<SUT 코어>"
    ulimits: { nofile: 65536 }
    volumes:
      - /srv/bigdata/worker-root:/data            # 아래 마운트 구조 참고
  driver:
    mem_limit: <값>
    cpuset: "<driver 코어>"
```

**worker별 EBS 분리.** worker는 `/data/workers/<worker 이름>`을 데이터 폴더로 씁니다(`prepare-worker.sh`).
호스트에서 worker 이름별 폴더마다 EBS를 하나씩 마운트한 뒤 상위 폴더를 bind하면 됩니다.
Docker bind mount는 하위 마운트까지 함께 보여 줍니다.

```
/srv/bigdata/worker-root/workers/bigdata-hbase-worker-1   ← EBS #1
/srv/bigdata/worker-root/workers/bigdata-hbase-worker-2   ← EBS #2
/srv/bigdata/worker-root/workers/bigdata-hbase-worker-3   ← EBS #3
```

- 위 마운트는 컨테이너를 띄우기 전에 완료해야 합니다.
- `cpuset`은 서비스 단위라서 worker 복제본들은 같은 코어 집합을 함께 씁니다. worker별로 코어를 나눌 수는 없습니다.
- 마운트 후 `df`로 worker별 경로가 서로 다른 장치인지 확인합니다.

## 3. JVM 힙

`HBASE_HEAPSIZE`는 HMaster와 RegionServer에 똑같이 적용됩니다. AWS에서는 역할별로 나눕니다.

| 파일 | 추가할 설정 | 비고 |
|---|---|---|
| `config/hbase/hbase-env.sh` | `HBASE_REGIONSERVER_OPTS="-Xmx<값>"`, `HBASE_MASTER_OPTS="-Xmx<값>"` | 뒤에 오는 `-Xmx`가 우선합니다 |
| `config/hadoop/hadoop-env.sh` | `HADOOP_NAMENODE_OPTS`, `HADOOP_DATANODE_OPTS`의 `-Xmx` | |
| `compose.yaml` 오버라이드 | master `JVMFLAGS` (ZooKeeper) | |

- master 컨테이너: ZooKeeper + NameNode + HMaster 힙의 합이 `mem_limit` 안에 들어가야 합니다.
- worker 컨테이너: DataNode + RegionServer 힙의 합에 여유분을 더한 값이 `mem_limit`입니다.

## 4. 리전 분할과 flush (`compose.yaml` worker `command`)

로컬 값인 16 MiB 분할, 8 MiB flush는 작은 데이터로 분할을 빨리 확인하기 위한 값입니다.
AWS 데이터량에서는 리전이 수천 개로 늘어나므로 다시 계산합니다.

```
분할 크기 ≈ Run당 데이터량 ÷ (RegionServer 수 × RegionServer당 목표 리전 수)
Run당 데이터량 ≈ (워밍업 + 측정) 레코드 수 × 행 크기 × 1   (복제 전 크기)
```

- 행 크기는 예비 실행 후 `hdfs dfs -du -s /hbase/data/default/usertable` ÷ 행 수 ÷ 2(복제)로 실측합니다.
- RegionServer당 목표 리전 수는 수십 개 수준으로 잡습니다.
- 분할 크기가 작을수록 부하가 빨리 퍼지지만 리전과 compaction이 늘어납니다. 보고서에 이 트레이드오프를 적습니다.
- flush 크기는 세 번째 인자로 지정합니다. 생략하면 분할 크기의 절반, 최대 64 MiB입니다. RegionServer 힙을 키웠다면 기본값 128 MiB 근처를 검토합니다.
- 분할된 리전은 HMaster의 균형 조정(기본 5분 주기)이 옮깁니다. 측정 중 리전 이동이 일어날 수 있으니 모니터링으로 확인합니다.

## 5. 키트 파라미터 (`config/driver/Benchmark_Parameters.sh`)

| 항목 | 로컬 | AWS에서 |
|---|---|---|
| `DATABASE_RECORDS_COUNT` | 40,000 | 예비 실행으로 처리량 T(레코드/초)를 잰 뒤 `T × 1800 × 여유` 이상. 4장의 스케일 팩터 규칙과 맞는지 확인 |
| `WARMUP_RECORDS_COUNT` | 40,000 | 워밍업도 1800초 이상이어야 지표가 나옵니다 |
| `NUM_INSTANCES_PER_CLIENT` | 4 | 원본 40을 검토. 인스턴스마다 JVM 1개 |
| `NUM_THREADS_PER_INSTANCE` | 10 | 변경 금지 |

**인스턴스 JVM 힙.** 키트 스크립트로는 JVM 옵션을 넘길 수 없습니다. 인스턴스 JVM은 각자 컨테이너 메모리의 1/4까지 힙을 잡을 수 있으므로, 40개를 띄우면 driver 메모리가 부족해질 수 있습니다.
필요하면 driver 환경변수 `JAVA_TOOL_OPTIONS=-Xmx<값>`으로 제한합니다. 이때 ssh 세션에도 전달되도록 `start-driver.sh`의 `/etc/environment` 목록에 추가해야 하고, 이 값도 공시 대상입니다.

## 6. 디스크 용량

워밍업 데이터가 지워지지 않으므로 Run마다 레코드 수 × 2가 쌓입니다.

```
필요 용량 ≈ (워밍업 + 측정) 레코드 수 × 행 크기 × 복제 2 × compaction 여유 2
```

WAL과 `oldWALs`도 일시적으로 공간을 차지합니다. EBS 처리량(gp3 기본 125 MiB/s)이 병목이 되지 않는지 예비 실행에서 확인합니다.

## 7. 측정 전에 끝내야 할 SUT 보강

| 항목 | 상태 |
|---|---|
| HMaster 기동 전 DataNode 대기 | 반영됨 (`start-node.sh`) |
| master·worker `ulimits.nofile: 65536` | 미반영 (2절 오버라이드에 포함) |
| Apache 바이너리 체크섬 검증 | 반영됨. 공식 SHA-512 고정, 압축 해제 전 검증 (`images/base/apache.sha512`, `install-apache.sh`) |
| HBase `lib/`의 Hadoop jar를 2.7.7로 맞춤 | 반영됨. 기존 2.5.1 모듈을 설치된 2.7.7로 연결하고 빌드 중 실제 실행 버전 확인 (`align-hadoop.sh`). 검증 상세는 `PR7.md` |
| 모니터링 (Prometheus, Grafana, exporter) | 미반영 |

## 8. 측정 순서

1. 빌드 후 `bash scripts/smoke-test.sh`로 기본 동작 확인
2. `hdfs dfs -df -h`, `df -h`로 worker별 EBS가 따로 잡혔는지 확인
3. 작은 레코드 수로 키트 스모크 실행
4. 예비 실행으로 처리량과 행 크기 실측 → 4·5·6절의 값 확정 → `DISCLOSURE.md` 갱신
5. 예비 실행 중 `bash scripts/cluster-status.sh`로 리전이 여러 worker에 퍼지는지 확인
6. 측정 실행 (설정 변경은 Run 1 시작 전까지만)
7. 실행이 끝날 때마다 결과 회수: `docker compose cp driver:/opt/tpcx-iot/TPCx-IoT-result-Records.log` 와 `/opt/tpcx-iot/logs`. 같은 폴더에 git 커밋 해시와 `config/` 사본을 함께 보관
8. `hdfs fsck /hbase` HEALTHY와 복제 수 2 확인

## 9. 보고서에 적을 한계

- EC2 한 대 구성이라 노드 장애와 실제 네트워크 비용이 반영되지 않습니다.
- 키트의 `truncate`가 사전 분할을 지우므로, 각 Run은 리전 1개로 시작해 자동 분할에 의존합니다.
- 측정 중 HMaster의 리전 이동이 처리량과 지연 시간에 영향을 줄 수 있습니다.
- 키트의 센서 수(160)와 규격의 센서 수(200)가 다릅니다. 충돌 시 키트가 우선합니다(규격 2.1.2).
- RowCounter는 YARN 없이 driver에서 로컬 모드로 실행됩니다.

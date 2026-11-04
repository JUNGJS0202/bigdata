# AWS 이전 시 변경 사항

로컬 `main`의 값은 그대로 두고, AWS 측정 브랜치에서 아래 항목을 바꿉니다.
바꾼 값은 `DISCLOSURE.md`에도 반영합니다.

## 1. AWS 환경 준비

| 항목 | 변경 내용 |
|---|---|
| 인스턴스 | amd64와 ARM64(Graviton) 모두 동작 확인됨. Graviton은 Hadoop 네이티브 라이브러리가 없어 short-circuit read 사용 불가 |
| Docker | Docker Engine 27.x + Compose v2.17 이상 |
| 보안 그룹 | 인바운드는 SSH만 허용 |
| EBS | master 1개, worker마다 1개, Prometheus·로그용 1개. worker끼리 EBS를 공유하지 않음(복제본 2벌이 같은 매체에 놓이지 않도록) |
| EBS 마운트 | 아래 경로에 각각 마운트한 뒤 컨테이너를 띄움 |

```
/srv/bigdata/master                                       ← master용 EBS
/srv/bigdata/worker-root/workers/bigdata-hbase-worker-1   ← worker 1용 EBS
/srv/bigdata/worker-root/workers/bigdata-hbase-worker-2   ← worker 2용 EBS
/srv/bigdata/worker-root/workers/bigdata-hbase-worker-3   ← worker 3용 EBS
/srv/bigdata/prometheus                                   ← Prometheus용 EBS
```

worker는 `/data/workers/<worker 이름>`을 데이터 폴더로 씁니다. 상위 폴더 하나만 bind하면 하위 마운트(EBS)까지 함께 보입니다.

## 2. 새로 만들 파일: `compose.aws.yaml`

로컬 `compose.yaml` 위에 덮어씁니다. 실행은 `docker compose -f compose.yaml -f compose.aws.yaml --profile monitoring up -d --build`.

```yaml
services:
  master:
    mem_limit: <값>
    cpuset: "<SUT 코어>"
    environment:
      JVMFLAGS: -Xmx<ZooKeeper 힙>
    volumes:
      - /srv/bigdata/master:/data
  worker:
    scale: <worker 수>
    command: ["worker", "<분할 MiB>", "<flush MiB>"]
    mem_limit: <값>
    cpuset: "<SUT 코어>"
    volumes:
      - /srv/bigdata/worker-root:/data
  driver:
    mem_limit: <값>
    cpuset: "<driver 코어>"
  prometheus:
    cpuset: "<모니터링 코어>"
    volumes:
      - /srv/bigdata/prometheus:/prometheus
  grafana:
    cpuset: "<모니터링 코어>"
  node-exporter:
    cpuset: "<모니터링 코어>"
    command: [--path.procfs=/host/proc, --path.sysfs=/host/sys, --path.rootfs=/rootfs]
    volumes:
      - /:/rootfs:ro
  cadvisor:
    cpuset: "<모니터링 코어>"
```

`cpuset`은 서비스 단위라서 worker 복제본들은 같은 코어 집합을 함께 씁니다.

## 3. 수정할 파일

| 파일 | 항목 | 로컬 값 | AWS에서 |
|---|---|---|---|
| `config/hbase/hbase-env.sh` | RegionServer·HMaster 힙 | `HBASE_HEAPSIZE=768` (공통) | `HBASE_REGIONSERVER_OPTS`, `HBASE_MASTER_OPTS`의 기존 `-javaagent` 뒤에 `-Xmx<값>`을 각각 추가 |
| `config/hadoop/hadoop-env.sh` | NameNode·DataNode 힙 | `HADOOP_HEAPSIZE=512` (공통) | `HADOOP_NAMENODE_OPTS`, `HADOOP_DATANODE_OPTS`의 기존 `-javaagent` 뒤에 `-Xmx<값>`을 각각 추가 |
| `config/driver/Benchmark_Parameters.sh` | `DATABASE_RECORDS_COUNT` | 40,000 | 4절 계산값 |
| 〃 | `WARMUP_RECORDS_COUNT` | 40,000 | 4절 계산값 (워밍업도 1800초 이상) |
| 〃 | `NUM_INSTANCES_PER_CLIENT` | 4 | 원본 40 검토 |
| `config/prometheus/prometheus.yml` | `scrape_interval` | 15s | 필요하면 5~10s |
| 〃 | worker 이름 목록 | worker-1~6 | worker 7개 이상이면 추가 |
| `.env` | `GRAFANA_ADMIN_PASSWORD` | admin | 새 비밀번호 |

- 힙의 합은 컨테이너 `mem_limit` 안에 들어가야 합니다. master는 ZooKeeper + NameNode + HMaster, worker는 DataNode + RegionServer입니다.
- 키트 인스턴스를 40개로 늘려 driver 메모리가 부족하면 driver에 `JAVA_TOOL_OPTIONS=-Xmx<값>`을 넣습니다. ssh 세션에도 전달되도록 `scripts/start-driver.sh`의 `/etc/environment` 목록에 `JAVA_TOOL_OPTIONS`를 추가해야 합니다.

## 4. 값 계산 기준

예비 실행으로 처리량과 행 크기를 먼저 실측합니다.

```
레코드 수     ≥ 처리량(레코드/초) × 1800초 × 여유          ← 4장의 스케일 팩터 규칙도 확인
행 크기       ≈ hdfs dfs -du -s /hbase/data/default/usertable ÷ 행 수 ÷ 2(복제)
Run당 데이터량 ≈ (워밍업 + 측정) 레코드 수 × 행 크기
분할 크기     ≈ Run당 데이터량 ÷ (RegionServer 수 × RegionServer당 목표 리전 수 수십 개)
flush 크기    ≈ RegionServer 힙에 맞춰 64~128 MiB
EBS 용량      ≈ Run당 데이터량 × 복제 2 × compaction 여유 2 (WAL 공간 별도)
```

## 5. 배포본 검증 (feature/wrapup에 반영됨)

| 항목 | 구현 | 상태 |
|---|---|---|
| Apache 바이너리 체크섬 | `images/base/apache.sha512`, `install-apache.sh` | 공식 SHA-512 고정, 캐시 사용 시에도 압축 해제 전 검증 |
| HBase Hadoop 라이브러리 | `images/base/align-hadoop.sh` | 2.5.1 모듈을 설치된 2.7.7로 연결하고 빌드 중 실행 버전 확인 |

검증 기록은 [DEPENDENCY_VALIDATION.md](DEPENDENCY_VALIDATION.md)를 참고합니다.

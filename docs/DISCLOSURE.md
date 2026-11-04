# 설정 변경 공시

TPCx-IoT 규격 2.4·6.4에 따라 기본값에서 바꾼 설정을 모두 공시합니다.
모든 변경은 Run 1 시작 전에 적용하며, Run 사이에는 바꾸지 않습니다.
기본값은 Hadoop 2.7.7, HBase 1.2.12, ZooKeeper 3.4.14의 배포본 설정 파일과 소스 기준입니다.

현재 값은 로컬 리허설 기준입니다. AWS 측정에서 값이 바뀌면 이 문서를 갱신합니다(`AWS_MIGRATION.md` 참고).

## 1. TPCx-IoT 키트

키트의 Java 코드와 셸 스크립트는 수정하지 않았습니다(규격 2.1.3).
아래 파라미터 파일만 `config/driver/Benchmark_Parameters.sh`의 수정본으로 덮어씁니다.

| 항목 | 기본값 | 변경값 | 변경 이유 |
|---|---|---|---|
| `NUM_CLIENTS` | 3 | 1 | 드라이버 1대 구성 |
| `NUM_INSTANCES_PER_CLIENT` | 40 | 4 | 로컬 메모리 한도. 인스턴스마다 JVM 1개 |
| `DATABASE_RECORDS_COUNT` | 18,000,000,000 | 40,000 | 로컬 스모크 실행 |
| `WARMUP_RECORDS_COUNT` | 18,000,000,000 | 40,000 | 로컬 스모크 실행 |
| `DATABASE_CLIENT` | timechodb | hbase12 | 대상 DB(HBase 1.2)의 YCSB 바인딩 |
| `USER` | timechodb | root | 컨테이너 실행 사용자 |
| `client_driver_host_list.txt` | tpcxiotclient1~3 | driver | 드라이버 호스트 이름 |

`NUM_THREADS_PER_INSTANCE=10`은 규격 요구에 따라 바꾸지 않았습니다.

## 2. HDFS

| 설정 | 기본값 | 변경값 | 위치 | 변경 이유 |
|---|---|---|---|---|
| `fs.defaultFS` | `file:///` | `hdfs://master:9000` | `core-site.xml` | NameNode 주소 |
| `dfs.replication` | 3 | 2 | `hdfs-site.xml` | 규격 2.2 최소 2중 복제 |
| `dfs.namenode.name.dir` | `hadoop.tmp.dir` 하위 | `/data/hdfs/name` | `hdfs-site.xml` | 영속 볼륨에 메타데이터 저장 |
| `dfs.datanode.data.dir` | `hadoop.tmp.dir` 하위 | `/data/workers/<worker 이름>/hdfs` | `hdfs-site.xml`, `prepare-worker.sh` | worker별 전용 데이터 폴더 |
| `dfs.datanode.hostname` | 없음 | worker 이름 | `prepare-worker.sh` | worker를 고유 이름으로 등록 |
| `dfs.permissions.enabled` | true | false | `hdfs-site.xml` | 단일 사용자(root) 환경에서 권한 검사 생략 |
| `dfs.namenode.datanode.registration.ip-hostname-check` | true | false | `hdfs-site.xml` | Docker 네트워크의 역방향 DNS 불일치로 DataNode 등록이 거부되는 것을 방지 |
| `dfs.client.use.datanode.hostname` | false | true | `hdfs-site.xml` | IP 대신 이름으로 DataNode 접속 (컨테이너 재생성 시 IP 변경) |
| `dfs.datanode.use.datanode.hostname` | false | true | `hdfs-site.xml` | 위와 같음 (DataNode 간 복제) |
| `HADOOP_HEAPSIZE` | 1000 MB | 512 MB | `hadoop-env.sh` | NameNode·DataNode 힙. 로컬 메모리 한도 |
| `HADOOP_NAMENODE_OPTS` | 없음 | `-javaagent:…jmx_prometheus_javaagent.jar=7072:…` | `hadoop-env.sh` | 모니터링 지표 노출 (8절) |
| `HADOOP_DATANODE_OPTS` | 없음 | `-javaagent:…jmx_prometheus_javaagent.jar=7074:…` | `hadoop-env.sh` | 모니터링 지표 노출 (8절) |

## 3. HBase

| 설정 | 기본값 | 변경값 | 위치 | 변경 이유 |
|---|---|---|---|---|
| `hbase.rootdir` | `${hbase.tmp.dir}/hbase` | `hdfs://master:9000/hbase` | `hbase-site.xml` | HDFS에 데이터 저장 |
| `hbase.cluster.distributed` | false | true | `hbase-site.xml` | 분산 모드 |
| `hbase.zookeeper.quorum` | localhost | master | `hbase-site.xml` | ZooKeeper 위치 |
| `hbase.master.hostname` | 없음 | master | `hbase-site.xml` | 고정 이름으로 등록 |
| `hbase.regionserver.hostname` | 없음 | worker 이름 | `hbase-site.xml` (시작 시 치환) | 역방향 DNS로 같은 서버가 다른 이름으로 중복 등록되는 것을 방지 |
| `HBASE_MANAGES_ZK` | true | false | `hbase-env.sh` | ZooKeeper를 별도 프로세스로 실행 |
| `HBASE_HEAPSIZE` | 미지정 (JVM 기본값) | 768 MB | `hbase-env.sh` | HMaster·RegionServer 공통 힙. 로컬 메모리 한도 |
| `HBASE_MASTER_OPTS` | 미지정 | `-javaagent:…jmx_prometheus_javaagent.jar=7073:…` | `hbase-env.sh` | 모니터링 지표 노출 (8절) |
| `HBASE_REGIONSERVER_OPTS` | 미지정 | `-javaagent:…jmx_prometheus_javaagent.jar=7075:…` | `hbase-env.sh` | 모니터링 지표 노출 (8절) |
| `hbase.regionserver.region.split.policy` | `IncreasingToUpperBoundRegionSplitPolicy` | `ConstantSizeRegionSplitPolicy` | `prepare-worker.sh` (worker) | 키트의 `truncate`가 사전 분할을 지우므로, 크기 기준 자동 분할로 리전을 여러 worker에 나눔 |
| `hbase.hregion.max.filesize` | 10 GiB | 16 MiB | `compose.yaml` worker 2번째 인자 | 로컬의 작은 데이터량에서도 분할이 일어나도록 함 |
| `hbase.hregion.max.filesize.jitter` | 0.25 | 0 | `prepare-worker.sh` | 분할 기준을 무작위 변동 없이 고정 |
| `hbase.hregion.memstore.flush.size` | 128 MiB | 8 MiB (분할 기준의 절반) | `prepare-worker.sh`, `compose.yaml` worker 3번째 인자(선택) | 분할 기준보다 먼저 flush되도록 함. 작은 힙 기준 |

HMaster의 균형 조정 주기(`hbase.balancer.period`, 300000 ms)는 바꾸지 않았습니다.
측정 중 자동 분할과 균형 조정은 규격 2.4가 허용하는 자동 변경입니다.

## 4. ZooKeeper

| 설정 | 기본값 | 변경값 | 위치 | 변경 이유 |
|---|---|---|---|---|
| `maxClientCnxns` | 60 | 100 | `zoo.cfg` | 키트 인스턴스·RegionServer의 동시 접속 여유 |
| `dataDir` | 샘플 설정 `/tmp/zookeeper` | `/data/zk` | `zoo.cfg` | 영속 볼륨에 저장 |
| 힙 (`JVMFLAGS`) | 미지정 (JVM 기본값) | 256 MB | `compose.yaml` master | 로컬 메모리 한도 |
| `SERVER_JVMFLAGS` | 미지정 | `-javaagent:…jmx_prometheus_javaagent.jar=7071:…` | `compose.yaml` master | 모니터링 지표 노출 (8절) |

## 5. 로그

| 설정 | 기본값 | 변경값 | 위치 | 변경 이유 |
|---|---|---|---|---|
| `log4j.properties` | 배포본 기본 파일 (콘솔 + 파일 appender) | 콘솔 appender만, 출력 대상 `System.err` | `config/hadoop/`, `config/hbase/` | 컨테이너 로그로 수집. 키트가 stderr에서 RowCounter 결과를 읽으므로 기본 출력 대상과 같게 유지 |

## 6. 드라이버 (SUT 밖, 클라이언트 설정)

driver 컨테이너의 HBase 클라이언트 설정에만 적용합니다. SUT 설정은 바뀌지 않습니다.

| 설정 | 기본값 | 변경값 | 위치 | 변경 이유 |
|---|---|---|---|---|
| `fs.defaultFS` (driver의 `hbase-site.xml`) | core-site 값 (`hdfs://master:9000`) | `file:///` | `start-driver.sh` | YARN이 없어 RowCounter가 MapReduce 로컬 모드로 실행되는데, Hadoop 2.7의 jar 경로 처리 때문에 HDFS에서 로컬 jar를 찾다 실패하는 문제를 피함. 복제 수 검사(`hadoop fs`)는 계속 HDFS를 사용 |
| `hbase.use.dynamic.jars` | true | false | `start-driver.sh` | 키트 바인딩에 HDFS 구현이 없어 추가 JAR 탐색 시 경고 발생. 추가 JAR를 사용하지 않음 |
| `hbase12-binding/conf/hbase-site.xml` | 없음 | SUT와 같은 HBase 설정 배치 | `start-driver.sh` | 키트 런처가 이 폴더를 클래스패스에 넣으며, 없으면 ZooKeeper 주소가 localhost가 됨 |
| `log4j.logger.org.apache.hadoop.mapred.Task` (driver만) | INFO 상속 | WARN | `start-driver.sh` | Hadoop 2.7의 작업별 `ROWS=` 출력으로 Kit가 여러 값을 읽는 문제 방지. Job의 최종 합계와 WARN·ERROR는 유지 |

## 7. 컨테이너 자원

| 항목 | 값 | 위치 |
|---|---|---|
| master | 메모리 3 GiB (ZooKeeper + NameNode + HMaster), 파일 핸들 65536 | `compose.yaml` |
| worker | 3개, 각 메모리 2 GiB (DataNode + RegionServer), 파일 핸들 65536 | `compose.yaml` |
| driver | 메모리 2 GiB, 파일 핸들 65536 | `compose.yaml` |
| 기반 이미지 | `eclipse-temurin:8-jdk-jammy` (Ubuntu 22.04, OpenJDK 8) | `images/base/Dockerfile` |

파일 핸들 한도는 HDFS·HBase가 HFile, WAL, 블록 파일, 소켓을 많이 열기 때문에 높였습니다.

## 8. 모니터링

모니터링 컨테이너는 SUT 밖이며 `--profile monitoring`으로 켤 때만 실행됩니다.
SUT 안에서 도는 것은 각 JVM에 붙인 jmx_exporter 에이전트뿐입니다. 에이전트는 Prometheus가 요청할 때만 JMX 값을 읽어 응답합니다.

| 구성 요소 | 버전 | 위치 | 비고 |
|---|---|---|---|
| jmx_exporter (Java 에이전트) | 1.7.0, SHA-256 검증 | `images/base/Dockerfile`, `config/jmx/jmx-exporter.yaml` | ZooKeeper 7071, NameNode 7072, HMaster 7073, DataNode 7074, RegionServer 7075. 리전별 지표(`sub=Regions`)는 수집하지 않음 |
| Prometheus | v3.13.4 | `config/prometheus/prometheus.yml` | 수집 주기 15초, 보관 15일 |
| Grafana | 12.4.13 | `config/grafana/` | 대시보드 `TPCx-IoT Overview` 자동 등록 |
| node-exporter | v1.12.1 | `compose.yaml` | 호스트 지표 |
| cAdvisor | v0.60.6 | `compose.yaml` | 컨테이너별 지표. 런타임 `/run/containerd`와 Docker 소켓(`/docker.sock`)을 읽기 전용으로 마운트. `--docker=unix:///docker.sock` 사용 |

## 9. 배포본 검증과 Hadoop 라이브러리

- Hadoop 2.7.7·HBase 1.2.12·ZooKeeper 3.4.14의 공식 SHA-512를 `images/base/apache.sha512`에 고정합니다. 다운로드 캐시를 재사용할 때도 압축 해제 전에 검증합니다.
- HBase 배포본의 Hadoop 2.5.1 실행 모듈 13개를 설치된 Hadoop 2.7.7의 대응 JAR로 연결합니다. 실행 클래스가 없는 `hadoop-client-2.5.1.jar`는 검사 후 제거합니다.
- master·worker와 driver의 HBase CLI에 같은 공통 이미지 변경을 적용합니다. Kit의 독립된 binding JAR는 변경하지 않습니다.
- 이유와 공식 체크섬 출처, 검증 결과는 `DEPENDENCY_VALIDATION.md`에 기록합니다.

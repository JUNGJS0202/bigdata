# 설정 변경 공시

TPCx-IoT 규격 2.4·6.4에 따라 기본값에서 바꾼 설정을 모두 공시합니다.
모든 변경은 Run 1 시작 전에 적용하며, Run 사이에는 바꾸지 않습니다.
기본값은 Hadoop 2.7.7, HBase 1.2.12, ZooKeeper 3.4.14의 배포본 설정 파일과 소스 기준입니다.

맨 위 AWS 표가 실험에 실제로 적용한 값입니다. 그 아래 절의 표는 저장소 설정 파일의 기본값이고, AWS 실행에서는 `compose.aws.yaml`·`.env.aws`·실험 파일이 이를 덮어씁니다(AWS 표에 표시). 환경은 [AWS_ARCHITECTURE.md](AWS_ARCHITECTURE.md), 실험은 [AWS_EXPERIMENTS.md](AWS_EXPERIMENTS.md).

## AWS M7i 8xlarge 적용값 (확장성 실험, weak scaling)

| 항목 | AWS 적용값 |
|---|---|
| 인스턴스·worker | M7i 8xlarge 32 vCPU / 128 GiB, worker 2·4·6개 (실험별) |
| 컨테이너 메모리 한도 | master 8g, worker 각 12g(모든 실험 동일), driver 24g, Prometheus 2g, Grafana 512m, node-exporter 256m, cAdvisor 512m |
| CPU | `.env.aws`의 호스트별 SMT 코어 집합; SUT 22 / driver 8 / 모니터링 2 vCPU 권장. SUT 안에서 CFS 쿼터 master 2, worker 각 3(모든 실험 동일) |
| 데몬 heap (Xms/Xmx) | NN 1g/2g, DN 512m/1g, HM 1g/2g, RS 6g/6g, ZK 256m/512m; 기존 JMX 유지 |
| driver | JAVA_TOOL_OPTIONS=-Xms256m -Xmx1g, SSH 전달; CLI 명시 옵션은 우선 가능 |
| Kit | clients=1, threads=10. JVM 수·워밍업·측정 레코드 수는 실험 파일(`experiments/*.env`) 값. 측정 레코드 = worker당 레코드 × worker 수. 실제 값은 각 결과의 `kit/Benchmark_Parameters.sh` |
| 리전 / flush | 실험 파일의 `AWS_SPLIT_MIB` / `AWS_FLUSH_MIB` (weak scaling 세 구성은 같은 값) |
| 복제·디스크 | 복제 2; master 및 worker 6개 각각 독립 EBS(gp3 3000 IOPS / 125 MiB/s, 동일), 결과·모니터링 EBS; Kit 전체 작업본 영속화 |
| 모니터링 | scrape 10s, node-exporter 호스트 rootfs 추가, 관리자 비밀번호 필수 |

실험마다 실제 적용값(컨테이너 자원, JVM 명령행, 키트 파라미터, EBS 볼륨 ID, 인스턴스 정보)은 결과 폴더의 `meta/`와 `kit/Benchmark_Parameters.sh`에 자동으로 기록됩니다. 성능 결과나 규격 인증을 주장하지 않습니다.


## 1. TPCx-IoT 키트

키트의 Java 코드와 셸 스크립트는 수정하지 않았습니다(규격 2.1.3).
아래 파라미터 파일만 `config/driver/Benchmark_Parameters.sh`의 수정본으로 덮어씁니다.

| 항목 | 기본값 | 변경값 | 변경 이유 |
|---|---|---|---|
| `NUM_CLIENTS` | 3 | 1 | 드라이버 1대 구성 |
| `NUM_INSTANCES_PER_CLIENT` | 40 | 4 | 기본값. AWS 실험은 실험 파일 값(12) |
| `DATABASE_RECORDS_COUNT` | 18,000,000,000 | 40,000 | 기본값(스모크). AWS는 실험 파일의 `RECORDS_PER_WORKER` × 6 |
| `WARMUP_RECORDS_COUNT` | 18,000,000,000 | 40,000 | 기본값(스모크). AWS는 실험 파일의 `RECORDS_PER_WORKER` × 6 |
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
| `HADOOP_HEAPSIZE` | 1000 MB | 512 MB | `hadoop-env.sh` | CLI 기본 힙. 데몬 힙은 AWS 표(역할별 OPTS) |
| `HADOOP_NAMENODE_OPTS` | 없음 | `-javaagent:…jmx_prometheus_javaagent.jar=7072:…` | `hadoop-env.sh` | 모니터링 지표 노출 (jmx_exporter 1.7.0) |
| `HADOOP_DATANODE_OPTS` | 없음 | `-javaagent:…jmx_prometheus_javaagent.jar=7074:…` | `hadoop-env.sh` | 모니터링 지표 노출 (jmx_exporter 1.7.0) |

## 3. HBase

| 설정 | 기본값 | 변경값 | 위치 | 변경 이유 |
|---|---|---|---|---|
| `hbase.rootdir` | `${hbase.tmp.dir}/hbase` | `hdfs://master:9000/hbase` | `hbase-site.xml` | HDFS에 데이터 저장 |
| `hbase.cluster.distributed` | false | true | `hbase-site.xml` | 분산 모드 |
| `hbase.zookeeper.quorum` | localhost | master | `hbase-site.xml` | ZooKeeper 위치 |
| `hbase.master.hostname` | 없음 | master | `hbase-site.xml` | 고정 이름으로 등록 |
| `hbase.regionserver.hostname` | 없음 | worker 이름 | `hbase-site.xml` (시작 시 치환) | 역방향 DNS로 같은 서버가 다른 이름으로 중복 등록되는 것을 방지 |
| `HBASE_MANAGES_ZK` | true | false | `hbase-env.sh` | ZooKeeper를 별도 프로세스로 실행 |
| `HBASE_HEAPSIZE` | 미지정 (JVM 기본값) | 768 MB | `hbase-env.sh` | CLI 기본 힙. 데몬 힙은 AWS 표(역할별 OPTS) |
| `HBASE_MASTER_OPTS` | 미지정 | `-javaagent:…jmx_prometheus_javaagent.jar=7073:…` | `hbase-env.sh` | 모니터링 지표 노출 (jmx_exporter 1.7.0) |
| `HBASE_REGIONSERVER_OPTS` | 미지정 | `-javaagent:…jmx_prometheus_javaagent.jar=7075:…` | `hbase-env.sh` | 모니터링 지표 노출 (jmx_exporter 1.7.0) |
| `hbase.regionserver.region.split.policy` | `IncreasingToUpperBoundRegionSplitPolicy` | `ConstantSizeRegionSplitPolicy` | `prepare-worker.sh` (worker) | 키트의 `truncate`가 사전 분할을 지우므로, 크기 기준 자동 분할로 리전을 나누고 HMaster balancer가 여러 worker에 분산 |
| `hbase.hregion.max.filesize` | 10 GiB | 16 MiB | `compose.yaml` worker 2번째 인자 | 기본값. AWS는 실험 파일의 `AWS_SPLIT_MIB`(1024 MiB) |
| `hbase.hregion.max.filesize.jitter` | 0.25 | 0 | `prepare-worker.sh` | 분할 기준을 무작위 변동 없이 고정 |
| `hbase.hregion.memstore.flush.size` | 128 MiB | 8 MiB (분할 기준의 절반) | `prepare-worker.sh`, `compose.yaml` worker 3번째 인자(선택) | 분할 기준보다 먼저 flush되도록 함. 작은 힙 기준 |

HMaster의 균형 조정 주기(`hbase.balancer.period`, 300000 ms)는 바꾸지 않았습니다.
측정 중 자동 분할과 균형 조정은 규격 2.4가 허용하는 자동 변경입니다.

## 4. ZooKeeper

| 설정 | 기본값 | 변경값 | 위치 | 변경 이유 |
|---|---|---|---|---|
| `maxClientCnxns` | 60 | 100 | `zoo.cfg` | 키트 인스턴스·RegionServer의 동시 접속 여유 |
| `dataDir` | 샘플 설정 `/tmp/zookeeper` | `/data/zk` | `zoo.cfg` | 영속 볼륨에 저장 |
| 힙 (`JVMFLAGS`) | 미지정 (JVM 기본값) | 256 MB | `compose.yaml` master | 기본값. AWS는 512 MB(`compose.aws.yaml`) |
| `SERVER_JVMFLAGS` | 미지정 | `-javaagent:…jmx_prometheus_javaagent.jar=7071:…` | `compose.yaml` master | 모니터링 지표 노출 (jmx_exporter 1.7.0) |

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

| 항목 | 기본값 | 변경값 | 위치 | 변경 이유 |
|---|---|---|---|---|
| master 메모리 상한 | 없음 | 3 GiB (ZooKeeper + NameNode + HMaster) | `compose.yaml` | 기본값. AWS 값은 위 AWS 표 |
| worker 수 / 메모리 상한 | — | 3개 / 각 2 GiB (DataNode + RegionServer) | `compose.yaml` | 기본값. AWS 값은 위 AWS 표 |
| driver 메모리 상한 | 없음 | 2 GiB | `compose.yaml` | 기본값. AWS 값은 위 AWS 표 |
| 파일 핸들 한도 (`ulimits.nofile`) | Docker 기본값 | 65536 (master, worker, driver) | `compose.yaml` | HDFS·HBase가 HFile, WAL, 블록 파일, 소켓을 많이 엶 |

## 8. 배포본 구성 변경

| 항목 | 기본값 | 변경값 | 위치 | 변경 이유 |
|---|---|---|---|---|
| HBase `lib/`의 Hadoop JAR | HBase 1.2.12 배포본에 포함된 Hadoop 2.5.1 (13개 + `hadoop-client`) | 설치된 Hadoop 2.7.7 JAR로 교체(심볼릭 링크), 클래스 없는 `hadoop-client-2.5.1.jar` 제거 | `images/base/align-hadoop.sh` | HDFS 2.7.7 클러스터와 클라이언트 버전 일치 (HBase 가이드 권고). master·worker·driver 공통 |

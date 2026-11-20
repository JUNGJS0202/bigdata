# TPCx-IoT 클러스터 아키텍처

이 문서는 저장소의 설계와 구축 내용을 한곳에 모은 자료입니다. 프로젝트 인수인계서의 내용도 함께 담았습니다.
보고서 작성 시 필요한 부분을 골라 정리하는 것을 전제로, 결정의 근거와 검증 기록까지 가능한 한 모두 남깁니다.
실행 방법은 `RUN_GUIDE.md`, AWS 환경과 실험은 `AWS_ARCHITECTURE.md`·`AWS_EXPERIMENTS.md`, 공시 대상 설정은 `DISCLOSURE.md`에 있습니다.

## 1. 실행 환경 결정

| 결정 | 내용 | 근거 |
|---|---|---|
| 로컬 리허설 | Docker Desktop에서 같은 Compose 구성으로 구축·검증 | 비용 없이 반복 가능. 팀원 PC(Windows amd64, Mac ARM64) 양쪽에서 동작 확인 |
| AWS 측정 | EC2 **한 대**에서 같은 Compose 구성 사용 | 구성이 단순하고, 같은 vCPU 기준 비용은 여러 대와 비슷. `cpuset`으로 SUT·driver·모니터링 코어를 나누고 DataNode마다 별도 EBS를 붙여 보완 |
| EKS 미사용 | Kubernetes를 쓰지 않음 | 파드 자동 재시작이 규격의 "실행 중 재시작 금지"(2.3)와 충돌하고 학습 비용이 큼 |

EC2 한 대 구성은 노드 장애와 실제 네트워크 비용을 반영하지 못합니다. 이 점은 보고서의 한계로 명시합니다(10절).

## 2. 설계에 영향을 준 규격 조항

| 조항 | 내용 | 설계 반영 |
|---|---|---|
| 2.1.2 | 규격과 TPC 제공 코드가 충돌하면 코드가 우선 | 키트 동작(센서 160종, `truncate` 등)을 그대로 따름 |
| 2.1.3 | 키트 Java 코드 수정 금지. 셸 스크립트는 OS·스토리지 차이를 수용하는 경미한 수정만 허용 | 키트 원본은 읽기 전용 마운트. 바꾸는 것은 파라미터 파일과 키트 밖의 설정뿐. 원본 파일 170개 일치 확인(PR5, PR8) |
| 2.2 | 데이터는 비휘발성 매체에 최소 2중 복제 | `dfs.replication=2`, WAL 유지. worker별 데이터 폴더, AWS에서는 worker별 EBS |
| 2.2 | 데이터셋은 센서 200종 | 키트 HBase 바인딩은 160종. 2.1.2에 따라 키트를 따르고 차이를 기록 |
| 2.3 | Run 사이 설정·튜닝 변경 금지. 수동 개입이 필요한 오류가 나면 무효 | 모든 컨테이너 재시작 없음(`restart` 기본값 `no`). 프로세스 하나가 죽으면 컨테이너가 종료되어 드러남 |
| 2.4 | 수동 튜닝은 Run 1 시작 전에만, 전부 공시. 단계 사이의 자동 변경은 허용 | 설정은 `config/`에서만 바꾸고 `DISCLOSURE.md`에 기록. HBase 자동 분할·균형 조정은 자동 변경에 해당 |
| 3.1 | 별도 장비의 드라이버는 SUT 밖 | driver 컨테이너 분리. AWS에서는 코어도 분리 |
| 6.4 | 기본값에서 바꾼 모든 사용자 조정 파라미터 공시 | `DISCLOSURE.md` |
| (키트) | 측정 실행 또는 워밍업이 1800초 미만이면 IoTps를 내지 않음 | 로컬 스모크 실행은 지표 없음이 정상. AWS에서 레코드 수를 실측 기반으로 정함 |

## 3. 전체 구조

### 3.1 구성도

```
┌──────────────────────── Docker 네트워크 bigdata-hbase_default ─────────────────────────┐
│                                                                                        │
│  [SUT]                                                                                 │
│  master ─ ZooKeeper :2181 (jmx :7071)                                                  │
│           NameNode  :9000, 웹 :50070 (jmx :7072)                                         │
│           HMaster   :16000, 웹 :16010 (jmx :7073)                                        │
│                ▲ heartbeat, 메타데이터                                                    │
│  worker-1..N ─ DataNode :50010 (jmx :7074) ◀──── 블록 복제 2벌 ────▶ 다른 worker의 DataNode │
│                RegionServer :16020 (jmx :7075)                                         │
│                ▲ 읽기·쓰기 (리전 위치는 ZooKeeper·hbase:meta로 찾은 뒤 직접 접속)               │
│  [SUT 밖]       │                                                                       │
│  driver ─ TPCx-IoT 키트 (YCSB 기반 인스턴스 JVM N개 × 스레드 10), HBase·Hadoop CLI          │
│                                                                                        │
│  [SUT 밖, --profile monitoring]                                                         │
│  prometheus :9090 ── 15초마다 수집 ──▶ jmx 7071~7075, node-exporter :9100, cadvisor :8080 │
│  grafana :3000 ── PromQL ──▶ prometheus                                                │
└────────────────────────────────────────────────────────────────────────────────────────┘
  노트북(호스트)에는 127.0.0.1의 50070, 16010, 9090, 3000만 노출
```

### 3.2 컨테이너

| 컨테이너 | 이미지 | 프로세스 | SUT | 메모리 상한 | 데이터 |
|---|---|---|---|---|---|
| master | `bigdata-hbase:local` | ZooKeeper, NameNode, HMaster | O | 3 GiB | `master-data` 볼륨 (`/data/hdfs/name`, `/data/zk`) |
| worker × N (기본 3) | `bigdata-hbase:local` | DataNode, RegionServer | O | 각 2 GiB | `workers-data` 볼륨 안의 `/data/workers/<worker 이름>/hdfs` |
| driver | `bigdata-driver:local` (base 상속) | sshd, 키트 실행 시 인스턴스 JVM | X | 2 GiB | 컨테이너 안 `/opt/tpcx-iot` (키트 작업본, 로그) |
| prometheus | `prom/prometheus:v3.13.4` | 수집·저장 | X | 512 MiB | `prometheus-data` |
| grafana | `grafana/grafana:12.4.13` | 대시보드 | X | 256 MiB | `grafana-data` |
| node-exporter | `prom/node-exporter:v1.12.1` | 호스트 지표 | X | 128 MiB | — |
| cadvisor | `ghcr.io/google/cadvisor:v0.60.6` | 컨테이너 지표 | X | 256 MiB | — |

master·worker·driver는 파일 핸들 한도 65536을 씁니다. 컨테이너 이름은 Compose가 `bigdata-hbase-<서비스>-<번호>`로 붙입니다.

### 3.3 역할을 이렇게 묶은 이유

- **master에 메타데이터 서비스 세 개**: NameNode(파일 → 블록 위치), HMaster(리전 → RegionServer 배치), ZooKeeper(살아 있는 서버, 마스터 선출)는 모두 메타데이터만 다룹니다. 클라이언트는 리전 위치를 한 번 찾은 뒤 RegionServer와 직접 통신하므로, HMaster는 읽기·쓰기 경로에 없습니다. master 하나로도 처리량의 병목이 되지 않습니다. 이 묶음은 규격 6장의 샘플 구성(Head Node의 NoSQL Master + worker data nodes)과 같은 형태입니다.
- **worker에 DataNode와 RegionServer를 함께**: HDFS는 쓰는 쪽이 DataNode이기도 하면 첫 복제본을 자기 노드에 둡니다. RegionServer가 쓰는 HFile·WAL의 한 벌이 같은 worker에 남아 데이터 지역성(data locality)이 생깁니다.
- **driver 분리**: 규격 3.1의 SUT 경계. 부하 생성기가 측정 대상의 자원을 빼앗지 않게 합니다.
- **모니터링 별도 컨테이너**: 드라이버에 넣으면 부하 생성과 수집이 같은 CPU·메모리 한도를 나눠 써서 측정을 오염시키고, `cpuset`으로 코어를 나눌 수도 없습니다. node-exporter·cAdvisor는 호스트 경로와 Docker 소켓이 필요해 키트 컨테이너에 넣기도 부적절합니다.

설계는 처음에 NameNode·HMaster를 별도 컨테이너로 두는 5개 안에서 출발했다가, 위 4역할 구조로 확정했습니다. worker 수는 PR5에서 고정 2개에서 `scale`로 바꿨습니다.

## 4. 기술 스택

| 구성 요소 | 버전 | 선택 이유 |
|---|---|---|
| 베이스 이미지 | `eclipse-temurin:8-jdk-jammy` (Ubuntu 22.04 + OpenJDK 8) | HBase 1.2·Hadoop 2.7이 Java 8 기준. amd64·arm64 모두 제공 |
| 컨테이너 | Docker Engine 27.x 이상 + Compose v2.17 이상 | 로컬과 AWS에서 같은 구성 재사용. `additional_contexts: service:` 사용 |
| DBMS | HBase 1.2.12 | 규격이 명시한 1.2.1과 같은 마이너 라인의 마지막 패치(2019년 6월 EOL). 키트에 HBase 1.2 바인딩(`hbase12`, 클라이언트 `hbase-shaded-client-1.2.5`)이 있음 |
| 분산 저장소 | Hadoop HDFS 2.7.7 | HBase 1.2와 흔히 쓰던 조합 |
| 코디네이션 | ZooKeeper 3.4.14 | HBase 1.2 클라이언트와 같은 3.4 계열. HBase가 관리하지 않도록 분리(`HBASE_MANAGES_ZK=false`) |
| 벤치마크 | TPCx-IoT 키트 2.1.2 | 규격 버전과 일치. 키트 jar는 Java 7(class 51)로 컴파일되어 Java 8에서 실행 |
| 모니터링 | jmx_exporter 1.7.0, Prometheus v3.13.4, Grafana 12.4.13, node-exporter v1.12.1, cAdvisor v0.60.6 | 버전 고정(`latest` 금지). jmx_exporter는 Java 8 지원 확인(바이트코드 class 52 이하, README "Java 8+") |

Apache 배포본 3개는 공식 SHA-512를 저장소에 고정해 압축 해제 전에 검증하고, jmx_exporter jar는 릴리스의 SHA-256으로 검증합니다.

## 5. 컴포넌트별 설계

### 5.1 공통 이미지 (`images/base/`)

1. `install-apache.sh`: Hadoop·HBase·ZooKeeper를 받아 `apache.sha512`와 대조한 뒤 압축 해제. BuildKit 캐시를 재사용할 때도 매번 검사하고, 불일치하면 빌드를 멈춤
2. `align-hadoop.sh`: HBase 1.2.12 배포본에 들어 있는 Hadoop 2.5.1 JAR 13개를 설치된 2.7.7 JAR로 심볼릭 링크하고, 클래스가 없는 `hadoop-client-2.5.1.jar`는 검사 후 제거. 빌드 중 `hbase org.apache.hadoop.util.VersionInfo`가 `Hadoop 2.7.7`인지 확인. HBase 가이드의 "HBase에 포함된 Hadoop JAR를 클러스터 버전과 맞추라"는 권고를 따름
3. jmx_exporter jar 설치
4. 역할은 실행 인자(`command: [master]`, `[worker, <분할 MiB>, <flush MiB>]`)로 구분하고 `scripts/start-node.sh`가 해당 프로세스를 띄움

같은 이미지를 master·worker가 쓰고, driver는 이 이미지를 상속합니다.

### 5.2 설정 관리

- `config/`를 모든 컨테이너에 읽기 전용(`/config`)으로 마운트합니다. 설정은 이미지에 굽지 않습니다.
- 컨테이너마다 달라야 하는 값은 시작 스크립트가 `/run/hbase-conf`, `/run/hadoop-conf`에 복사한 뒤 치환합니다. 예: `hbase-site.xml`의 `__HOSTNAME__`을 컨테이너 이름으로, worker의 DataNode 데이터 경로와 `dfs.datanode.hostname`.
- 설정 변경은 `config/`에서만 하고 컨테이너 안에서 직접 수정하지 않습니다. 기본값에서 바꾼 값은 `DISCLOSURE.md`에 기록합니다.

### 5.3 master

기동 순서(`scripts/start-node.sh`):

1. NameNode 메타데이터가 없으면 포맷
2. NameNode, ZooKeeper 시작
3. 9000(NameNode)과 2181(ZooKeeper) 포트가 열릴 때까지 대기
4. **살아 있는 DataNode가 `dfs.replication`(2)개 이상이 될 때까지 대기**
5. HMaster 시작

4번이 없으면 첫 기동 때 HMaster가 DataNode 없이 `hbase.version`을 HDFS에 쓰다 실패하고 종료하는 경쟁 조건이 있었습니다(PR6에서 해결). 재기동 시에는 NameNode가 safe mode일 동안 HMaster가 기다리도록 되어 있습니다.

헬스체크는 HDFS 웹(50070), HBase 웹(16010), ZooKeeper `ruok` 응답을 봅니다.

### 5.4 worker

- **수 조절**: `compose.yaml`의 `scale`로 정합니다(기본 3). worker를 추가하면 같은 이미지와 설정으로 컨테이너만 늘어납니다. 복제 수 2 때문에 최소 2개가 필요하고, 3개 이상이면 DataNode 하나가 죽어도 복제본을 다시 채울 여유가 생깁니다.
- **이름**: `scale`로 만든 컨테이너는 호스트 이름이 고정되지 않습니다. `prepare-worker.sh`가 Docker 내장 DNS(127.0.0.11)의 역방향 조회로 `bigdata-hbase-worker-N` 이름을 얻고, 그 이름이 자기 IP로 다시 해석되는지 확인한 뒤 DataNode·RegionServer를 그 이름으로 등록합니다. 고정 목록인 `regionservers` 파일은 쓰지 않습니다.
- **데이터 폴더**: 공유 볼륨 `workers-data` 안의 `/data/workers/<worker 이름>`을 쓰고, `flock`으로 같은 폴더를 두 컨테이너가 동시에 쓰지 못하게 잠급니다. 같은 이름으로 재생성되면 기존 데이터를 다시 씁니다.
- **자동 분할**: 8절.

### 5.5 driver

- **이미지**: base 상속 + python2(키트 런처가 Python 2 문법), openssh, clustershell, bc, 시스템 정보 수집 도구. Ubuntu 22.04에 `python-is-python2` 패키지가 없어 `python` 링크를 직접 만듭니다. 키트가 배포본 모드로 동작해 Maven은 필요 없습니다.
- **키트 처리**: `./kit/TPCx-IoT_Tools_v2.1.2`를 `/kit-src`에 읽기 전용으로 마운트하고, 시작할 때 `/opt/tpcx-iot`로 복사합니다. 키트가 자기 폴더에 `logs/`, `confFiles/`를 만들기 때문입니다. 중복 압축본인 `target.zip`은 제외합니다. 키트는 이미지에 넣지 않습니다(라이선스, 용량).
- **파라미터**: `config/driver/`의 파일이 같은 이름의 키트 파일을 덮어씁니다(`Benchmark_Parameters.sh`, `client_driver_host_list.txt`). `clush-groups.cfg`는 clush 설정으로 따로 씁니다.
- **HBase 접속 설정**: 키트 런처는 `<binding>/conf`를 클래스패스 맨 앞에 넣습니다. 여기에 `hbase-site.xml`이 없으면 ZooKeeper 주소가 localhost가 되므로 `hbase12-binding/conf/`에 배치합니다.
- **SSH**: `TPCx-IoT-master.sh`는 드라이버가 한 대여도 `scp`, `clush`로 자기 자신에게 접속합니다. driver 안에서 sshd를 실행하고 root 키 쌍을 만들어 자기 자신을 등록합니다. 비밀번호 로그인은 끄고 포트는 외부에 열지 않습니다. ssh 세션은 Docker `ENV`를 물려받지 않으므로 `PATH`, `JAVA_HOME` 등을 `/etc/environment`로 전달합니다.
- **클라이언트 설정 보정** (driver만, SUT 설정은 그대로. 근거는 `DISCLOSURE.md` 6절):
  - `fs.defaultFS=file:///` (driver의 `hbase-site.xml`): RowCounter 로컬 모드 실패 우회
  - `hbase.use.dynamic.jars=false`: 바인딩의 HDFS 추가 JAR 탐색 경고 제거
  - `log4j.logger.org.apache.hadoop.mapred.Task=WARN`: 작업별 `ROWS=` 중복 출력 방지

### 5.6 모니터링

- **수집 방식**: Prometheus가 15초마다 각 대상의 `/metrics`를 읽어 오는 pull 방식입니다. 대상 12개: master의 JVM 3개, worker 3개 × (DataNode, RegionServer), node-exporter, cAdvisor, Prometheus 자신.
- **jmx_exporter**: 각 JVM 안에 `-javaagent`로 넣습니다(ZooKeeper 7071, NameNode 7072, HMaster 7073, DataNode 7074, RegionServer 7075). **역할별 변수**(`HADOOP_NAMENODE_OPTS`, `HADOOP_DATANODE_OPTS`, `HBASE_MASTER_OPTS`, `HBASE_REGIONSERVER_OPTS`, ZooKeeper `SERVER_JVMFLAGS`)에만 넣습니다. `HADOOP_OPTS`, `HBASE_OPTS`에 넣으면 `hdfs dfsadmin`, `hbase shell`, RowCounter 같은 CLI도 같은 포트를 열다 실패합니다. env 파일은 여러 번 읽혀도 중복되지 않게 대입식으로 씁니다.
- **리전별 지표 제외**: HBase는 리전마다 지표를 내므로 리전 수만큼 시계열이 늘어납니다. `sub=Regions`를 제외하고 RegionServer 단위 `regionCount`로 분포를 봅니다.
- **worker 식별**: Prometheus가 worker 컨테이너 이름(`bigdata-hbase-worker-1`~`6`)을 DNS로 찾고, 그 이름을 `node`·`instance` 라벨로 붙입니다. 없는 이름은 대상에서 빠집니다.
- **cAdvisor**: Docker가 containerd 이미지 저장소를 쓰면 cAdvisor는 containerd 소켓에서도 컨테이너 정보를 읽습니다. `/run/containerd`와 Docker 소켓(`/docker.sock`)을 따로 마운트합니다(Mac에서 `/var/run` 전체 마운트로는 소켓이 전달되지 않음). 읽기 전용 마운트도 Docker API 제어 권한을 막지 못하므로 신뢰하는 이미지에만 줍니다.
- **Grafana**: 데이터 소스와 대시보드 `TPCx-IoT Overview`(클러스터 상태, RegionServer별 부하, HDFS, 컨테이너, JVM, 호스트)를 자동 등록합니다.
- **켜고 끄기**: `profiles: [monitoring]`. 메모리 상한을 약 1.1 GiB 더 씁니다.
- **Docker Desktop의 한계**: 호스트·컨테이너 지표는 PC가 아니라 Docker 내부 VM 기준입니다.

### 5.7 종료 순서

`scripts/stop-cluster.sh`:

1. driver 중지
2. `hbase master stop`으로 HBase 클러스터 종료. HMaster가 모든 RegionServer에 리전 이동 없이 flush 후 종료를 지시
3. HMaster와 모든 RegionServer 프로세스가 끝날 때까지 대기. 이 동안 DataNode·NameNode·ZooKeeper는 계속 실행
4. 컨테이너 중지로 HDFS·ZooKeeper·모니터링을 내림. master·worker는 코드 0으로 종료

`docker compose stop`만 쓰면 worker들이 동시에 내려가면서 RegionServer가 개별 종료로 처리되고(리전 재배치 시도), 먼저 꺼진 DataNode 때문에 다른 RegionServer의 flush가 막혀 종료 유예 시간(60초)을 넘기고 강제 종료(exit 137)될 수 있었습니다.
`start-node.sh`는 HBase 프로세스가 코드 0으로 끝나도 HDFS·ZooKeeper를 바로 내리지 않고 컨테이너 중지를 기다립니다. 다른 프로세스가 먼저 끝나거나 비정상 종료하면 실패(1)로 처리합니다.
처음 버전(PR9)은 RegionServer가 끝나면 그 worker의 DataNode도 바로 내렸습니다. 리전이 한 worker에 몰린 상태(11-08 실행)에서는 다른 worker들이 먼저 내려가면서 Docker DNS에서 이름까지 사라져, 마지막 RegionServer가 flush 중 복제 파이프라인을 만들지 못하고(`UnresolvedAddressException`) 코드 1로 끝났습니다. 그래서 HBase 전체가 끝난 뒤에 HDFS를 내리도록 바꿨습니다.

## 6. 데이터 흐름

### 6.1 쓰기 (키트 insert 한 건)

1. driver의 인스턴스 JVM이 ZooKeeper(master)에 `hbase:meta` 위치를 묻고, meta에서 row key가 속한 리전과 담당 RegionServer를 찾습니다. 결과는 캐시하므로 이후에는 생략합니다.
2. 담당 RegionServer(worker)에 직접 씁니다.
3. RegionServer는 WAL을 HDFS에 append합니다. 복제 수 2이므로 자기 worker의 DataNode와 다른 worker의 DataNode로 파이프라인 전송하고, 마지막 DataNode의 ack가 돌아와야 완료입니다(HBase 1.x 기본은 `hflush`: 두 DataNode의 메모리까지 보장).
4. MemStore에 넣고 응답합니다.
5. MemStore가 flush 크기에 도달하면 HFile로 HDFS에 기록되고, HFile이 쌓이면 compaction으로 합쳐집니다.

데이터 한 건이 디스크에 WAL 2벌, HFile 2벌로 기록되고 compaction이 다시 쓰므로, 실제 디스크 쓰기량은 키트 입력량의 몇 배입니다. AWS에서 EBS 처리량이 병목 후보인 이유입니다.

### 6.2 조회

키트는 같은 센서의 5초 구간 두 개를 조회합니다(규격 2.2: 현재 구간과, 그 이전 1800초 안의 임의 구간). row key가 `<클라이언트 ID>:<센서>:<타임스탬프>`이므로 같은 센서의 연속 구간은 같은 리전 범위 안의 scan이 됩니다. 키트는 row key의 타임스탬프와 HBase 셀의 기록 시각을 모두 조건에 씁니다.

### 6.3 row key

키트 `TPCx-IoT-instances.sh`가 `client=<드라이버 호스트 이름><인스턴스 번호>`를 넘깁니다. driver 호스트 이름이 `driver`이므로 키는 `driver1:...` ~ `driverN:...`으로 시작합니다. 키 타임스탬프는 레코드를 만들 때마다 100ms씩 증가합니다.

## 7. 키트 실행 흐름

`./TPCx-IoT-master.sh Hbase`(driver 안)가 수행하는 일:

| 단계 | 내용 | 관련 컨테이너 |
|---|---|---|
| 1 | Cluster Validation Suite: `clush -a`로 노드 시스템 정보 수집. 판정 없음. 컨테이너 안에서는 `dmidecode`, `selinux` 등이 에러를 내는 것이 정상 | driver |
| 2 | `usertable`이 없으면 `rhel` 기준 41개 리전으로 생성 | driver → HMaster |
| 3 | 레코드 수를 드라이버 수로 나눈 workload 파일을 만들어 각 드라이버에 `scp` | driver |
| 4 | Run 1, Run 2 반복: `truncate` → 60초 대기 → 워밍업 → 측정 실행 | driver → RegionServer |
| 5 | 복제 수 검사: `hadoop fs -stat %r .../.regioninfo` 결과가 2 이상 | driver → NameNode |
| 6 | 행 수 검사: `hbase ... RowCounter usertable`(MapReduce 로컬 모드)의 `ROWS=`가 목표 레코드 수 이상 | driver → RegionServer |
| 7 | 측정·워밍업이 1800초 이상이면 IoTps = 레코드 수 ÷ 측정 시간 | driver |

- 워밍업 뒤 테이블 비우기는 키트에서 주석 처리되어 있어, 측정 실행은 워밍업 데이터 위에 쌓입니다.
- 인스턴스마다 설정 작업량의 약 4% 많은 행을 insert합니다(관측값, 키트 jar 내부 동작). 그래서 4만 건 설정에서 행 수가 약 83,190입니다.
- 키트의 비교 구문은 행 수가 빈 값이거나 숫자가 아니어도 Success를 출력할 수 있습니다. 판정할 때 숫자가 실제로 찍혔는지 확인해야 합니다.

## 8. 리전 분할 설계

### 8.1 문제

- 키트는 테이블을 41개 리전으로 만들지만 분할 기준이 `rhel12`~`rhel90` 같은 TPC 참조 시스템의 호스트 이름이라, 우리 키(`driver1:...`)와 맞지 않습니다.
- 더 근본적으로 키트가 매 Run 시작 시 `truncate 'usertable'`을 실행하는데, HBase 1.2.12 셸의 `truncate`는 분할 경계를 유지하지 않습니다(`admin.rb`: `truncateTable(..., false)`). 사전 분할이 첫 Run 전에 사라집니다.
- 로컬 스모크 데이터(약 90 MB)는 HBase 기본 정책의 첫 분할 기준(리전 1개일 때 약 256 MiB)보다 작아, 끝까지 리전 1개로 남았습니다(PR4, `number of splits:1`). 모든 쓰기가 RegionServer 하나로 몰립니다.

### 8.2 결정

키트를 수정하지 않고(2.1.3), 크기 기준 자동 분할로 실행 중 리전이 나뉘게 합니다(PR5).

- `hbase.regionserver.region.split.policy = ConstantSizeRegionSplitPolicy`
- `hbase.hregion.max.filesize` = worker 실행 인자(로컬 16 MiB), 무작위 변동(`jitter`) 0
- `hbase.hregion.memstore.flush.size` = 분할 기준의 절반(최대 64 MiB) 또는 세 번째 인자

분할된 리전은 처음에 같은 RegionServer에 남고, HMaster의 균형 조정(기본 5분 주기)이 다른 worker로 옮깁니다. 자동 분할과 균형 조정은 규격 2.4가 허용하는 자동 변경입니다.

### 8.3 결과와 한계

- 로컬에서 리전이 6~8개로 나뉘었습니다(PR5, PR7). 실행 후 worker들에 1·3·2개로 배치되었습니다(PR5).
- 10초 정도의 짧은 실행에서는 분산이 실행이 끝난 뒤에 일어났습니다. 측정 중 분산은 보장되지 않으며, 30분 실행에서는 측정 도중 리전 이동이 지연에 영향을 줄 수 있습니다. 모니터링의 RegionServer별 쓰기 요청·리전 수로 확인합니다.
- **16 MiB는 로컬 확인용 값입니다.** AWS 데이터량에서는 리전이 수천 개로 늘어 MemStore가 잘게 쪼개지고, 작은 HFile과 compaction이 폭증하고, 측정 중 분할이 계속 일어납니다. AWS에서는 `분할 크기 ≈ Run당 데이터량 ÷ (RegionServer 수 × RegionServer당 목표 리전 수 수십 개)`로 다시 정합니다. 분할 크기가 클수록 초반에 RegionServer 하나가 혼자 쓰기를 받는 구간이 길어지는 트레이드오프가 있습니다.


## 9. 완료 기준과 검증 결과

### 9.1 완료 기준

| # | 기준 | 결과 |
|---|---|---|
| 1 | 모든 컨테이너가 재시작 없이 떠 있음 | 충족. 재시작 정책 없음, `docker compose ps`로 확인 |
| 2 | HDFS DataNode 정상 | 충족. worker 수만큼 등록(`hdfs dfsadmin -report`, Grafana Live DataNode) |
| 3 | HBase RegionServer 정상 | 충족. `status`: 3 servers, 0 dead |
| 4 | 복제본이 서로 다른 DataNode에 나뉨 | 충족. `fsck` HEALTHY, 평균 복제 2.0, 복제 부족·손상 0 |
| 5 | 작은 스케일 팩터로 키트가 Data Check까지 끝나고 결과 생성 | 충족. Run 1·2 복제 수·행 수 검사 Success(숫자 확인) |
| 6 | Grafana에 호스트·컨테이너·HBase 지표 표시 | 충족. RegionServer별 리전 수·쓰기 요청, 컨테이너 9개 지표 |

### 9.2 검증 이력

| 날짜 | 환경 | 내용 | 결과 |
|---|---|---|---|
| 11-01 | Mac ARM64 | PR1: master 1 + worker 2, HBase 저장·조회, HDFS 복제 | 통과 |
| 11-02 | Windows amd64 | PR4: 키트 스모크(4만 건, 인스턴스 4) | 83,192 / 83,191행, 리전 1개 |
| 11-03 | Mac ARM64 | PR5: worker 3, 분할 16 MiB | 83,194 / 83,189행, 리전 7 / 6개, 실행 후 1·3·2 배치 |
| 11-03 | Windows amd64 | PR6: 볼륨 초기화 후 smoke-test | HEALTHY, 복제 2.0, DataNode 3 |
| 11-04 | Windows amd64 | PR7: 모니터링 켠 상태 키트 스모크 | 83,195 / 83,193행, 리전 8개, 에이전트 포트 충돌 없음 |
| 11-03~04 | Mac ARM64 | PR8: 체크섬, Hadoop 2.7.7 정렬, 모니터링 병합 검증 | 83,189행, `ROWS=` 한 개, Prometheus 대상 12개 UP |

모두 짧은 기능 검증이며 IoTps 성능 측정이 아닙니다. 로컬 처리량(인스턴스당 약 680~1,130 ops/s)은 worker 수, 분할 정책, 모니터링 여부가 실행마다 달라 비교에 쓰지 않습니다.

## 10. 한계와 가정

- **단일 장비**: 로컬은 PC 한 대, AWS는 EC2 한 대입니다. 노드 장애와 실제 네트워크 비용이 반영되지 않습니다.
- **로컬 내구성**: 로컬에서는 worker 볼륨이 같은 디스크에 있어, 2중 복제가 서로 다른 매체를 뜻하지 않습니다. WAL의 `hflush`는 두 DataNode 메모리까지만 보장하므로 같은 PC의 정전에는 두 벌이 함께 사라질 수 있습니다. AWS에서는 worker별 EBS로 보완합니다.
- **Docker Desktop**: 호스트·컨테이너 지표가 내부 VM 기준이고, 디스크 지표 일부가 나오지 않을 수 있습니다.
- **키트와 규격의 차이**: 센서 160종(규격 200종). 매 Run의 `truncate`로 사전 분할이 사라져 자동 분할에 의존합니다.
- **RowCounter**: YARN 없이 driver에서 MapReduce 로컬 모드로 실행합니다.
- **분할 값**: 16 MiB는 로컬 확인용입니다.
- **모니터링 영향**: jmx_exporter는 SUT JVM 안에서 돕니다. 영향은 아직 측정하지 않았으며 AWS에서 켠 실행과 끈 실행을 비교할 계획입니다.
- **셸 스크립트 수정 범위**: 키트 셸 스크립트는 수정하지 않았습니다. 분할 기준 수정 등 셸 스크립트를 바꾸는 선택지는 2.1.3의 경미한 수정 범위인지 판단이 필요해 택하지 않았습니다.
- **WAL 내구성 옵션**: HBase 1.x의 `FSYNC_WAL`은 `SYNC_WAL`과 같게 동작하는 것으로 알고 있어(1.2 javadoc 기준, 재확인 필요) 바꾸지 않았습니다.


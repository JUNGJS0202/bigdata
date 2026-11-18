# M7i 8xlarge AWS 실행 구성

> **현재 기준 문서**: 환경 구성은 [AWS_SETUP.md](AWS_SETUP.md), 실험 실행·결과 보존은 [AWS_EXPERIMENTS.md](AWS_EXPERIMENTS.md)를 따릅니다.
> 확장성 실험(weak scaling)을 위해 다음이 바뀌었습니다: worker 2~6개, worker당 CPU 쿼터 3·메모리 12g 고정(`AWS_WORKER_CPUS`, `AWS_WORKER_MEMORY`),
> master CPU 쿼터 2, 분할·flush 크기와 키트 레코드 수는 실험 파일(`experiments/*.env`)에서 지정, worker EBS 6개를 처음부터 연결.
> 이 문서는 초기 구성(worker 4 × 16g)의 기록으로 남깁니다.

`aws/main`의 AWS 예비 측정 구성이다. 인스턴스는 **m7i.8xlarge (32 vCPU, 128 GiB), Ubuntu 22.04 amd64**, worker 4개로 시작한다. Kit 원본 Java/셸 코드는 변경하지 않는다. 아직 AWS 실측 전이며, 현재 레코드 수는 정식 측정 시간이나 규격 적합성을 보장하지 않는다.

## 변경 내역

| 파일 | 변경 |
|---|---|
| `compose.aws.yaml` | master 8g, worker 4×16g, driver 24g, Prometheus 2g, Grafana 512m, node-exporter 256m, cAdvisor 512m; EBS bind mount; 호스트별 cpuset 필수; ZooKeeper Xmx512m |
| `config/hbase/hbase-env.sh` | 기존 JMX 유지, HMaster Xms1g/Xmx2g, RegionServer Xms6g/Xmx6g |
| `config/hadoop/hadoop-env.sh` | 기존 JMX 유지, NameNode Xms1g/Xmx2g, DataNode Xms512m/Xmx1g |
| `config/driver/Benchmark_Parameters.sh` | JVM 4→8, 워밍업·측정 각각 4만→1000만; 클라이언트 1개·스레드 10 유지 |
| `scripts/start-driver.sh` | JAVA_TOOL_OPTIONS를 SSH 세션에 전달 |
| `config/prometheus/prometheus.yml` | scrape 15s→10s; worker 1~6 대상 유지 |
| `.env.aws.example`, `.gitignore` | CPU 배정·worker 수·메모리·비밀번호 템플릿, 실제 `.env.aws` 제외 |
| `scripts/aws.sh`, `scripts/aws-preflight.py` | AWS Compose 문맥 통일; 시작 전 CPU·메모리·마운트 확인; 기존 정상 종료·스모크 스크립트 연결 |
| `docs/AWS_MIGRATION.md`, `docs/DISCLOSURE.md` | AWS 적용값 링크와 공시, 행 크기 계산 수정 |

worker의 리전 분할 기준은 2048 MiB, flush는 128 MiB다. HDFS 복제 2 유지. 공통 HBASE_HEAPSIZE=768 / HADOOP_HEAPSIZE=512는 CLI 기본값으로 남기고 데몬별 옵션으로 힙을 덮어쓴다. driver JAVA_TOOL_OPTIONS는 Xms256m/Xmx1g이며, Kit 런처나 CLI의 명시적 옵션이 우선할 수 있어 실제 프로세스를 확인한다.

컨테이너 메모리 한도 합계는 99.25 GiB다. 남은 공간은 호스트 여유이며 메모리를 미리 예약하는 것은 아니다. worker의 16 GiB에는 7 GiB의 데몬 힙 외 직접 버퍼·비힙·파일 캐시 공간이 포함된다.

**공유 config 파일도 AWS 값으로 바뀌었으므로 이 브랜치에서 기본 compose.yaml만으로 로컬 실행하지 않는다.** 모든 AWS 명령은 아래 래퍼를 사용한다. `main` 브랜치는 변경하지 않는다.

## 1. AWS 호스트와 EBS 준비

On-Demand로 시작한다. 보안 그룹 인바운드는 본인 IP의 SSH만 허용한다. Docker Engine/Compose BuildKit과 Python 3, util-linux, git를 설치한다. Compose v2.17 이상이 필요하며 Docker/Compose 실제 버전을 결과와 함께 기록한다.

초기 EBS 제안(모두 gp3, 3000 IOPS / 125 MiB/s):

| 용도 | 초기 용량 | 마운트 |
|---|---:|---|
| 루트 / Docker 이미지 | 100 GiB | `/` |
| master | 50 GiB | `/srv/bigdata/master` |
| worker 1~4 | 각각 200 GiB | `/srv/bigdata/worker-root/workers/bigdata-hbase-worker-1` ~ `-4` |
| 결과·모니터링 | 100 GiB | `/srv/bigdata/observability` |

200 GiB는 예비 실행용 용량이다. 실전 데이터량, WAL, compaction 공간을 계산한 뒤 확장한다. EBS별 성능뿐 아니라 인스턴스 전체 EBS 한도도 관찰한다. EBS 분리는 독립 물리 호스트 장애 대응과 같지 않다.

AWS 콘솔에서 볼륨을 같은 AZ에 생성·연결한 뒤 `lsblk -f`, `lsblk -o NAME,SIZE,MODEL,SERIAL`로 볼륨 ID를 확인한다. **이 저장소는 자동 포맷하지 않는다.** 새 빈 볼륨임을 확인한 경우에만 ext4 등으로 초기화한다. 기존 파일시스템은 포맷하지 않는다. `/etc/fstab`에 UUID로 각 마운트를 등록하고 실제 마운트한 뒤 진행한다. `/dev/nvme...` 번호는 재부팅 시 바뀔 수 있으므로 번호를 고정해 의존하지 않는다.

```bash
sudo mkdir -p /srv/bigdata/observability/{kit-work,prometheus,grafana}
sudo chown 65534:65534 /srv/bigdata/observability/prometheus
sudo chown 472:472 /srv/bigdata/observability/grafana
```

위 디렉터리 생성은 **EBS 마운트 후** 실행한다. master·worker·kit-work는 현재 root 컨테이너가 쓴다. preflight는 별도 마운트와 디스크 중복을 검사하지만 AWS 볼륨 ID·암호화·용량은 관리자가 확인한다.

## 2. 저장소와 호스트별 환경값

저장소의 `aws/main`을 checkout하고 원본 Kit를 `kit/TPCx-IoT_Tools_v2.1.2/`에 배치한다. 저장소 루트에서:

```bash
cp .env.aws.example .env.aws
chmod 600 .env.aws
lscpu -e=CPU,CORE,SOCKET,NODE
```

`.env.aws`에 CPU 집합과 비밀번호를 작성한다. 래퍼가 shell 파일로 읽으므로 신뢰하는 내용만 넣는다. 비밀번호는 작은따옴표로 감싸고 작은따옴표가 없는 충분히 긴 무작위 값을 사용한다.

권장 초기 CPU 배분: SUT 22 vCPU(11 물리 코어), driver 8 vCPU(4 코어), 모니터링 2 vCPU(1 코어). **실제 SMT 형제 번호를 확인해서** 입력한다. 예를 들어 형제가 `(0,16), (1,17), …, (15,31)`인 호스트에만 다음 예가 맞는다:

```bash
AWS_SUT_CPUSET='0-10,16-26'
AWS_DRIVER_CPUSET='11-14,27-30'
AWS_MONITOR_CPUSET='15,31'
AWS_WORKERS=4
AWS_WORKER_MEMORY=16g
# GRAFANA_ADMIN_PASSWORD에는 새 비밀번호 입력
```

worker들은 SUT CPU 집합을 공유한다. 호스트 커널/인터럽트까지 격리하지는 않는다. preflight가 CPU 집합 중복과 SMT 분할을 거부한다.

## 3. 시작과 검증

```bash
bash scripts/aws.sh preflight
bash scripts/aws.sh config --quiet
bash scripts/aws.sh up -d --build
bash scripts/aws.sh ps
bash scripts/aws.sh smoke
bash scripts/aws.sh status
bash scripts/aws.sh exec master hdfs dfsadmin -report
```

DataNode·RegionServer 각각 4개, 정상 복제와 읽기/쓰기를 확인한다. 실제 Java 명령행/힙도 master·worker·driver에서 확인한다. Prometheus Targets에서 기존 worker-5/6 DNS 대상은 실제 서버가 없으므로 수집 대상이 없을 수 있으며, 실행 중인 4개 worker의 DN/RS 지표는 모두 있어야 한다.

로컬 PC에서 SSH 터널을 열어 Grafana/Prometheus를 확인한다:

```bash
ssh -i /path/to/key.pem -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 ubuntu@EC2_ADDRESS
```

브라우저에서 `http://localhost:3000`, `http://localhost:9090`에 접속한다. SSH 키 경로·주소는 본인 값으로 바꾼다. Grafana의 기존 데이터가 있으면 환경변수만 바꿔도 기존 관리자 비밀번호가 변경되지는 않는다.

## 4. Kit 실행과 결과 보관

장시간 실행은 AWS 호스트의 tmux 세션에서 수행한다. 키트는 테스트 테이블을 초기화하므로 기존 실험 결과를 먼저 보관한다.

```bash
bash scripts/aws.sh exec driver ./TPCx-IoT-master.sh Hbase
```

현재 워밍업/측정 각각 1000만 건은 예비 측정용이다. 충분한 리전 분할·분산과 flush/compaction을 관찰할 만큼 실행하고 필요하면 증가시킨다. 각 단계 실측 처리량 × 1800 × 1.3을 출발점으로 Kit 스케일 팩터 규칙을 적용한다. Run 1/2 사이에는 설정을 변경하지 않는다. 두 단계 모두 실제 1800초 충족 여부를 별도로 확인한다.

Kit 작업본 전체가 `/srv/bigdata/observability/kit-work`에 있으므로 top-level 결과와 `logs/` 모두 보존된다. driver 재생성 시 원본 Kit와 config overlay를 다시 복사하므로, 원본과 이름이 같은 작업 파일은 덮어써진다. 실험별 결과는 실행 직후 별도 경로로 복사한다:

```bash
run_dir="/srv/bigdata/observability/runs/$(date -u +%Y%m%dT%H%M%SZ)"
sudo mkdir -p "$run_dir"
sudo cp -a /srv/bigdata/observability/kit-work "$run_dir/kit-work"
bash scripts/aws.sh logs --no-color | sudo tee "$run_dir/containers.log" >/dev/null
git rev-parse HEAD | sudo tee "$run_dir/git-commit.txt" >/dev/null
sudo cp -a config compose.yaml compose.aws.yaml "$run_dir/"
```

용량을 관찰하고 결과를 S3 등에도 보관한다. `.env.aws`와 비밀번호가 포함된 `compose config` 출력은 결과 공유물에 넣지 않는다. CPU 배정·EBS 설정·Docker 버전은 비밀번호 없이 별도로 기록한다.

## 5. 정상 종료와 재시작

Kit 종료와 결과 보관을 확인한 후:

```bash
bash scripts/aws.sh stop
bash scripts/aws.sh ps -a
```

PR13의 HBase 정상 종료 절차(HBase가 모두 끝난 뒤 HDFS·ZooKeeper 중지)를 AWS Compose 문맥으로 실행한다. 타임아웃에 따른 강제 종료 메시지가 있으면 로그를 조사한다. EC2 중지는 컨테이너 종료 확인 후 수행한다. EBS는 중지 후에도 유지되지만 저장 비용은 계속 발생한다. 재시작 후 모든 EBS가 원래 경로에 마운트됐는지 확인하고 `preflight`, `up -d`를 실행한다. `down -v`, 볼륨 삭제·포맷은 정상 종료 절차가 아니다.

## 6. worker 6개 비교 실험

worker 5·6용 별도 EBS를 준비·마운트한다. 진행 중인 Kit를 끝내고 결과 보관 및 `stop` 후 `.env.aws`를 변경한다:

```bash
AWS_WORKERS=6
AWS_WORKER_MEMORY=12g
```

RegionServer 6g / DataNode 1g은 유지한다. 총 컨테이너 한도는 107.25 GiB다. `preflight`, `up -d`, `smoke`, `status` 순으로 확인한다. JVM 수·레코드 수·EBS 성능 등 나머지 조건은 고정한 채 처리량, 지연시간, GC, CPU, 디스크 큐, 리전 분포를 비교한다. 이후 driver JVM 8→16은 별도의 실험으로 진행한다.

데이터가 있는 상태에서 worker 수를 줄이면 DataNode 제거가 된다. 단순 scale-down하지 말고 실험 데이터 초기화 또는 HDFS decommission/복제 확인 절차를 먼저 정한다. 7개 이상은 모니터링 대상과 메모리 예산을 재설계해야 하며 preflight가 차단한다.

## 검증 범위

로컬에서는 Compose 병합, 셸 구문, 설정 값 일관성과 preflight 거부 동작을 검증한다. 실제 AWS 기동·EBS 성능·1800초 측정·PR9 종료 동작은 AWS에서 별도로 검증해야 한다. 이 구성은 단일 호스트의 병렬화 실험이며 독립 EC2 노드들의 장애 격리를 재현하지 않는다.

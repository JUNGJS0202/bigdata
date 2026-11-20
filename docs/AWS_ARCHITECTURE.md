# AWS 환경 구성

확장성 실험을 돌리는 AWS 환경의 구성, 자원 배분, 설계 이유, 만드는 방법을 설명합니다.
실행 순서는 [AWS_QUICKSTART.md](AWS_QUICKSTART.md), 실험은 [AWS_EXPERIMENTS.md](AWS_EXPERIMENTS.md)를 봅니다.

## 1. 전체 구성

EC2 한 대에 로컬과 같은 Docker Compose 클러스터를 올리고(`compose.yaml` + `compose.aws.yaml`), 데이터는 역할별 EBS에 둡니다.

```
EC2 m7i.8xlarge (32 vCPU = 16코어 × SMT 2, 128 GiB) · Ubuntu 24.04 amd64 · 서울(ap-northeast-2)
│
├─ CPU (cpuset, 물리 코어 단위)
│  ├─ SUT 22 vCPU (코어 11개) ── master 1 (쿼터 2 CPU) + worker 2~6 (각 쿼터 3 CPU)
│  ├─ driver 8 vCPU (코어 4개) ── TPCx-IoT 키트 (부하 생성기, SUT 밖)
│  └─ 모니터링 2 vCPU (코어 1개) ─ Prometheus, Grafana, node-exporter, cAdvisor
│
└─ 디스크 (모두 gp3 3000 IOPS / 125 MiB/s)
   ├─ 루트 100 GiB      /                                   OS, Docker 이미지, 컨테이너 로그
   ├─ master 50 GiB     /srv/bigdata/master                 NameNode 메타데이터, ZooKeeper
   ├─ worker 200 GiB ×6 /srv/bigdata/worker-root/workers/bigdata-hbase-worker-{1..6}
   │                                                        DataNode 블록(HBase 데이터·WAL)
   └─ 결과 100 GiB      /srv/bigdata/observability          Prometheus·Grafana 데이터, 키트 작업본(kit-work), 실험 결과(runs)

네트워크: 기본 VPC, 퍼블릭 IP, 보안 그룹은 SSH(22)만 본인 IP에 허용. Grafana(3000)·Prometheus(9090)는 SSH 터널로 접속
```

## 2. 자원 배분

| 대상 | CPU | 메모리 한도 | JVM 힙 (Xms/Xmx) | 디스크 |
|---|---|---|---|---|
| master (NameNode, HMaster, ZooKeeper) | 쿼터 2 (SUT 집합 안) | 8g | NN 1g/2g, HM 1g/2g, ZK 256m/512m | master EBS |
| worker 한 대 (DataNode, RegionServer) | **쿼터 3** (SUT 집합 안) | **12g** | RS 6g/6g, DN 512m/1g | worker EBS 1개 |
| driver (키트) | 8 vCPU 전용 | 24g | 키트 JVM 각 256m/1g (`JAVA_TOOL_OPTIONS`) | 결과 EBS(kit-work) |
| 모니터링 4종 | 2 vCPU 전용 | Prometheus 2g, Grafana 512m, node-exporter 256m, cAdvisor 512m | — | 결과 EBS |

- worker 6개일 때 SUT 쿼터 합은 2 + 6 × 3 = 20 ≤ 22 vCPU, 메모리 합은 8 + 72 + 24 + 3.25 = 107.25 GiB입니다(호스트 여유 16 GiB 이상).
- 값은 `.env.aws`(CPU 집합, worker당 자원), `compose.aws.yaml`(메모리 한도), `config/hbase/hbase-env.sh`·`config/hadoop/hadoop-env.sh`(힙)에 있습니다. 공시는 [DISCLOSURE.md](DISCLOSURE.md) 맨 위 AWS 표.

## 3. 설계 이유

| 결정 | 이유 |
|---|---|
| EC2 한 대 + Compose | 로컬과 같은 구성을 그대로 쓰고, 비용·관리가 단순함. 실행 중 자동 재시작이 없어 규격 2.3과 맞음(Kubernetes·Cloud Run 제외 이유) |
| m7i.8xlarge (amd64) | 키트를 amd64에서 검증함. worker 6개 + driver + 모니터링을 코어 단위로 나눌 수 있는 크기 |
| worker마다 EBS 따로 | HDFS 복제본 2벌이 같은 디스크에 놓이지 않게 하고, worker를 늘리면 디스크 자원도 같이 늘어나게 함 |
| worker EBS 6개를 처음부터 연결 | worker 수를 바꾸는 실험에서도 디스크 작업이 없음. 쉬는 볼륨은 저장 비용만 듦 |
| cpuset (코어 단위) | SUT·driver·모니터링이 서로의 CPU를 쓰지 않게 함. SMT 형제를 갈라 놓지 않음 |
| worker당 CPU 쿼터(`cpus`) | Compose의 cpuset은 서비스 단위라 worker 복제본이 SUT 집합을 함께 씀. 쿼터로 worker 한 대의 CPU를 고정 |
| worker당 자원 고정(3 CPU, 12g, EBS 1개) | 실험 사이에 바뀌는 것을 실험 변수(SF, worker 수)로만 한정 |
| 모니터링을 SUT 밖 전용 코어에 | 측정 대상에 부하를 주지 않음 |
| 결과·키트 작업본을 별도 EBS에 | 실험마다 HDFS·HBase 데이터를 초기화해도 결과가 남음 |
| SSH만 개방, IMDSv2 | 공개 포트 최소화. 웹 UI는 터널로만 |

**한계(보고서에 명시)**: 한 호스트 안에서 자원을 나눈 구성이라 노드 간 실제 네트워크와 물리 장애 격리가 반영되지 않습니다. 메모리 대역폭과 인스턴스 전체 EBS 대역폭은 worker 수와 관계없이 공유합니다.

## 4. 환경 만들기

### 4.1 자동 (권장): `infra/aws/`

| 파일 | 하는 일 |
|---|---|
| `*.tf` | EC2, EBS 8개(암호화), 보안 그룹(실행한 PC의 IP만), 키 페어. AMI는 Canonical 공식 Ubuntu 24.04, AZ는 m7i.8xlarge를 제공하는 곳으로 자동 선택 |
| `user-data.sh.tftpl` | 첫 부팅 때: Docker 설치, EBS를 볼륨 ID로 찾아 **빈 볼륨만** 포맷·레이블·fstab 마운트, 결과 폴더·권한, `.env.aws` 초안(CPU 집합 자동 계산, Grafana 비밀번호 무작위) |
| `deploy.sh` | 저장소(커밋된 내용)·키트 업로드, `.env.aws` 설치, 파일시스템 크기 맞춤, preflight |
| `connect.sh`, `power.sh` | SSH 접속(터널), 정상 종료 후 중지·시작 |

사용법·변경·삭제는 [`infra/aws/README.md`](../infra/aws/README.md).

### 4.2 수동 (Terraform을 쓸 수 없을 때)

자동 구성과 같은 결과를 만드는 핵심 절차입니다.

1. **콘솔 준비**: 서울 리전, EC2 vCPU 할당량 32 이상(Service Quotas), 키 페어.
2. **EC2**: AMI는 빠른 시작의 **Ubuntu Server 24.04 LTS, 64비트(x86)** (이름에 SQL Server·Pro·Marketplace가 붙은 라이선스 포함 AMI는 고르지 않음), `m7i.8xlarge`, 루트 gp3 100 GiB, 보안 그룹 SSH(내 IP), 메타데이터 V2만.
3. **EBS 8개**: 인스턴스와 **같은 AZ**에 1절 표의 크기·성능으로 만들어 연결.
4. **포맷·마운트** (EC2): `lsblk -o NAME,SIZE,FSTYPE,SERIAL`로 볼륨 ID(SERIAL)와 장치를 대응시키고, `sudo file -s <장치>`가 `data`인 빈 볼륨만 포맷합니다.
   ```bash
   sudo mkfs.ext4 -L bd-master <장치>   # bd-w1 … bd-w6, bd-obs 도 같은 방식
   sudo mkdir -p /srv/bigdata/master /srv/bigdata/observability
   for i in 1 2 3 4 5 6; do sudo mkdir -p /srv/bigdata/worker-root/workers/bigdata-hbase-worker-$i; done
   { echo 'LABEL=bd-master /srv/bigdata/master ext4 defaults,noatime,nofail 0 2'
     for i in 1 2 3 4 5 6; do echo "LABEL=bd-w$i /srv/bigdata/worker-root/workers/bigdata-hbase-worker-$i ext4 defaults,noatime,nofail 0 2"; done
     echo 'LABEL=bd-obs /srv/bigdata/observability ext4 defaults,noatime,nofail 0 2'; } | sudo tee -a /etc/fstab
   sudo systemctl daemon-reload && sudo mount -a && findmnt -t ext4      # 8개 확인
   sudo mkdir -p /srv/bigdata/observability/{kit-work,prometheus,grafana,runs}
   sudo chown 65534:65534 /srv/bigdata/observability/prometheus
   sudo chown 472:472 /srv/bigdata/observability/grafana
   sudo chown ubuntu:ubuntu /srv/bigdata/observability/runs
   ```
5. **Docker**: Docker 공식 apt 저장소로 `docker-ce docker-compose-plugin docker-buildx-plugin` 설치(Compose v2.17 이상), `sudo usermod -aG docker ubuntu` 후 재접속. 그 밖에 `git tmux unzip python3`.
6. **저장소·키트**: 저장소를 `~/bigdata`에 받아 `aws/main`으로 전환하고, TPC 키트 zip을 `~/bigdata/kit/`에 올려 압축 해제(`kit/TPCx-IoT_Tools_v2.1.2/`).
7. **`.env.aws`**: `cp .env.aws.example .env.aws`. `lscpu -e=CPU,CORE,SOCKET`에서 같은 CORE의 CPU 두 개가 SMT 형제입니다. 형제가 `(0,16) … (15,31)`이면 `AWS_SUT_CPUSET='0-10,16-26'`, `AWS_DRIVER_CPUSET='11-14,27-30'`, `AWS_MONITOR_CPUSET='15,31'`. Grafana 비밀번호를 새로 정합니다.
8. **점검**: `bash scripts/aws.sh preflight` → `build` → `up -d` → `smoke` → `stop`.

## 5. 운영

| 작업 | 방법 |
|---|---|
| 접속 | `bash infra/aws/connect.sh` (Grafana `localhost:3000`, Prometheus `localhost:9090` 터널 포함). Grafana 계정은 admin / `.env.aws`의 `GRAFANA_ADMIN_PASSWORD` |
| 중지·시작 | `bash infra/aws/power.sh stop` / `start`. 배치 사이와 쉬는 동안 중지(중지 중에도 EBS 요금은 나감). 시작하면 퍼블릭 IP가 바뀌고, 디스크는 fstab으로 자동 마운트 |
| worker EBS 증설 | SF 1억 9,200만은 worker당 400 GiB, 3억 8,400만은 800 GiB 이상. `terraform.tfvars`의 `worker_volume_gib` 변경 → `apply` → `deploy.sh`(파일시스템 확장). 무중단이며 볼륨마다 6시간에 한 번만 수정 가능 |
| 적용 확인 | `docker inspect --format '{{.Name}} cpus={{.HostConfig.NanoCpus}} mem={{.HostConfig.Memory}}' $(bash scripts/aws.sh ps -q)` → worker가 `cpus=3000000000 mem=12884901888`. 실험마다 `meta/resources.txt`에도 기록됨 |
| 삭제 | 결과를 받은 뒤 `terraform -chdir=infra/aws destroy` (EBS 영구 삭제) |

## 6. 자주 나는 문제

| 증상 | 원인·조치 |
|---|---|
| 인스턴스 생성 시 `VcpuLimitExceeded` | vCPU 할당량 부족. Service Quotas에서 증가 요청 |
| preflight `must be a separate mount` / `use a distinct EBS disk` | 경로에 EBS가 안 붙었거나 두 경로가 같은 디스크. `findmnt -t ext4`, `sudo mount -a` |
| preflight `keep SMT siblings together` | cpuset이 SMT 형제를 갈라 놓음. `lscpu -e`로 다시 확인 |
| preflight `CPU quota ... exceeds AWS_SUT_CPUSET` | master + worker 쿼터 합이 SUT 집합보다 큼 |
| `permission denied ... docker.sock` | docker 그룹 미적용. 다시 SSH 접속 |
| 빌드 중 Apache·GitHub 다운로드 실패 | 재시도 후에도 실패하면 같은 파일을 `downloads/`에 넣고 다시 빌드(체크섬은 항상 검증) |
| Prometheus·Grafana가 바로 종료 | 결과 폴더의 `chown` 누락 |
| `deploy.sh`가 "호스트 준비 실패" | EC2의 `/var/log/bigdata-setup.log` 확인 |

## 7. 초기 구성에서 바뀐 점

처음 AWS 구성(worker 4개)에서 확장성 실험을 위해 다음을 바꿨습니다. 힙, driver·모니터링 자원, cpuset 배분, EBS 성능·마운트 경로는 그대로입니다.

| 항목 | 초기 | 현재 |
|---|---|---|
| worker | 4개 고정 | 2~6개(실험 파일), SF 실험은 6개 |
| worker 자원 | 메모리 16g, CPU 쿼터 없음(SUT 집합 공유) | 메모리 12g, CPU 쿼터 3 (master 쿼터 2) |
| worker EBS | 4개(5·6은 나중에 추가) | 처음부터 6개 |
| OS·fstab | Ubuntu 22.04, UUID | Ubuntu 24.04, 레이블 |
| 분할·flush, 레코드 수·JVM 수 | compose·파라미터 파일에 고정(2048/128 MiB, 1,000만, 8) | 실험 파일마다 지정 |
| 실행·결과 보관 | 수동 | `scripts/aws.sh batch`로 자동 (수동 방법은 AWS_EXPERIMENTS.md에 남김) |
| 환경 구성 | 수동 | Terraform(`infra/aws`) |
| 정상 종료 | PR9 | PR13 (HBase가 모두 끝난 뒤 HDFS·ZooKeeper 중지) |

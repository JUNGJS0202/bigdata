# AWS 환경 구성 (수동)

EC2 한 대에 확장성 실험용 클러스터를 올리기 위한 환경 구성 절차입니다. 이 문서는 **처음 한 번** 따라 하면 됩니다.
실험 실행과 결과 보존은 [AWS_EXPERIMENTS.md](AWS_EXPERIMENTS.md)를 따릅니다.

이 문서를 끝내면 다음 상태가 됩니다.

- m7i.8xlarge 인스턴스 1대 (Ubuntu 22.04, amd64)
- 데이터용 EBS 8개가 각자 경로에 마운트됨 (master 1, worker 6, 결과·모니터링 1)
- Docker Engine·Compose, 저장소(`aws/main`), 키트, `.env.aws` 준비
- `bash scripts/aws.sh preflight`와 smoke-test 통과

## 0. 전체 구성

```
EC2 m7i.8xlarge (32 vCPU / 128 GiB, Ubuntu 22.04 amd64)
├── 루트 EBS 100 GiB  /                         OS, Docker 이미지, 컨테이너 로그
├── EBS 50 GiB        /srv/bigdata/master        NameNode 메타데이터, ZooKeeper
├── EBS 200 GiB × 6   /srv/bigdata/worker-root/workers/bigdata-hbase-worker-{1..6}
│                                                worker마다 DataNode 블록(HBase 데이터·WAL)
└── EBS 100 GiB       /srv/bigdata/observability Prometheus·Grafana 데이터, 키트 작업본, 실험 결과(runs/)

CPU 배분 (cpuset, 물리 코어 단위)
├── SUT 22 vCPU   master(쿼터 2) + worker N × (쿼터 3)   N=6일 때 20 vCPU 사용
├── driver 8 vCPU 키트(부하 생성기)
└── 모니터링 2 vCPU Prometheus, Grafana, node-exporter, cAdvisor
```

- worker 6개분 EBS를 처음부터 모두 연결합니다. worker 2·4개 실험에서는 일부가 쉬지만, 실험을 바꿀 때 디스크 작업이 없습니다.
- worker마다 EBS를 따로 두는 이유: HDFS 복제본 2벌이 같은 디스크에 놓이지 않게 하고, worker를 늘리면 디스크 자원도 같이 늘어나게 하기 위해서입니다(확장성 실험의 "worker당 자원 고정").
- 단일 호스트 구성이므로 노드 간 실제 네트워크, 물리 장애 격리는 반영되지 않습니다(보고서 한계).

## 1. 사전 준비 (AWS 콘솔)

1. **리전**: 아시아 태평양(서울) `ap-northeast-2`. 모든 리소스를 같은 리전, 같은 가용 영역(AZ)에 만듭니다. EBS는 인스턴스와 같은 AZ에서만 연결됩니다.
2. **vCPU 할당량 확인 (먼저 할 것)**: Service Quotas → Amazon EC2 → *Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances*의 값이 **32 이상**인지 확인합니다. 단위가 vCPU입니다. 부족하면 증가를 요청합니다. 승인까지 시간이 걸릴 수 있으니 미리 요청하세요. 부족하면 인스턴스 시작 시 `VcpuLimitExceeded` 오류가 납니다.
3. **키 페어**: EC2 → 키 페어 → 생성(ED25519 또는 RSA, `.pem`). 받은 파일은 다시 받을 수 없으니 보관합니다. Windows Git Bash에서는 `chmod 400 ~/.ssh/bigdata.pem`.
4. **비용 알림(권장)**: Billing → Budgets에서 월 예산과 알림 메일을 설정합니다.

## 2. EC2 인스턴스 생성

EC2 → 인스턴스 시작:

| 항목 | 값 |
|---|---|
| 이름 | `bigdata-tpcx-iot` |
| AMI | Ubuntu Server 24.04 LTS (HVM), SSD Volume Type, **64-bit (x86)** |
| 인스턴스 유형 | `m7i.8xlarge` |
| 키 페어 | 1절에서 만든 키 |
| 네트워크 | 기본 VPC, 퍼블릭 서브넷, 퍼블릭 IP 자동 할당 활성화 |
| 서브넷(AZ) | 하나를 정해 기록 (예: `ap-northeast-2a`). EBS를 같은 AZ에 만듭니다 |
| 보안 그룹 | 새로 생성. 인바운드는 **SSH(22), 소스 = 내 IP**만. 9090·3000 등은 열지 않습니다(SSH 터널 사용) |
| 루트 볼륨 | gp3, 100 GiB |
| 고급 → 메타데이터 버전 | V2만(토큰 필수) |

- 키트는 amd64 기준으로 검증했습니다. Graviton(ARM) 인스턴스로 바꾸지 마세요.
- 인스턴스 ID, AZ, 퍼블릭 IP를 기록해 둡니다. 퍼블릭 IP는 인스턴스를 중지·시작하면 바뀝니다(고정하려면 탄력적 IP).

## 3. EBS 볼륨 생성·연결

EC2 → 볼륨 → 볼륨 생성을 8번 합니다. **가용 영역은 인스턴스와 같게** 합니다.

| Name 태그 | 크기 | 유형·성능 | 마운트 경로 (4절) | 파일시스템 레이블 |
|---|---|---|---|---|
| `bigdata-master` | 50 GiB | gp3, 3000 IOPS, 125 MiB/s | `/srv/bigdata/master` | `bd-master` |
| `bigdata-w1` ~ `bigdata-w6` | 각 200 GiB | gp3, 3000 IOPS, 125 MiB/s | `/srv/bigdata/worker-root/workers/bigdata-hbase-worker-1` ~ `-6` | `bd-w1` ~ `bd-w6` |
| `bigdata-obs` | 100 GiB | gp3, 3000 IOPS, 125 MiB/s | `/srv/bigdata/observability` | `bd-obs` |

- worker 6개의 성능 값은 반드시 같게 합니다. 실험 사이에 바꾸지 않습니다.
- 각 볼륨을 선택 → 작업 → 볼륨 연결 → 인스턴스 선택. 디바이스 이름(`/dev/sdf` 등)은 아무거나 괜찮습니다. Nitro 인스턴스에서는 리눅스 안에서 `/dev/nvme*n1`로 보이고 번호가 연결 순서와 다를 수 있으므로, **볼륨 ID로 구분**합니다.
- 용량 근거: worker당 Run 데이터 × 복제 2 × compaction 여유 2 + WAL. 예비 측정(pilot) 뒤 `summary.md`의 worker당 데이터량으로 다시 확인하고, 부족하면 콘솔에서 볼륨 크기를 늘린 뒤 `sudo resize2fs <장치>`로 키웁니다(무중단 가능).
- 인스턴스 전체 EBS 대역폭에도 한도가 있습니다. m7i.8xlarge의 EBS 대역폭은 AWS 문서(인스턴스 유형 사양)에서 확인하고, 측정 중 디스크 지표가 이 한도에 붙으면 보고서에 적습니다.

## 4. 디스크 포맷·마운트 (SSH)

```bash
ssh -i ~/.ssh/bigdata.pem ubuntu@<퍼블릭 IP>
```

### 4.1 장치와 볼륨 ID 대응

```bash
lsblk -o NAME,SIZE,FSTYPE,SERIAL,MOUNTPOINT
```

`SERIAL` 열이 볼륨 ID입니다(`vol0abc...` = 콘솔의 `vol-0abc...`). 콘솔의 Name 태그와 맞춰 아래처럼 적어 둡니다.

```
nvme1n1  50G   vol0aaa…  → bigdata-master
nvme2n1  200G  vol0bbb…  → bigdata-w1
…
```

### 4.2 포맷 (새 빈 볼륨만)

**포맷은 되돌릴 수 없습니다.** 각 장치가 새 빈 볼륨인지 먼저 확인합니다. `FSTYPE`이 비어 있고, 아래 명령이 `data`라고 나와야 빈 볼륨입니다. 루트 디스크(보통 `nvme0n1`, `/`에 마운트됨)는 절대 포맷하지 않습니다.

```bash
sudo file -s /dev/nvme1n1        # → "/dev/nvme1n1: data" 이면 비어 있음
```

확인한 장치마다 레이블을 붙여 포맷합니다. 장치 이름은 4.1에서 적은 대응표대로 바꿔 넣습니다.

```bash
sudo mkfs.ext4 -L bd-master /dev/nvme1n1
sudo mkfs.ext4 -L bd-w1     /dev/nvme2n1
sudo mkfs.ext4 -L bd-w2     /dev/nvme3n1
sudo mkfs.ext4 -L bd-w3     /dev/nvme4n1
sudo mkfs.ext4 -L bd-w4     /dev/nvme5n1
sudo mkfs.ext4 -L bd-w5     /dev/nvme6n1
sudo mkfs.ext4 -L bd-w6     /dev/nvme7n1
sudo mkfs.ext4 -L bd-obs    /dev/nvme8n1
lsblk -o NAME,SIZE,FSTYPE,LABEL,SERIAL      # 레이블과 볼륨 ID가 맞는지 다시 확인
```

### 4.3 마운트 지점과 fstab

레이블로 마운트하므로 재부팅 후 장치 번호가 바뀌어도 같은 볼륨이 같은 경로에 붙습니다.
`nofail`은 볼륨 하나가 빠져도 부팅이 멈추지 않게 합니다. 대신 빠진 경우 preflight가 실행을 막습니다.

```bash
sudo mkdir -p /srv/bigdata/master /srv/bigdata/observability
for i in 1 2 3 4 5 6; do sudo mkdir -p /srv/bigdata/worker-root/workers/bigdata-hbase-worker-$i; done

{
  echo 'LABEL=bd-master /srv/bigdata/master ext4 defaults,noatime,nofail 0 2'
  for i in 1 2 3 4 5 6; do
    echo "LABEL=bd-w$i /srv/bigdata/worker-root/workers/bigdata-hbase-worker-$i ext4 defaults,noatime,nofail 0 2"
  done
  echo 'LABEL=bd-obs /srv/bigdata/observability ext4 defaults,noatime,nofail 0 2'
} | sudo tee -a /etc/fstab

sudo systemctl daemon-reload
sudo mount -a
findmnt -t ext4 -o TARGET,SOURCE,SIZE      # 8개 경로가 모두 보여야 함
```

### 4.4 결과·모니터링 폴더

**마운트한 뒤에** 만듭니다(마운트 전에 만들면 루트 디스크에 생깁니다).

```bash
sudo mkdir -p /srv/bigdata/observability/{kit-work,prometheus,grafana,runs}
sudo chown 65534:65534 /srv/bigdata/observability/prometheus   # Prometheus 컨테이너 사용자(nobody)
sudo chown 472:472     /srv/bigdata/observability/grafana      # Grafana 컨테이너 사용자
sudo chown ubuntu:ubuntu /srv/bigdata/observability/runs       # 실험 결과(자동화 스크립트가 ubuntu로 씀)
```

master·worker 데이터와 `kit-work`는 컨테이너(root)가 씁니다. 실험 사이의 데이터 초기화도 스크립트가 컨테이너로 처리하므로 권한을 바꿀 필요가 없습니다.

## 5. 소프트웨어 설치

### 5.1 기본 도구

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl git tmux unzip python3 util-linux
```

### 5.2 Docker Engine·Compose (Docker 공식 apt 저장소)

```bash
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo usermod -aG docker ubuntu
exit        # 다시 SSH 접속해야 docker 그룹이 적용됨
```

다시 접속한 뒤 확인합니다. Compose는 **v2.17 이상**이어야 합니다(driver 이미지 빌드의 `additional_contexts: service:` 사용).

```bash
docker version --format '{{.Server.Version}}'
docker compose version
docker run --rm hello-world
```

## 6. 저장소와 키트

### 6.1 저장소

```bash
cd ~
git clone https://github.com/JUNGJS0202/bigdata.git
cd bigdata
git switch aws/main
git log --oneline -1
```

비공개 저장소라면 GitHub 개인 액세스 토큰(PAT)을 비밀번호 자리에 넣거나, EC2에서 SSH 키를 만들어 GitHub에 등록합니다.

### 6.2 키트 (저장소에 없음, TPC 라이선스)

로컬 PC(Git Bash)에서 TPC에서 받은 키트 zip을 올립니다.

```bash
scp -i ~/.ssh/bigdata.pem kit/*-TPCX-IOT-Tool.zip ubuntu@<퍼블릭 IP>:~/bigdata/kit/
```

EC2에서 풉니다. zip 안에 `TPCx-IoT_Tools_v2.1.2/` 폴더가 들어 있습니다.

```bash
cd ~/bigdata/kit && unzip -q ./*-TPCX-IOT-Tool.zip && ls TPCx-IoT_Tools_v2.1.2/TPCx-IoT-master.sh
cd ~/bigdata
```

### 6.3 (선택) 다운로드 미리 받기

이미지 빌드 때 Apache 배포본(Hadoop·HBase·ZooKeeper)과 jmx_exporter jar를 인터넷에서 받습니다. 느리거나 실패하면 같은 파일을 `downloads/`에 넣어 두면 그것을 씁니다(체크섬은 항상 검증). 미러를 쓰려면 `.env`에 `APACHE_MIRROR=`를 지정합니다(`RUN_GUIDE.md` 참고).

## 7. `.env.aws` 작성

```bash
cp .env.aws.example .env.aws
chmod 600 .env.aws
lscpu -e=CPU,CORE,SOCKET,NODE
```

### 7.1 CPU 집합 정하기

`lscpu -e` 출력에서 **같은 CORE 번호를 가진 CPU 두 개가 SMT 형제**입니다. 형제는 반드시 같은 집합에 넣습니다(preflight가 검사).
m7i.8xlarge는 보통 형제가 `(0,16), (1,17), …, (15,31)`입니다. **실제 출력이 이 모양일 때만** 아래 예시를 그대로 씁니다.

```bash
AWS_SUT_CPUSET='0-10,16-26'      # 코어 0~10 → 22 vCPU
AWS_DRIVER_CPUSET='11-14,27-30'  # 코어 11~14 → 8 vCPU
AWS_MONITOR_CPUSET='15,31'       # 코어 15 → 2 vCPU
```

### 7.2 worker당 자원과 비밀번호

```bash
AWS_WORKER_CPUS=3       # worker 한 대의 CPU 쿼터. 실험 사이에 바꾸지 않음
AWS_WORKER_MEMORY=12g   # worker 한 대의 메모리 한도 (RegionServer 힙 6g + DataNode 1g + 비힙·캐시)
AWS_MASTER_CPUS=2
AWS_WORKERS=6
GRAFANA_ADMIN_PASSWORD='<작은따옴표 없는 긴 무작위 문자열>'
```

- 예산 확인: master 2 + worker 6 × 3 = 20 ≤ SUT 22 vCPU. 메모리 8 + 6×12 + driver 24 + 모니터링 3.25 + 호스트 여유 16 ≤ 약 125 GiB. preflight가 둘 다 검사합니다.
- `.env.aws`는 `.gitignore`에 있습니다. 커밋하지 않습니다.

## 8. 점검

```bash
bash scripts/aws.sh preflight          # CPU·메모리·마운트(디스크 8개가 서로 다른지) 검사
bash scripts/aws.sh config --quiet     # Compose 설정 병합 확인 (출력 없으면 정상)
bash scripts/aws.sh build              # 첫 빌드는 수 분~수십 분
bash scripts/aws.sh up -d
bash scripts/aws.sh ps                 # master·worker 6·driver·모니터링 4 모두 running/healthy
bash scripts/aws.sh smoke              # RegionServer 6, DataNode 6, 읽기·쓰기, fsck HEALTHY
bash scripts/aws.sh exec -T master ps -eo args | grep -o -- '-Xmx[0-9a-z]*' | sort | uniq -c   # 힙 적용 확인
docker inspect --format '{{.Name}} cpus={{.HostConfig.NanoCpus}} mem={{.HostConfig.Memory}}' $(bash scripts/aws.sh ps -q)
```

마지막 줄에서 worker들이 `cpus=3000000000`(3 CPU), `mem=12884901888`(12 GiB)이면 worker당 자원이 적용된 것입니다.

### 8.1 Grafana·Prometheus 보기 (SSH 터널)

로컬 PC에서:

```bash
ssh -i ~/.ssh/bigdata.pem -N -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 ubuntu@<퍼블릭 IP>
```

브라우저에서 `http://localhost:3000`(admin / `.env.aws`의 비밀번호), `http://localhost:9090/targets`.
Prometheus Targets의 worker-N 중 띄우지 않은 번호는 "대상 없음"이 정상입니다.

### 8.2 점검 후 정리

```bash
bash scripts/aws.sh stop     # 정상 종료 (HBase → HDFS·ZooKeeper 순서)
```

점검에서 쓴 HDFS 데이터는 첫 실험이 시작할 때 자동으로 초기화됩니다.

## 9. 비용 관리와 정리

- **실험하지 않는 동안에는 인스턴스를 중지**합니다(콘솔 → 인스턴스 상태 → 중지). 중지 중에는 인스턴스 요금이 없고 EBS 요금만 냅니다. 중지 전에 `bash scripts/aws.sh stop`으로 클러스터를 먼저 내립니다.
- 다시 시작하면 퍼블릭 IP가 바뀝니다. `findmnt -t ext4`로 8개 마운트를 확인한 뒤 작업합니다.
- 모든 실험이 끝나면 결과를 로컬로 받은 뒤([AWS_EXPERIMENTS.md](AWS_EXPERIMENTS.md) 5절) 인스턴스를 종료하고 **EBS 8개를 따로 삭제**합니다. 데이터 볼륨은 인스턴스를 종료해도 남아 요금이 계속 나갑니다.

## 10. 자주 나는 문제

| 증상 | 원인·조치 |
|---|---|
| 인스턴스 시작 시 `VcpuLimitExceeded` | 1절의 vCPU 할당량 부족. 증가 요청 |
| preflight `must be a separate mount` | 해당 경로에 EBS가 마운트되지 않음. `findmnt`, `sudo mount -a` |
| preflight `use a distinct EBS disk` | 두 경로가 같은 디스크. 4.1 대응표 확인 |
| preflight `keep SMT siblings together` | cpuset이 형제 CPU를 갈라 놓음. 7.1 다시 확인 |
| preflight `CPU quota ... exceeds AWS_SUT_CPUSET` | master + worker 쿼터 합이 SUT 집합보다 큼 |
| `permission denied ... docker.sock` | docker 그룹 미적용. 다시 SSH 접속 |
| 빌드 중 Apache/GitHub 다운로드 실패 | 재시도 후에도 실패하면 6.3처럼 `downloads/`에 파일을 넣고 다시 빌드 |
| Prometheus·Grafana가 바로 종료 | 4.4의 `chown` 누락 |

# TPCx-IoT on AWS (HBase · Docker Compose)

빅데이터 수업 팀 과제. EC2 한 대의 HBase 클러스터(Docker Compose)에서 TPCx-IoT 2.1.2 측정.

## 아키텍처

```mermaid
flowchart LR
  subgraph EC2["EC2 m7i.8xlarge · 32 vCPU · 128 GiB · Ubuntu 24.04"]
    direction LR
    subgraph DRV["driver · 8 vCPU (SUT 밖)"]
      K["TPCx-IoT 키트<br/>YCSB JVM 12개 × 스레드 10"]
    end
    subgraph SUT["SUT · 22 vCPU"]
      M["master<br/>NameNode · HMaster · ZooKeeper"]
      W["worker × 6<br/>DataNode + RegionServer<br/>각 3 CPU · 12 GiB"]
    end
    subgraph MON["모니터링 · 2 vCPU"]
      P["Prometheus · Grafana<br/>node-exporter · cAdvisor"]
    end
  end
  K -- "insert / scan" --> W
  K -. "리전 위치 조회" .-> M
  M --- W
  W --- EW[("EBS gp3 200 GiB × 6<br/>192M은 400 GiB × 6<br/>worker마다 1개, 복제 2")]
  M --- EM[("EBS 50 GiB")]
  P -. "지표 수집" .-> W
```

HBase 1.2.12 · Hadoop 2.7.7 · ZooKeeper 3.4.14 · OpenJDK 8. 인프라: Terraform(`infra/aws/`).

## 결과: SF(레코드 수) 확장 (worker 6 고정)

JVM 12개 고정. worker당 EBS 200 GiB, 192M은 400 GiB.

| SF | 계산 처리율 Run 1 / 2 (건/초) | 대표 Kit IoTps | 본 측정 시간 Run 1 / 2 (초) | 키트 시간 조건 |
|---:|---:|---:|---:|---|
| 1,200만 | 39,398.8 / 36,370.5 | 미출력 | 305 / 330 | 미충족 |
| 2,400만 | 37,698.3 / 36,758.5 | 미출력 | 637 / 653 | 미충족 |
| 4,800만 | 36,137.7 / 37,761.4 | 미출력 | 1,328 / 1,271 | 미충족 |
| 9,600만 | 34,027.9 / 34,643.3 | **34,027.9** | 2,821 / 2,771 | 충족 |
| [1억 9,200만](results/aws/20261122T051221Z-sf-w6-192m/summary.md) | 37,204.4 / 35,900.5 | **35,900.5** | 5,161 / 5,348 | 충족 |

비공식 측정(TPC 감사 없음). 계산 처리율 = SF ÷ 본 측정 시간. 대표 Kit IoTps = 키트가 출력한 두 Run 중 낮은 값. 시간 조건: **각 Run의 워밍업·본 측정 각각 ≥1,800초**.

192M: 두 Run 행 수·복제 검증 통과, 워밍업부터 최종 검증까지 약 7시간 29분. 전체 8개 실험: [결과 목록](results/aws/README.md) · [분석 보고서](results/aws/analysis/report.html)(다운로드 후 브라우저에서 열기).

## How to run

### 1. 개인 설정 — 로컬 PC

실행 위치: 저장소 루트. 준비: AWS IAM 액세스 키, EC2 Standard 온디맨드 vCPU 할당량 ≥32, 키트 ZIP(`kit/*-TPCX-IOT-Tool.zip`, 버전 2.1.2).

```bash
bash infra/aws/setup-local.sh   # Terraform·AWS 자격 증명·SSH 키·terraform.tfvars 준비
```

**개인 설정: `infra/aws/terraform.tfvars`(Git 제외).** 파일이 없으면 [예시](infra/aws/terraform.tfvars.example) 복사.

```hcl
owner             = "my-name"       # 본인 식별자: 소문자·숫자·하이픈, 2~20자
region            = "ap-northeast-2"
instance_type     = "m7i.8xlarge"
worker_volume_gib = 400             # worker당 EBS: 96M까지 기본 200, 192M은 400 GiB
```

- **인프라**: `infra/aws/terraform.tfvars` — 소유자(`owner`), 리전(`region`), 인스턴스(`instance_type`), worker당 EBS(`worker_volume_gib`). 전체 변수: [variables.tf](infra/aws/variables.tf).
- **접속·CPU**: 같은 파일 — SSH 키(`ssh_public_key_path`), 허용 IP(`allowed_ssh_cidrs`, 기본 현재 PC), 물리 코어 배분(`cpu_cores`, 기본 SUT 11·driver 4·monitor 1).
- **실험**: `experiments/sf-w6/` 아래 `.env` — worker 수(`AWS_WORKERS`), worker당 레코드(`RECORDS_PER_WORKER`), JVM 수(`NUM_INSTANCES_PER_CLIENT`). **SF = worker 수 × worker당 레코드**. [192M 예시](experiments/sf-w6/extended/sf-w6-192m.env): 6 × 3,200만, JVM 12개.
- **실행 순서**: `experiments/batches/*.list` — 실행할 실험 `.env` 경로를 한 줄씩 지정.
- **컨테이너·Grafana**: EC2의 `~/bigdata/.env.aws` — 자동 생성. CPU·메모리·비밀번호 설정. 자원 변경 후 `bash scripts/aws.sh preflight`로 점검.

### 2. 생성·배포 — 로컬 PC

배포 대상: **현재 로컬 브랜치의 커밋**. 실험 파일 변경 후 커밋 필요, push 불필요. 개인용 `terraform.tfvars`는 커밋 없이 적용.

```bash
terraform -chdir=infra/aws init
terraform -chdir=infra/aws apply   # 설정과 생성 계획 확인 후 yes
bash infra/aws/deploy.sh          # 저장소·키트 업로드, 사전 점검
bash infra/aws/connect.sh         # EC2 접속
```

EBS 증설: `apply` → `deploy.sh`. 재배포 시 기존 `.env.aws` 유지. 유형 변경·재생성: [인프라 변경 안내](infra/aws/README.md#5-바꾸기).

### 3. 실험 — EC2

```bash
tmux new -s sf
cd ~/bigdata
bash scripts/aws.sh plan experiments/batches/sf-4-extended-192m.list
bash scripts/aws.sh batch experiments/batches/sf-4-extended-192m.list
```

위 명령: **192M 배치**. 다른 배치는 `plan`·`batch` 경로 변경: `sf-1-calibrate.list`(6M·12M·JVM 비교), `sf-2-medium.list`(24M·48M), `sf-3-large.list`(96M).

Grafana: SSH 터널 연결 중 `http://localhost:3000`. ID `admin`, 비밀번호: EC2 `.env.aws`의 `GRAFANA_ADMIN_PASSWORD`.

### 4. 결과 회수·삭제 — 로컬 PC

실험 완료 후 로컬의 별도 터미널에서 다운로드.

```bash
mkdir -p results/aws
scp -i "$(terraform -chdir=infra/aws output -raw ssh_private_key_path)" \
  "ubuntu@$(terraform -chdir=infra/aws output -raw public_ip):/srv/bigdata/observability/runs/*.tar.gz" \
  results/aws/
```

리소스 삭제.

```bash
terraform -chdir=infra/aws destroy   # EC2와 관리 중인 EBS 삭제: 결과 먼저 다운로드
```

일시 중지: `bash infra/aws/power.sh stop`. 재시작: `bash infra/aws/power.sh start`. 중지 중에도 EBS 과금.

자세히: [실행 순서](docs/AWS_QUICKSTART.md) · [Terraform 설정·문제 해결](infra/aws/README.md) · [AWS 환경](docs/AWS_ARCHITECTURE.md) · [실험](docs/AWS_EXPERIMENTS.md) · [설정 공시](docs/DISCLOSURE.md)

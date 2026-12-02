# AWS 환경 자동 구성 (Terraform)

각자 **자기 AWS 계정**에 실험 환경을 만듭니다. 수동 절차([`docs/AWS_ARCHITECTURE.md`](../../docs/AWS_ARCHITECTURE.md) 4.2절)와 같은 결과를 명령 몇 개로 만듭니다.

| 단계 | 하는 것 | 명령 |
|---|---|---|
| 인프라 | EC2(m7i.8xlarge, Ubuntu 24.04) 1대, 데이터 EBS 8개(gp3 3000 IOPS·125 MiB/s, 암호화), 보안 그룹(SSH만, 내 IP), 키 페어 | `terraform apply` |
| 호스트 설정 | 첫 부팅 때 자동: Docker 설치, EBS 포맷·레이블·마운트(fstab), 결과 폴더·권한, `.env.aws` 초안(CPU 집합 자동 계산, Grafana 비밀번호 무작위) | (user-data) |
| 배포 | 저장소(현재 브랜치의 커밋)·키트 업로드, `.env.aws` 설치, 파일시스템 크기 맞춤, preflight | `bash infra/aws/deploy.sh` |
| 운영 | 접속(터널 포함), 시작·중지 | `connect.sh`, `power.sh` |

명령은 모두 **저장소 루트에서 Git Bash(Windows) 또는 터미널(macOS·Linux)**로 실행합니다.

## 1. 한 번만 준비

`bash infra/aws/setup-local.sh`가 아래 1·2·4·6을 대신하고, 끝에 `plan`으로 자격 증명까지 확인합니다. 3(할당량)과 5(키트)는 직접 합니다. 직접 하려면 아래를 따릅니다.

1. **Terraform 설치** (1.6 이상): Windows는 `winget install Hashicorp.Terraform`(또는 [다운로드](https://developer.hashicorp.com/terraform/install) 후 PATH에 추가), macOS는 `brew install hashicorp/tap/terraform`. `terraform version`으로 확인.
2. **AWS 자격 증명**: IAM 사용자(EC2 전체 권한 + SSM 파라미터 읽기 이상)의 액세스 키를 만들고, 아래 중 하나로 설정합니다. 루트 계정 키는 쓰지 않습니다.
   - AWS CLI가 있으면 `aws configure` (리전 `ap-northeast-2`)
   - 없으면 Git Bash에서 `export AWS_ACCESS_KEY_ID=… AWS_SECRET_ACCESS_KEY=…`
3. **vCPU 할당량 32 이상** 확인: Service Quotas → EC2 → *Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances* (부족하면 apply가 `VcpuLimitExceeded`로 실패).
4. **SSH 키** (없으면): `ssh-keygen -t ed25519` → `~/.ssh/id_ed25519(.pub)`.
5. **키트 zip**을 저장소의 `kit/`에 둡니다(`kit/*-TPCX-IOT-Tool.zip`). 압축을 푼 `kit/TPCx-IoT_Tools_v2.1.2/`만 있어도 됩니다.
6. 변수 파일:
   ```bash
   cp infra/aws/terraform.tfvars.example infra/aws/terraform.tfvars   # owner = "내이름" 수정
   ```

## 2. 만들기

```bash
terraform -chdir=infra/aws init
terraform -chdir=infra/aws apply      # 계획을 확인하고 yes. 약 2~3분
bash infra/aws/deploy.sh              # 호스트 준비 대기(첫 부팅 5~10분) → 업로드 → preflight
```

`deploy.sh`는 **커밋된 내용**만 올립니다. 코드를 고쳤으면 커밋한 뒤 다시 실행하면 EC2 쪽 저장소가 갱신됩니다(EC2에서 직접 고친 내용이 있으면 멈춤, `FORCE=1`로 덮어쓰기). `.env.aws`와 키트는 이미 있으면 그대로 둡니다.

## 3. 실험

```bash
bash infra/aws/connect.sh             # SSH + 터널(Grafana http://localhost:3000, Prometheus :9090)
# EC2에서
tmux new -s sf
cd ~/bigdata
bash scripts/aws.sh build && bash scripts/aws.sh up -d && bash scripts/aws.sh smoke && bash scripts/aws.sh stop
bash scripts/aws.sh batch experiments/batches/sf-1-calibrate.list
```

실험·배치·결과는 [`docs/AWS_EXPERIMENTS.md`](../../docs/AWS_EXPERIMENTS.md). 결과 내려받기:

```bash
mkdir -p results/aws
scp -i ~/.ssh/id_ed25519 "ubuntu@$(terraform -chdir=infra/aws output -raw public_ip):/srv/bigdata/observability/runs/*.tar.gz" results/aws/
```

## 4. 시작·중지 (비용)

```bash
bash infra/aws/power.sh stop      # 클러스터 정상 종료 → 인스턴스 중지. 실행 중인 키트·tmux가 있으면 멈춤
bash infra/aws/power.sh start     # 다시 시작 (퍼블릭 IP 바뀜, 디스크는 fstab으로 자동 마운트)
bash infra/aws/power.sh status
```

배치 사이와 쉬는 동안에는 중지합니다. 중지 중에도 EBS 요금은 나갑니다. 상태는 `power.auto.tfvars`에 기록되어 이후 `apply`에서도 유지됩니다.

## 5. 바꾸기

| 바꿀 것 | 방법 |
|---|---|
| worker EBS 크기 (SF 1억9,200만 전 등) | `terraform.tfvars`에 `worker_volume_gib = 400` → `apply`(무중단, 볼륨당 6시간에 한 번만 수정 가능) → `deploy.sh`(파일시스템 확장) |
| 접속 IP가 바뀜 (다른 와이파이 등) | `apply`만 다시 하면 보안 그룹이 현재 공인 IP로 갱신. 고정하려면 `allowed_ssh_cidrs` |
| 팀원도 내 환경에 접속 | 팀원 공개 키를 EC2의 `~/.ssh/authorized_keys`에 추가하고 `allowed_ssh_cidrs`에 팀원 IP 추가 |
| 인스턴스 유형 | `instance_type`과 `cpu_cores`(물리 코어 배분)를 함께 바꾸고, EC2의 `.env.aws`를 지운 뒤 `-replace=aws_instance.this`로 다시 만들고 `deploy.sh` |

## 6. 지우기

```bash
bash infra/aws/power.sh stop
terraform -chdir=infra/aws destroy
```

**EBS 8개(HDFS 데이터와 실험 결과)가 모두 삭제되고 되돌릴 수 없습니다.** 결과를 3절처럼 먼저 내려받으세요. Terraform 상태 파일(`infra/aws/terraform.tfstate`)은 각자 PC에만 있으니 지우지 마세요. 잃어버리면 콘솔에서 `Project=bigdata-tpcx-iot`, `Owner=<owner>` 태그로 리소스를 찾아 직접 지워야 합니다.

## 문제 해결

| 증상 | 확인 |
|---|---|
| `deploy.sh`가 "호스트 준비 실패" | 출력된 로그 끝(전체: EC2의 `/var/log/bigdata-setup.log`). 고친 뒤 `terraform apply -replace=aws_instance.this` |
| `no default VPC` 류의 오류 | 계정에 기본 VPC가 없음. VPC 콘솔 → 작업 → 기본 VPC 생성 |
| SSH 시간 초과 | 공인 IP가 바뀜 → `terraform apply`. 인스턴스가 중지됨 → `power.sh start` |
| preflight 실패 | `docs/AWS_ARCHITECTURE.md` 6절 표 |

## 수동 절차와의 차이

- AMI는 Canonical이 SSM에 게시하는 최신 Ubuntu 24.04 amd64를 자동으로 고릅니다(라이선스 포함 AMI를 잘못 고를 일이 없음).
- 가용 영역은 m7i.8xlarge를 제공하는 첫 번째 AZ를 자동으로 고릅니다.
- 이미 파일시스템이 있는 볼륨은 포맷하지 않습니다(ext4면 레이블만 맞춤, 다른 형식이면 중단).
- EBS는 암호화(기본 KMS 키)합니다. 성능·비용 차이는 없습니다.

# AWS 실험 빠른 안내: 환경 구성부터 결과 받기까지

각자 자기 AWS 계정에서, 저장소 루트를 기준으로 Git Bash(Windows) 또는 터미널에서 실행합니다. 자세한 내용은 맨 아래 문서 표를 봅니다.

## 0. 준비 (한 번)

- IAM 사용자 액세스 키 발급, EC2 vCPU 할당량 32 이상 확인(콘솔), 키트 zip을 `kit/`에 두기
- `bash infra/aws/setup-local.sh`: Terraform 설치, 액세스 키 등록, SSH 키, `terraform.tfvars`, 자격 증명 확인

## 1. 환경 만들기 (로컬 PC)

```bash
terraform -chdir=infra/aws init
terraform -chdir=infra/aws apply       # EC2·EBS 8개·보안 그룹
bash infra/aws/deploy.sh               # 호스트 준비 대기 → 저장소·키트 업로드 → preflight
```

## 2. 점검 (EC2)

```bash
bash infra/aws/connect.sh              # 로컬에서 접속 (Grafana localhost:3000 터널 포함)
tmux new -s sf && cd ~/bigdata
bash scripts/aws.sh build && bash scripts/aws.sh up -d && bash scripts/aws.sh smoke && bash scripts/aws.sh stop
```

## 3. 실험 (EC2, 배치 단위)

```bash
bash scripts/aws.sh plan  experiments/batches/sf-1-calibrate.list   # 예상 시간·디스크
bash scripts/aws.sh batch experiments/batches/sf-1-calibrate.list   # yes 입력 후 실행
```

- 배치 순서: `sf-1-calibrate` → `sf-2-medium` → `sf-3-large` (선택: `sf-4`, `sf-5`는 EBS 증설 후)
- 키트 JVM은 12개입니다(8·12·16 비교 결과, AWS_EXPERIMENTS.md 2.1). 배치 1은 이미 끝났고, 배치 2·3부터 진행합니다.
- 중간에 `Ctrl-b d`로 tmux에서 나와도 계속 돕니다. 다시 붙기: `tmux attach -t sf`

## 4. 결과 확인·받기

```bash
# EC2: SF 비교표
R=/srv/bigdata/observability/runs
bash scripts/aws.sh compare-sf $R/*-sf-w6-012m-i12/ $R/*-sf-w6-024m/ $R/*-sf-w6-048m/ $R/*-sf-w6-096m/

# 로컬: 결과 압축본 받기
mkdir -p results/aws
scp -i ~/.ssh/id_ed25519 "ubuntu@$(terraform -chdir=infra/aws output -raw public_ip):/srv/bigdata/observability/runs/*.tar.gz" results/aws/
```

실험마다 `summary.md`(요약), `kit/`(키트 로그), `meta/`(사양·설정), `prometheus/`(지표)가 들어 있습니다. 모든 결과는 비공식 측정입니다.

## 5. 중지·삭제 (로컬 PC)

```bash
bash infra/aws/power.sh stop           # 배치 사이·쉬는 동안 (EBS 요금은 계속)
bash infra/aws/power.sh start          # 다시 시작
terraform -chdir=infra/aws destroy     # 모두 끝난 뒤. 결과를 먼저 받을 것(EBS 영구 삭제)
```

## 사용하는 파일

| 파일 | 역할 |
|---|---|
| `infra/aws/*.tf`, `user-data.sh.tftpl` | AWS 리소스 정의, 첫 부팅 때 디스크·Docker·`.env.aws` 자동 설정 |
| `infra/aws/deploy.sh` | 저장소(커밋된 내용)·키트 업로드, preflight |
| `infra/aws/connect.sh`, `power.sh` | SSH 접속(터널), 인스턴스 시작·중지 |
| `scripts/aws.sh` | EC2에서 쓰는 모든 명령의 입구 (`build`, `up`, `smoke`, `stop`, `plan`, `batch`, `compare-sf` …) |
| `scripts/aws-experiment.sh` | 실험 하나 실행: 초기화 → 기동 → 키트 → 결과 수집 → 정상 종료 → 압축 |
| `scripts/aws-summarize.py` | 요약, 비교표, 예상 시간, 디스크 검사 |
| `scripts/aws-preflight.py` | CPU·메모리·디스크 마운트 사전 점검 |
| `experiments/batches/*.list` | 배치(실험 묶음) 목록 |
| `experiments/sf-w6/*.env` | 실험 하나의 조건(SF, worker 수 등) |
| `.env.aws` (EC2) | 호스트 설정(CPU 집합, worker당 자원, Grafana 비밀번호). 자동 생성 |

## 자세한 문서

| 문서 | 내용 |
|---|---|
| [`infra/aws/README.md`](../infra/aws/README.md) | Terraform 사용법, 변경(EBS 증설 등), 문제 해결 |
| [`AWS_ARCHITECTURE.md`](AWS_ARCHITECTURE.md) | AWS 환경 구성·자원 배분·설계 이유, 수동 구성 절차, 문제 해결 |
| [`AWS_EXPERIMENTS.md`](AWS_EXPERIMENTS.md) | 실험 설계(SF 시리즈), 배치 실행, 결과 폴더·비교·내려받기, 값 계산 기준 |
| [`DISCLOSURE.md`](DISCLOSURE.md) | 바꾼 설정 공시 |

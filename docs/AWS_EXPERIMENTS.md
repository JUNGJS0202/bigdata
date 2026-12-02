# AWS 실험: 설계, 실행, 결과 정리

환경은 [AWS_ARCHITECTURE.md](AWS_ARCHITECTURE.md), 전체 순서는 [AWS_QUICKSTART.md](AWS_QUICKSTART.md)를 봅니다. 이 문서의 명령은 EC2의 `~/bigdata`에서 **tmux 안에서** 실행합니다(`tmux new -s sf`, 떼기 `Ctrl-b d`, 다시 붙기 `tmux attach -t sf`).

## 1. 실험 설계: SF(scale factor) 시리즈

과제의 확장성 실험은 **자원을 고정하고 SF를 2배씩 늘리는** 실험입니다. 같은 자원에서 데이터 규모가 커질 때 처리량, 지연, GC, 리전 분할·compaction이 어떻게 달라지는지 봅니다.

| 구분 | 내용 |
|---|---|
| SF | 수집할 레코드 수(규격 4.1). 600만 → 1,200만 → 2,400만 → 4,800만 → 9,600만 (선택: 1억 9,200만, 3억 8,400만) |
| 고정 조건 | worker 6개, worker당 CPU 쿼터 3·메모리 12g·EBS 1개, RS 힙 6g·DN 힙 1g, 키트 JVM **12개**·스레드 10(2.1 driver 병목 확인 결과), 분할 1024 MiB·flush 128 MiB, balancer 기본값(5분) |
| 바뀌는 것 | SF(측정)와 워밍업 레코드 수(같은 값). 매 실험은 데이터 초기화부터 시작 |
| 주 지표 | 대표 IoTps = SF ÷ 측정 시간(4.3), Run 1·2 중 낮은 값(2.3). 가장 작은 SF 대비 비율(1.0에 가까울수록 처리량 유지) |
| 부 지표 | INSERT 지연(평균·p99), 측정·검증 시간 |
| 진단 | 컨테이너별 CPU·메모리, CPU 스로틀링, RegionServer별 리전 수·쓰기 요청, flush·compaction 대기열, GC, driver CPU |

### 1.1 비공식 측정

**모든 결과는 비공식 측정이며, 모든 SF 지점을 결과에 포함합니다.**

- 규격 본문에는 실행 시간 하한이 없습니다. 1800초 조건은 키트 코드(`TPCx-IoT-master.sh` 265행)에만 있고, 워밍업·측정이 **둘 다** 1800초 미만이면 키트가 IoTps를 내지 않고 실패로 표시합니다. 규격 2.1.2에 따라 키트가 우선하므로 이런 지점은 정식 결과가 아닙니다.
- 요약·비교 표의 IoTps는 같은 식으로 직접 계산한 값이고, "키트 시간 조건" 열에 지점마다 `충족(둘 다 ≥1800s)` / `한쪽만 ≥1800s(키트는 IoTps 출력)` / `미충족(비공식)`을 표시합니다. 보고서에는 "비공식, TPC 감사 없음"을 명시합니다.
- 짧은 실행(작은 SF)은 초반 구간(리전 1개, balancer 5분 주기)의 비중이 커서 IoTps가 낮게 나올 수 있습니다. 해석할 때 `status/` 리전 기록과 Prometheus 리전 수 지표를 함께 봅니다.

### 1.2 디스크 용량

worker당 계획 공간 = (워밍업 + 측정) × 1.04(키트 초과 삽입) × 행 크기 × 복제 2 × compaction 여유 2 ÷ worker 수. 행 1 KB 기준:

| SF | worker당 계획 공간 | 필요한 worker EBS |
|---:|---:|---|
| 600만 ~ 4,800만 | 8 ~ 60 GiB | 200 GiB (기본) |
| 9,600만 | 약 125 GiB | 200 GiB (기본) |
| 1억 9,200만 | 약 250 GiB | 400 GiB 이상 |
| 3억 8,400만 | 약 500 GiB | 800 GiB 이상 |

실험 스크립트가 시작 전에 이 값이 각 worker 디스크의 80% 이내인지, 루트(`/`)에 20 GiB·결과 볼륨에 10 GiB 이상 남았는지 검사하고 부족하면 실행하지 않습니다(행 크기는 최근 결과의 실측값, 없으면 `AWS_ROW_BYTES` 또는 1000 B. 건너뛰기: `AWS_SKIP_DISK_CHECK=1`). 증설은 AWS_ARCHITECTURE.md 5절.

## 2. 실행: 배치

한 번에 돌리기에는 길어서 **배치**(`experiments/batches/*.list`)로 나눴습니다. 배치 하나가 tmux 세션 한 번에 끝나도록 잡았고, 배치 사이에는 결과를 확인하고 인스턴스를 중지해도 됩니다.

| 배치 | 실험 | 예상 시간 (처리량 5만 / 2만 건/s) | 비고 |
|---|---|---|---|
| `sf-1-calibrate` | 006m, 012m, 012m-i16 | 약 2 / 3시간 | 처리량·행 크기·검증 속도 보정, driver 병목 확인 |
| `sf-2-medium` | 024m, 048m | 약 2.5 / 5시간 | |
| `sf-3-large` | 096m | 약 3 / 6시간 | |
| `sf-4-extended-192m` (선택) | 192m | 약 5 / 11시간 | worker EBS 400 GiB 이상 |
| `sf-5-extended-384m` (선택) | 384m | 약 9.5 / 22시간 | worker EBS 800 GiB 이상, 예산 확인 |

예상 시간 = 부하 4단계(4 × SF ÷ 처리량) + 실험당 준비·정리 약 25분이고 검증(RowCounter) 시간은 빠져 있습니다. 배치 1 뒤에는 `plan`이 실측값으로 다시 계산합니다.

```bash
bash scripts/aws.sh plan  experiments/batches/sf-1-calibrate.list    # 예상 시간·디스크
bash scripts/aws.sh batch experiments/batches/sf-1-calibrate.list    # 예상표 → yes 한 번 → 순서대로 실행
bash scripts/aws.sh batch --yes experiments/batches/<배치>.list       # 확인 생략(무인)
bash scripts/aws.sh experiment experiments/sf-w6/sf-w6-024m.env      # 실험 하나만
```

배치 1 뒤에 확인합니다.

1. **driver 병목**: SF 1,200만에서 키트 JVM 수만 바꿔 비교합니다(아래 2.1의 결과로 12개를 선택함).
2. **남은 시간**: `bash scripts/aws.sh plan experiments/batches/sf-2-medium.list experiments/batches/sf-3-large.list`
3. **디스크**: `df -h /srv/bigdata/worker-root/workers/*`, 실행 중 최고 사용량은 Grafana "HDFS 사용량".

진행 상황은 `tmux attach -t sf`, 다른 창에서 `tail -f /srv/bigdata/observability/runs/<폴더>/experiment.log`, 또는 Grafana로 봅니다. 한 실험이 실패하면 `FAILED` 표시를 남기고 다음 실험으로 넘어가고, Ctrl-C는 진행 중인 실험을 정리한 뒤 배치 전체를 멈춥니다.

### 2.1 driver 병목 확인 결과 (키트 JVM 수 선택)

SF 1,200만, worker 6개, 나머지 조건 동일. 처리량 = SF ÷ 측정 시간.

| JVM 수 | 처리량 Run 1 / Run 2 (건/s) | 낮은 값 | driver 평균 / 최대 코어 (8 vCPU) | 포화 샘플(≥7.6코어) |
|---|---|---|---|---|
| 8 (`012m`) | 34,453 / 33,121 | 33,121 | 4.7~4.9 / 6.8 | 0% |
| **12 (`012m-i12`)** | 39,399 / 36,370 | **36,370** | 5.1~5.4 / 7.5 | 0% |
| 16 (`012m-i16`) | 35,155 / 35,898 | 35,155 | 6.0 / 7.85 | 16~17% |

- 8개는 부하가 부족합니다(12개에서 약 10% 증가). 16개는 driver CPU가 포화되어 처리량이 오히려 줄었습니다. 그래서 **12개**로 정했습니다.
- 동시 요청 ÷ 처리량으로 역산한 평균 지연은 약 2.4 → 3.2 → 4.5 ms입니다. 동시성을 50% 늘렸을 때 처리량은 12%만 늘었으므로, 12개는 SUT 포화 지점 근처입니다.
- SF 시리즈는 JVM 12개로 측정합니다. 12M 지점은 `012m-i12` 결과를 쓰고, 6M 지점은 JVM 8개로만 측정돼 있습니다(`006m`을 12개로 다시 돌리면 시리즈에 포함 가능, 약 30분). 실험 파일(`experiments/sf-w6/*.env`)은 모두 12로 바꿨고, 이미 측정한 결과의 실제 값은 각 결과의 `meta/params.env`에 남아 있습니다.

### 2.2 실험 파일

| 변수 | 의미 |
|---|---|
| `EXPERIMENT_NAME` | 결과 폴더 이름 (`[a-z0-9-]`) |
| `AWS_WORKERS` | worker 수 (2~6) |
| `RECORDS_PER_WORKER` | worker당 측정 레코드 수. SF(`DATABASE_RECORDS_COUNT`) = 이 값 × worker 수 |
| `WARMUP_RECORDS_PER_WORKER` | (선택) worker당 워밍업 레코드 수. 생략하면 측정과 같음 |
| `NUM_INSTANCES_PER_CLIENT` | 키트 JVM 수. SF가 이 값으로 나누어떨어져야 함 |
| `AWS_SPLIT_MIB`, `AWS_FLUSH_MIB` | 리전 분할 기준·MemStore flush 크기(MiB), flush < split |
| `STATUS_INTERVAL_SEC` | (선택) 측정 중 리전 배치 기록 간격, 기본 600초 |

worker당 자원과 cpuset은 `.env.aws`에서만 정합니다(실험 파일에 넣으면 거부). 키트 파라미터(`Benchmark_Parameters.sh`)는 실험마다 위 값으로 만든 사본을 driver에 넣고, 사본은 결과 폴더에 남습니다.

### 2.3 실험 하나가 하는 일

preflight → 이미지 빌드 → 이전 클러스터 정상 종료 → HDFS·HBase 데이터 초기화(결과·Prometheus·Grafana는 유지) → 기동 → smoke-test → 키트 파라미터 적용·실행 환경 기록 → 키트 실행(측정 중 리전 배치·자원 주기 기록) → 결과 수집(키트 로그, Prometheus 지표, 컨테이너 로그) → 정상 종료 → 요약·압축. 중간에 실패하거나 Ctrl-C로 멈춰도 수집·정상 종료·압축은 실행됩니다.

## 3. 결과 정리

### 3.1 결과 폴더

`/srv/bigdata/observability/runs/<UTC 시각>-<실험 이름>/` (같은 이름의 `.tar.gz`도 생성)

| 경로 | 내용 |
|---|---|
| `summary.md`, `summary.json` | 요약: Run별 시간, IoTps, 키트 시간 조건, 검증, 지연, 행 크기 |
| `experiment.log`, `FAILED` | 자동화 전체 출력, 실패 표시(실패했을 때만) |
| `smoke-test.txt`, `stop-cluster.txt` | 기동 직후 점검, 정상 종료 과정 |
| `cluster-status-before/after.txt`, `status/` | 키트 전·후와 측정 중 리전 배치, `docker stats` |
| `kit/` | 키트 콘솔(원본·타임스탬프본), 결과 로그, `logs/`, Run별 `db*.dat`(`run1-dat/`, `run2-dat/`), 사용한 `Benchmark_Parameters.sh` |
| `prometheus/` | 측정 구간의 대시보드 지표(JSON, 15초 간격) |
| `containers.log.gz` | 전체 컨테이너 로그 |
| `meta/` | 실험 조건, `.env.aws`(비밀번호 제외), 커밋 해시, 설정 사본, 호스트·EC2 사양(EBS 볼륨 ID 포함), 컨테이너별 실제 CPU·메모리, JVM 명령행, 키트 시작·종료 시각, 테이블 크기 |

공시와 보고서에 필요한 하드웨어·소프트웨어 사양은 `meta/`에 모두 있습니다.

### 3.2 비교표

```bash
R=/srv/bigdata/observability/runs
bash scripts/aws.sh compare-sf $R/*-sf-w6-012m-i12/ $R/*-sf-w6-024m/ $R/*-sf-w6-048m/ $R/*-sf-w6-096m/
```

JVM 12개 결과만 묶습니다. JVM 8개로 측정한 `006m`·`012m` 결과를 함께 넣으면 설정이 섞여 거부됩니다(`006m`을 12개로 다시 측정했다면 `$R/*-sf-w6-006m/`의 최근 결과를 앞에 추가). 같은 실험을 다시 돌렸으면 가장 최근 결과만 씁니다.

SF 순으로 Run 1·2 IoTps, 대표 IoTps(낮은 값), 가장 작은 SF 대비 비율, 측정·검증 시간, p99, 검증 결과, 키트 시간 조건을 보여 줍니다. Run 1·2 차이가 측정 편차이므로, SF 간 차이가 이보다 작으면 의미 있는 차이로 보기 어렵습니다.

### 3.3 로컬로 받기

```bash
mkdir -p results/aws
scp -i ~/.ssh/id_ed25519 "ubuntu@$(terraform -chdir=infra/aws output -raw public_ip):/srv/bigdata/observability/runs/*.tar.gz" results/aws/
cd results/aws && for f in *.tar.gz; do tar -xzf "$f"; done
python3 scripts/aws-summarize.py compare-sf results/aws/*-sf-w6-012m-i12/ results/aws/*-sf-w6-0[249][468]m/   # 로컬에서도 같은 스크립트 사용 가능
```

`results/`는 gitignore 대상입니다. 최종 결과를 저장소에 남길 때는 별도 브랜치에 `git add -f`로 올립니다(로컬 측정의 `final` 브랜치와 같은 방식).

## 4. 값 계산 기준

`summary.md`와 `plan`이 아래 식을 씁니다. 새 실험 파일을 만들 때 참고합니다.

```
처리량 R        = 레코드 수 ÷ 단계 시간 (워밍업·측정 중 느린 쪽을 쓰면 시간 추정이 보수적)
키트 시간 조건   SF ≥ R × 1800초 × 여유(1.3)  — 이걸 넘는 SF부터 키트가 IoTps를 출력
행 크기         = hdfs dfs -du -s 첫 열(복제 전 논리 바이트) ÷ 실제 행 수   (meta/usertable-du.txt)
Run당 데이터    = (워밍업 + 측정) × 1.04 × 행 크기    — 키트는 워밍업 데이터를 지우지 않고 측정을 이어 함
분할 크기       ≈ Run당 데이터 ÷ (RegionServer 수 × RegionServer당 목표 리전 수십 개)
flush 크기      ≈ RegionServer 힙에 맞춰 64~128 MiB, 분할 크기보다 작게
worker당 디스크  = Run당 데이터 × 복제 2 × compaction 여유 2 ÷ worker 수 (+ WAL)
```

## 5. 수동 실행과 결과 보관 (자동화 없이)

자동화를 쓰지 않거나 문제를 확인할 때의 방법입니다. 키트는 매 Run 시작 시 테이블을 초기화하므로 이전 결과를 먼저 보관합니다.

```bash
bash scripts/aws.sh up -d && bash scripts/aws.sh smoke
bash scripts/aws.sh exec driver ./TPCx-IoT-master.sh Hbase      # 파라미터는 config/driver/Benchmark_Parameters.sh

# 결과 보관: 키트 작업본 전체가 /srv/bigdata/observability/kit-work 에 있음(top-level 결과 + logs/)
run_dir="/srv/bigdata/observability/runs/$(date -u +%Y%m%dT%H%M%SZ)-manual"
mkdir -p "$run_dir"
sudo cp -a /srv/bigdata/observability/kit-work "$run_dir/kit-work"
bash scripts/aws.sh logs --no-color > "$run_dir/containers.log"
git rev-parse HEAD > "$run_dir/git-commit.txt"
cp -a config compose.yaml compose.aws.yaml "$run_dir/"
bash scripts/aws.sh stop
```

- driver를 다시 만들면 원본 키트와 `config/driver`를 다시 복사하므로 같은 이름의 작업 파일은 덮어써집니다. 실행 직후 보관합니다.
- `.env.aws`와 비밀번호가 들어간 `compose config` 출력은 결과에 넣지 않습니다. Run 1·2 사이에는 설정을 바꾸지 않습니다(규격 2.4).

## 6. 선택 실험: worker 확장 (weak scaling)

worker 수(2 → 4 → 6)를 바꾸고 worker당 자원·worker당 레코드 수를 고정하는 실험입니다. 이상적이면 IoTps가 worker 수에 비례합니다(확장 효율 E(N) = [IoTps(N)/IoTps(2)] ÷ (N/2) = 1.0).

1. `bash scripts/aws.sh experiment experiments/pilot-w2.env` → `summary.md`의 추천 `RECORDS_PER_WORKER`·`AWS_SPLIT_MIB`를 `weak-w2/w4/w6.env` 세 파일에 같은 값으로 넣습니다(비어 있거나 서로 다르면 실행 거부).
2. `bash scripts/aws.sh batch experiments/batches/weak-scaling.list` (구성당 약 3시간 + 검증)
3. `bash scripts/aws.sh compare /srv/bigdata/observability/runs/*-weak-w*/`

driver 병목은 `pilot-w6.env`와 `pilot-w6-i16.env`를 비교해 확인합니다.

## 7. 주의

- **데이터 초기화**: 실험마다 HDFS·HBase 데이터를 지웁니다. 결과·Prometheus·Grafana 데이터는 유지됩니다.
- **수동 명령과 섞지 않기**: 실험이 도는 동안 `aws.sh up/stop/down`을 따로 실행하지 않습니다.
- **balancer**: `hbase.balancer.period`는 기본값(300000 ms)입니다. 각 Run 초반에는 리전이 RegionServer 하나에 몰립니다(ARCHITECTURE.md 8절). 값을 바꾸면 공시 대상입니다.
- **비용**: 배치 사이와 쉬는 동안 `bash infra/aws/power.sh stop`.

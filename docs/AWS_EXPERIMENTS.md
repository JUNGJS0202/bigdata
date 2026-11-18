# AWS 실험 실행 (weak scaling, 자동화)

[AWS_SETUP.md](AWS_SETUP.md)로 환경을 만든 뒤, 이 문서대로 실험을 돌립니다.
실험마다 **실험 파일**(`experiments/*.env`) 하나를 만들고 아래 명령 하나로 실행합니다. 데이터 초기화, 기동, 키트 실행, 결과 보존, 정상 종료까지 자동으로 합니다.

```bash
bash scripts/aws.sh experiment experiments/pilot-w2.env
```

worker 6개를 고정하고 SF를 2배씩 늘리는 별도 실험은 [AWS_SF_EXPERIMENTS.md](AWS_SF_EXPERIMENTS.md)를 참고합니다.

## 1. 실험 설계 요약

| 구분 | 내용 |
|---|---|
| 방식 | weak scaling. worker 수만 2 → 4 → 6으로 바꾸고, **worker당 자원과 worker당 레코드 수는 고정** |
| worker당 자원 (고정) | CPU 쿼터 3, 메모리 12g, EBS gp3 1개(3000 IOPS, 125 MiB/s). `.env.aws`에서만 정함 |
| 고정 조건 | master·driver·모니터링 자원, 키트 인스턴스 수, 스레드 10(규격), 분할 기준·flush, balancer 기본값(5분) |
| 바뀌는 것 | `AWS_WORKERS`, 그리고 그에 비례하는 총 레코드 수(= worker당 레코드 수 × worker 수) |
| 규격 조건 | 워밍업·측정 각각 1800초 이상, Run 1·Run 2, 복제 수 ≥ 2, 행 수 ≥ 설정 레코드 수 |
| 주 지표 | IoTps(Run 1·2, 낮은 값 비교), 확장 효율 E(N) = [IoTps(N)/IoTps(2)] ÷ (N/2) |
| 부 지표 | INSERT 지연(평균·p99), 비용 효율(시간당 비용 ÷ IoTps, 비공식) |
| 진단 | 컨테이너별 CPU·메모리, RegionServer별 리전 수·쓰기 요청, flush·compaction 대기열, GC, driver CPU |

## 2. 실험 파일

`experiments/`에 예비 측정 3개와 본 측정 3개가 있습니다.

| 파일 | 용도 |
|---|---|
| `pilot-w2.env` | 예비 측정. worker 2개의 처리량·행 크기·검증 시간 → 본 측정 레코드 수의 기준 |
| `pilot-w6.env` | 예비 측정. worker 6개, 인스턴스 8개 |
| `pilot-w6-i16.env` | 예비 측정. worker 6개, 인스턴스 16개. `pilot-w6`과 비교해 driver 병목 확인 |
| `weak-w2.env`, `weak-w4.env`, `weak-w6.env` | 본 측정. 세 파일은 `AWS_WORKERS`만 다르고 나머지가 같아야 함(스크립트가 검사) |

| 변수 | 필수 | 의미 |
|---|---|---|
| `EXPERIMENT_NAME` | 예 | 결과 폴더 이름에 쓰임 (`[a-z0-9-]`) |
| `AWS_WORKERS` | 예 | worker 수 (2~6) |
| `RECORDS_PER_WORKER` | 예 | worker당 측정 레코드 수. 총 `DATABASE_RECORDS_COUNT` = 이 값 × worker 수 |
| `WARMUP_RECORDS_PER_WORKER` | 아니오 | worker당 워밍업 레코드 수. 생략하면 `RECORDS_PER_WORKER`와 같음 |
| `NUM_INSTANCES_PER_CLIENT` | 예 | 키트 인스턴스(JVM) 수. 총 레코드 수가 이 값으로 나누어떨어져야 함 |
| `AWS_SPLIT_MIB`, `AWS_FLUSH_MIB` | 예 | 리전 분할 기준·MemStore flush 크기(MiB). flush < split |
| `STATUS_INTERVAL_SEC` | 아니오 | 측정 중 리전 배치 기록 간격(기본 600초) |

- worker당 자원(`AWS_WORKER_CPUS`, `AWS_WORKER_MEMORY`, `AWS_MASTER_CPUS`)과 cpuset은 실험 파일에 넣을 수 없습니다. 넣으면 실행 전에 거부합니다.
- `Benchmark_Parameters.sh`는 실험마다 `config/driver/` 원본에서 위 값으로 바꾼 사본을 만들어 driver에 넣습니다. 저장소의 원본은 바뀌지 않고, 사본은 결과 폴더(`kit/Benchmark_Parameters.sh`)에 남습니다.

## 3. 진행 순서

장시간 실행되므로 **반드시 tmux 안에서** 실행합니다. SSH가 끊겨도 계속 돕니다.

```bash
tmux new -s exp          # 다시 붙기: tmux attach -t exp, 떼기: Ctrl-b d
cd ~/bigdata
```

### 3.1 예비 측정

```bash
bash scripts/aws.sh experiment experiments/pilot-w2.env
```

실행 전에 HDFS·HBase 데이터 초기화 확인을 묻습니다(`yes` 입력). 끝나면 요약이 화면에 나오고 `summary.md`로도 저장됩니다.
1800초 미만이라 키트가 IoTps를 내지 않고 "No Performance Metric"이 나오는 것은 정상입니다. 요약표의 `IoTps(계산)`은 키트와 같은 식으로 계산한 비교용 값입니다.

요약에서 확인할 것:

1. **추천 `RECORDS_PER_WORKER`**: 두 단계 중 빠른 쪽 처리량 × 1800초 × 1.3 ÷ worker 수. worker당 처리량이 가장 높은 worker 2개 구성을 기준으로 잡아야 모든 구성이 1800초를 넘깁니다.
2. **추천 `AWS_SPLIT_MIB`**: worker당 Run 데이터(워밍업 + 측정) ÷ 목표 리전 20개. `meta/usertable-du.txt`로 잰 행 크기를 씁니다.
3. **검증 시간(V)**: 행 수 검사(RowCounter)에 걸린 시간. 본 측정에서 Run마다 이 시간이 더 걸립니다. 예비 측정 레코드 수에 비례해 늘려 일정을 잡습니다.
4. **EBS 용량**: worker당 Run 데이터 × 복제 2 × 2(compaction 여유)가 200 GiB보다 크면 볼륨을 늘립니다(AWS_SETUP.md 3절).

driver 병목 확인 (선택, 각 수 분):

```bash
bash scripts/aws.sh experiment --yes experiments/pilot-w6.env experiments/pilot-w6-i16.env
bash scripts/aws.sh compare /srv/bigdata/observability/runs/*-pilot-w6*/
```

인스턴스 16개 쪽 처리량이 눈에 띄게 높으면 8개로는 worker 6개를 포화시키지 못한다는 뜻입니다. 그때는 세 `weak-*.env`의 `NUM_INSTANCES_PER_CLIENT`를 16으로 올리고, `pilot-w2`도 16으로 다시 재서 레코드 수를 정합니다. driver CPU는 `status/*-stats.txt`(`bigdata-hbase-driver-1`의 cpu, 8 vCPU면 최대 800%)와 Grafana "CPU 사용 (코어)"로 확인합니다.

### 3.2 본 측정 값 채우기

`weak-w2.env`, `weak-w4.env`, `weak-w6.env` 세 파일에 같은 값을 넣습니다.

```bash
RECORDS_PER_WORKER=<pilot-w2 추천값>
AWS_SPLIT_MIB=<pilot-w2 추천값>
```

비워 두면 실행 전에 거부합니다. 값을 커밋해 두면 어떤 조건으로 측정했는지 저장소에 남습니다.

### 3.3 본 측정

세 구성을 한 번에 순서대로 돌립니다. `--yes`는 데이터 초기화 확인을 생략합니다(사람이 없을 때 필요).

```bash
bash scripts/aws.sh experiment --yes experiments/weak-w2.env experiments/weak-w4.env experiments/weak-w6.env
```

- 구성 하나에 약 3시간 + 검증 시간 2V가 걸립니다(워밍업 39분 + 측정 39분 × Run 2회 + 준비·정리).
- 한 구성이 실패해도 다음 구성으로 넘어가고, 실패한 구성은 결과 폴더에 `FAILED` 파일이 생깁니다.
- 진행 상황: `tmux attach -t exp`, 또는 다른 SSH 창에서 `tail -f /srv/bigdata/observability/runs/<폴더>/experiment.log`. Grafana로도 볼 수 있습니다.

### 3.4 비교

```bash
bash scripts/aws.sh compare /srv/bigdata/observability/runs/*-weak-w*/
```

출력 예시 (형식):

| 실험 | worker | IoTps Run1 / Run2 | IoTps(낮은 값) | 속도 향상 | 확장 효율 | p99 최대(ms) | 규격 조건 |
|---|---|---|---|---|---|---|---|
| weak-w2 | 2 | … | … | 1.00 | 1.00 | … | 충족 |
| weak-w4 | 4 | … | … | … | … | … | 충족 |
| weak-w6 | 6 | … | … | … | … | … | 충족 |

- 이상적인 weak scaling은 속도 향상 = N/2, 효율 = 1.0입니다.
- Run 1·2 차이가 측정 편차입니다. 구성 간 차이가 이보다 작으면 의미 있는 차이로 보기 어렵습니다.
- "규격 조건 미충족"이면 그 구성의 워밍업 또는 측정이 1800초 미만이었거나 검증이 실패한 것입니다. 키트의 30분 검사는 두 단계가 **모두** 1800초 미만일 때만 IoTps를 막는 버그가 있어(`TPCx-IoT-master.sh` 265행), 키트가 IoTps를 냈더라도 이 열로 다시 확인합니다.

## 4. 실험 하나가 하는 일

| 순서 | 내용 | 기록 파일 |
|---|---|---|
| 1 | 실험 파일 검증(모든 파일을 먼저 검사) | 화면 |
| 2 | preflight (CPU·메모리·디스크) | `meta/preflight.txt` |
| 3 | 이미지 빌드(캐시 사용) | `meta/build.txt` |
| 4 | 이전 클러스터 정상 종료 → `down` | `meta/previous-stop.txt` |
| 5 | HDFS·HBase·ZooKeeper 데이터 초기화(마운트 지점, Prometheus·Grafana·결과는 유지) | `experiment.log` |
| 6 | 기동(`AWS_WORKERS`개 worker) → smoke-test | `smoke-test.txt` |
| 7 | 키트 파라미터 적용, 실행 환경 기록 | `kit/Benchmark_Parameters.sh`, `meta/*` |
| 8 | 키트 실행. 콘솔 원본·타임스탬프본 저장, Run마다 `db*.dat` 보존 | `kit/` |
| 9 | 측정 중 `STATUS_INTERVAL_SEC`마다 리전 배치·컨테이너 자원 기록(driver에서 조회, SUT 부하 없음) | `status/` |
| 10 | 결과 수집: 키트 로그, 종료 직후 리전 배치, usertable 크기, Prometheus 지표, 컨테이너 로그 | 아래 표 |
| 11 | 정상 종료(`stop-cluster.sh`) | `stop-cluster.txt` |
| 12 | 요약 작성, 폴더 전체 압축 | `summary.md`, `summary.json`, `<폴더>.tar.gz` |

중간에 실패하거나 Ctrl-C로 멈춰도 10~12단계는 실행됩니다(가능한 만큼 수집하고 클러스터를 정상 종료).

## 5. 결과 폴더

`/srv/bigdata/observability/runs/<UTC 시각>-<실험 이름>/` (같은 이름의 `.tar.gz`도 생성)

| 경로 | 내용 |
|---|---|
| `summary.md`, `summary.json` | 요약(시간, IoTps, 검증, 지연, 다음 실험값 추천) |
| `experiment.log` | 자동화 스크립트 전체 출력 |
| `FAILED` | 끝까지 진행되지 않았을 때만 생성 |
| `smoke-test.txt` | 기동 직후 기능 점검 |
| `cluster-status-before.txt`, `cluster-status-after.txt` | 키트 전·후 리전 배치와 HDFS 상태 |
| `status/<시각>-cluster.txt`, `status/<시각>-stats.txt` | 측정 중 주기 기록(리전 배치, `docker stats`) |
| `stop-cluster.txt` | 정상 종료 과정과 컨테이너 종료 코드 |
| `kit/kit-console.txt`, `kit/kit-console-ts.txt` | 키트 콘솔 원본, 줄마다 UTC 시각을 붙인 사본 |
| `kit/TPCx-IoT-result-*.log`, `kit/logs/` | 키트가 남기는 결과 로그 전체 |
| `kit/run1-dat/`, `kit/run2-dat/` | Run별 YCSB 결과(`db*.dat`). 키트가 Run 2에서 같은 이름으로 덮어쓰므로 따로 보존 |
| `kit/Benchmark_Parameters.sh` | 이 실험에 쓴 키트 파라미터 |
| `prometheus/index.json`, `prometheus/NN.json` | 측정 구간의 대시보드 지표(Prometheus `query_range` 결과, 15초 간격) |
| `containers.log.gz` | 전체 컨테이너 로그 |
| `meta/params.env` | 실험 조건(worker 수, 레코드 수, worker당 자원 등) |
| `meta/experiment.env`, `meta/env.aws.txt` | 실험 파일, `.env.aws`(비밀번호 제외) |
| `meta/git.txt`, `meta/git-diff.patch` | 커밋 해시와 커밋 안 된 변경 |
| `meta/config.tar.gz`, `meta/compose-config.yaml` | 설정 사본, 병합된 Compose 설정(비밀번호 가림) |
| `meta/host.txt`, `meta/ec2.txt` | OS, CPU 토폴로지, 메모리, 디스크(EBS 볼륨 ID), Docker 버전, 인스턴스 유형·ID·AZ·AMI |
| `meta/resources.txt` | 컨테이너별 실제 적용 CPU 쿼터·cpuset·메모리 (worker당 자원 고정 확인) |
| `meta/jvm.txt` | 컨테이너별 Java 명령행 (힙 확인) |
| `meta/window.env` | 키트 시작·종료 시각(epoch). Grafana에서 같은 구간을 볼 때 사용 |
| `meta/usertable-du.txt` | 마지막 Run 뒤 테이블 크기(행 크기 계산용) |

공시(`DISCLOSURE.md`)와 보고서에 필요한 하드웨어·소프트웨어 사양은 `meta/`에 모두 있습니다.

### 5.1 로컬 PC로 받기

로컬 PC(Git Bash)에서:

```bash
mkdir -p results/aws
scp -i ~/.ssh/bigdata.pem 'ubuntu@<퍼블릭 IP>:/srv/bigdata/observability/runs/*.tar.gz' results/aws/
cd results/aws && for f in *.tar.gz; do tar -xzf "$f"; done
```

`results/`는 gitignore 대상입니다. 최종 결과를 저장소에 남길 때는 로컬 측정 때처럼 별도 브랜치에 `git add -f`로 올립니다.
요약만 다시 만들거나 비교할 때는 로컬에서도 같은 스크립트를 쓸 수 있습니다(Python 3만 필요).

```bash
python3 scripts/aws-summarize.py summary results/aws/<폴더>
python3 scripts/aws-summarize.py compare results/aws/*-weak-w*/
```

## 6. 주의

- **데이터 초기화**: 실험마다 HDFS·HBase 데이터를 지웁니다. 이전 실험의 테이블이 필요하면 미리 받아 두세요. 결과 폴더, Prometheus·Grafana 데이터는 지우지 않습니다.
- **수동 명령과 섞지 않기**: 실험이 도는 동안 `aws.sh up/stop/down`을 따로 실행하지 마세요. 실험 파일 없이 클러스터만 띄우려면 `bash scripts/aws.sh up -d`(worker 수는 `.env.aws`의 `AWS_WORKERS`)를 씁니다.
- **balancer**: `hbase.balancer.period`는 기본값(300000 ms)입니다. 각 Run 초반에는 리전이 RegionServer 하나에 몰립니다(ARCHITECTURE.md 8절). `status/`와 Prometheus의 리전 수 지표로 분산 시점을 확인해 보고서에 적습니다. 값을 바꾸면 공시 대상입니다.
- **비용**: 실험이 끝나면 인스턴스를 중지합니다(AWS_SETUP.md 9절).

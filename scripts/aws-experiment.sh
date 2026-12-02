#!/usr/bin/env bash
# 실험 파일(experiments/*.env)을 차례로 실행하고 결과를 보존한다. 실행: bash scripts/aws.sh experiment [--yes] <파일>...
# 실험 하나의 순서:
#   점검(preflight) → 이미지 빌드 → 이전 클러스터 종료 → HDFS·HBase 데이터 초기화 → 기동 → smoke-test
#   → 키트 파라미터 적용 → 환경 기록 → 키트 실행(주기적 리전 기록) → 결과 수집 → 정상 종료 → 요약·압축
# 결과: /srv/bigdata/observability/runs/<UTC 시각>-<실험 이름>/ 와 같은 이름의 .tar.gz
# 장시간 실행되므로 tmux 안에서 실행한다(docs/AWS_EXPERIMENTS.md).
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -n ${COMPOSE_FILE:-} ]] || { echo 'Run via: bash scripts/aws.sh experiment ...' >&2; exit 2; }

RUNS_ROOT=${AWS_RUNS_ROOT:-/srv/bigdata/observability/runs}
KIT_WORK=/srv/bigdata/observability/kit-work   # compose.aws.yaml의 driver 마운트와 같아야 한다
compose=(docker compose --profile monitoring)

assume_yes=false
files=()
for arg in "$@"; do
  case $arg in
    -y|--yes) assume_yes=true ;;
    -*) echo "Unknown option: $arg" >&2; exit 2 ;;
    *) files+=("$arg") ;;
  esac
done
(( ${#files[@]} > 0 )) || { echo 'Usage: bash scripts/aws.sh experiment [--yes] experiments/<name>.env ...' >&2; exit 2; }

log() { printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

# 실험 파일 검증. 몇 시간짜리 실행 도중이 아니라 시작 전에 모든 파일을 확인한다.
check_experiment() (
  local f=$1
  [[ -f $f ]] || die "$f: not found"
  # worker당 자원은 실험 사이에 고정해야 하므로 .env.aws에서만 정한다.
  if grep -Eq '^[[:space:]]*(export[[:space:]]+)?(AWS_WORKER_CPUS|AWS_WORKER_MEMORY|AWS_MASTER_CPUS|AWS_[A-Z]*CPUSET)=' "$f"; then
    die "$f: per-worker/host resources belong in .env.aws, not in experiment files"
  fi
  set -a; source "$f"; set +a
  [[ ${EXPERIMENT_NAME:-} =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "$f: EXPERIMENT_NAME must match [a-z0-9-]+"
  [[ ${AWS_WORKERS:-} =~ ^[2-6]$ ]] || die "$f: AWS_WORKERS must be 2..6"
  [[ -n ${RECORDS_PER_WORKER:-} ]] || die "$f: RECORDS_PER_WORKER is empty — 예비 측정(pilot) summary.md의 추천값을 넣으세요"
  for v in RECORDS_PER_WORKER NUM_INSTANCES_PER_CLIENT AWS_SPLIT_MIB AWS_FLUSH_MIB; do
    [[ ${!v:-} =~ ^[1-9][0-9]*$ ]] || die "$f: $v must be a positive integer"
  done
  local warm=${WARMUP_RECORDS_PER_WORKER:-$RECORDS_PER_WORKER}
  [[ $warm =~ ^[1-9][0-9]*$ ]] || die "$f: WARMUP_RECORDS_PER_WORKER must be a positive integer"
  (( RECORDS_PER_WORKER * AWS_WORKERS % NUM_INSTANCES_PER_CLIENT == 0 && warm * AWS_WORKERS % NUM_INSTANCES_PER_CLIENT == 0 )) \
    || die "$f: total records must be divisible by NUM_INSTANCES_PER_CLIENT"
  (( AWS_FLUSH_MIB < AWS_SPLIT_MIB )) || die "$f: AWS_FLUSH_MIB must be smaller than AWS_SPLIT_MIB"
  echo "  $f: $EXPERIMENT_NAME workers=$AWS_WORKERS records=$((RECORDS_PER_WORKER * AWS_WORKERS)) warmup=$((warm * AWS_WORKERS)) instances=$NUM_INSTANCES_PER_CLIENT split=${AWS_SPLIT_MIB}MiB"
)

running_containers() { "${compose[@]}" ps -q --status running 2>/dev/null | wc -l | tr -d '[:space:]'; }

# HDFS·HBase·ZooKeeper 데이터만 지운다. EBS 마운트 지점 자체, lost+found, Prometheus·Grafana·결과는 남긴다.
# 컨테이너가 root로 쓴 파일이라 sudo 대신 우리 이미지를 일회용 컨테이너로 써서 지운다.
reset_data() {
  (( $(running_containers) == 0 )) || die 'containers still running; refusing to reset data'
  [[ -d /srv/bigdata/master && -d /srv/bigdata/worker-root/workers ]] || die 'data directories missing (docs/AWS_ARCHITECTURE.md 4절)'
  if [[ $assume_yes != true ]]; then
    read -r -p "HDFS/HBase 데이터(/srv/bigdata/master, /srv/bigdata/worker-root/workers/*)를 지웁니다. 계속하려면 yes: " answer
    [[ $answer == yes ]] || die 'aborted by user'
  fi
  docker run --rm --network none --entrypoint bash \
    -v /srv/bigdata/master:/r/master -v /srv/bigdata/worker-root/workers:/r/workers \
    bigdata-hbase:local -c '
      find /r/master -mindepth 1 -maxdepth 1 ! -name lost+found -exec rm -rf {} +
      find /r/workers -mindepth 2 -maxdepth 2 ! -name lost+found -exec rm -rf {} +'
  log 'data reset done'
}

wait_driver_ready() {
  for ((i=0; i<120; i++)); do
    if "${compose[@]}" exec -T driver bash -c 'pgrep -x sshd >/dev/null && test -x /opt/tpcx-iot/TPCx-IoT-master.sh' 2>/dev/null; then return 0; fi
    sleep 5
  done
  die 'driver did not become ready in 10 minutes'
}

write_params() {
  local out=$1
  sed -E \
    -e "s/^NUM_INSTANCES_PER_CLIENT=.*/NUM_INSTANCES_PER_CLIENT=$NUM_INSTANCES_PER_CLIENT/" \
    -e "s/^DATABASE_RECORDS_COUNT=.*/DATABASE_RECORDS_COUNT=$DATABASE_RECORDS_COUNT/" \
    -e "s/^WARMUP_RECORDS_COUNT=.*/WARMUP_RECORDS_COUNT=$WARMUP_RECORDS_COUNT/" \
    config/driver/Benchmark_Parameters.sh > "$out"
  sed -i "1i # 생성됨: scripts/aws-experiment.sh, 실험 $EXPERIMENT_NAME. 아래 주석의 값보다 실제 대입값이 우선합니다." "$out"
  for k in NUM_INSTANCES_PER_CLIENT DATABASE_RECORDS_COUNT WARMUP_RECORDS_COUNT; do
    grep -qx "$k=${!k}" "$out" || die "failed to set $k in Benchmark_Parameters.sh"
  done
}

capture_meta() {
  local m=$1/meta
  { git rev-parse HEAD; git status --porcelain; } > "$m/git.txt"
  git diff --quiet || git diff > "$m/git-diff.patch"
  cp "$EXPERIMENT_FILE" "$m/experiment.env"
  grep -v '^GRAFANA_ADMIN_PASSWORD' .env.aws > "$m/env.aws.txt"
  tar -czf "$m/config.tar.gz" config compose.yaml compose.aws.yaml
  "${compose[@]}" config 2>/dev/null | sed -E 's/(GF_SECURITY_ADMIN_PASSWORD:).*/\1 "***"/' > "$m/compose-config.yaml"
  {
    echo '## uname'; uname -a
    echo '## os-release'; cat /etc/os-release
    echo '## lscpu'; lscpu
    echo '## lscpu -e'; lscpu -e=CPU,CORE,SOCKET,NODE
    echo '## free -g'; free -g
    echo '## lsblk (SERIAL = EBS volume id)'; lsblk -o NAME,SIZE,TYPE,MODEL,SERIAL,MOUNTPOINT
    echo '## df'; df -h /srv/bigdata/master /srv/bigdata/observability /srv/bigdata/worker-root/workers/* 2>/dev/null
    echo '## docker'; docker version; docker compose version
  } > "$m/host.txt" 2>&1
  # EC2 인스턴스 메타데이터(IMDSv2). EC2가 아니면 비어 있다.
  local token
  token=$(curl -s -m 2 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300' || true)
  for k in instance-type instance-id placement/availability-zone ami-id; do
    printf '%s=%s\n' "$k" "$(curl -s -m 2 -H "X-aws-ec2-metadata-token: $token" "http://169.254.169.254/latest/meta-data/$k" || true)"
  done > "$m/ec2.txt"
  # 컨테이너별 실제 적용 자원(worker당 자원 고정 확인용)과 JVM 명령행(힙 확인용)
  docker inspect --format '{{.Name}} cpus={{.HostConfig.NanoCpus}} cpuset={{.HostConfig.CpusetCpus}} memory={{.HostConfig.Memory}}' \
    $("${compose[@]}" ps -q) > "$m/resources.txt"
  "${compose[@]}" ps -a > "$m/containers.txt"
  {
    for svc in master driver; do echo "## $svc"; "${compose[@]}" exec -T "$svc" ps -eo pid,args | grep '[j]ava' || true; done
    for ((i=1; i<=AWS_WORKERS; i++)); do echo "## worker-$i"; "${compose[@]}" exec -T --index "$i" worker ps -eo pid,args | grep '[j]ava' || true; done
  } > "$m/jvm.txt"
}

run_one() (
  set -euo pipefail
  EXPERIMENT_FILE=$1
  set -a; source "$EXPERIMENT_FILE"; set +a
  WARMUP_RECORDS_PER_WORKER=${WARMUP_RECORDS_PER_WORKER:-$RECORDS_PER_WORKER}
  STATUS_INTERVAL_SEC=${STATUS_INTERVAL_SEC:-600}
  export DATABASE_RECORDS_COUNT=$((RECORDS_PER_WORKER * AWS_WORKERS))
  export WARMUP_RECORDS_COUNT=$((WARMUP_RECORDS_PER_WORKER * AWS_WORKERS))

  run_id="$(date -u +%Y%m%dT%H%M%SZ)-$EXPERIMENT_NAME"
  run_dir=$RUNS_ROOT/$run_id
  mkdir -p "$run_dir"/{meta,status,kit,prometheus}
  exec > >(tee -a "$run_dir/experiment.log") 2>&1
  log "experiment $EXPERIMENT_NAME → $run_dir"

  {
    echo "EXPERIMENT_NAME=$EXPERIMENT_NAME"; echo "AWS_WORKERS=$AWS_WORKERS"
    echo "RECORDS_PER_WORKER=$RECORDS_PER_WORKER"; echo "WARMUP_RECORDS_PER_WORKER=$WARMUP_RECORDS_PER_WORKER"
    echo "DATABASE_RECORDS_COUNT=$DATABASE_RECORDS_COUNT"; echo "WARMUP_RECORDS_COUNT=$WARMUP_RECORDS_COUNT"
    echo "NUM_INSTANCES_PER_CLIENT=$NUM_INSTANCES_PER_CLIENT"
    echo "AWS_SPLIT_MIB=$AWS_SPLIT_MIB"; echo "AWS_FLUSH_MIB=$AWS_FLUSH_MIB"
    echo "AWS_WORKER_CPUS=${AWS_WORKER_CPUS:-3}"; echo "AWS_WORKER_MEMORY=${AWS_WORKER_MEMORY:-12g}"; echo "AWS_MASTER_CPUS=${AWS_MASTER_CPUS:-2}"
  } > "$run_dir/meta/params.env"

  sampler=''
  cluster_up=false
  finished=false
  finalize() {
    local rc=$?
    set +e
    [[ -n $sampler ]] && kill "$sampler" 2>/dev/null && wait "$sampler" 2>/dev/null
    if [[ $cluster_up == true ]]; then
      log 'collecting results'
      STATUS_SERVICE=driver bash scripts/cluster-status.sh > "$run_dir/cluster-status-after.txt" 2>&1
      "${compose[@]}" exec -T driver hdfs dfs -du -s /hbase/data/default/usertable > "$run_dir/meta/usertable-du.txt" 2>&1
      [[ -d $KIT_WORK/logs ]] && cp -r --preserve=timestamps "$KIT_WORK/logs" "$run_dir/kit/"
      cp --preserve=timestamps "$KIT_WORK"/TPCx-IoT-result-*.log "$run_dir/kit/" 2>/dev/null
      [[ -f $run_dir/meta/window.env ]] && python3 scripts/aws-summarize.py prom "$run_dir"
      "${compose[@]}" logs --no-color --timestamps 2>&1 | gzip > "$run_dir/containers.log.gz"
      log 'stopping cluster'
      bash scripts/stop-cluster.sh > "$run_dir/stop-cluster.txt" 2>&1
      cat "$run_dir/stop-cluster.txt"
    fi
    [[ $finished == true ]] || echo "FAILED (exit $rc)" > "$run_dir/FAILED"
    python3 scripts/aws-summarize.py summary "$run_dir" > "$run_dir/summary.md" 2> "$run_dir/summary.err"
    tar -C "$RUNS_ROOT" -czf "$RUNS_ROOT/$run_id.tar.gz" "$run_id"
    log "archived: $RUNS_ROOT/$run_id.tar.gz"
    [[ -s $run_dir/summary.md ]] && cat "$run_dir/summary.md"
  }
  trap finalize EXIT
  # Ctrl-C·SIGTERM에서도 finalize(수집·정상 종료·압축)가 확실히 돌도록 신호를 종료로 바꾼다.
  trap 'log "interrupted"; exit 130' INT
  trap 'log "terminated"; exit 143' TERM

  log 'preflight'
  python3 scripts/aws-preflight.py | tee "$run_dir/meta/preflight.txt"
  log 'build images'
  "${compose[@]}" build > "$run_dir/meta/build.txt" 2>&1 || { tail -30 "$run_dir/meta/build.txt"; die 'image build failed'; }
  if (( $(running_containers) > 0 )); then
    log 'stopping previous cluster'
    bash scripts/stop-cluster.sh > "$run_dir/meta/previous-stop.txt" 2>&1
  fi
  "${compose[@]}" down --remove-orphans > /dev/null 2>&1
  reset_data

  log "starting cluster: $AWS_WORKERS workers"
  cluster_up=true
  "${compose[@]}" up -d
  wait_driver_ready
  log 'smoke test'
  bash scripts/smoke-test.sh > "$run_dir/smoke-test.txt" 2>&1 || { tail -30 "$run_dir/smoke-test.txt"; die 'smoke test failed'; }

  log 'kit parameters'
  "${compose[@]}" exec -T driver bash -c 'rm -rf /opt/tpcx-iot/logs /opt/tpcx-iot/TPCx-IoT-result-*.log'
  write_params "$run_dir/kit/Benchmark_Parameters.sh"
  "${compose[@]}" cp "$run_dir/kit/Benchmark_Parameters.sh" driver:/opt/tpcx-iot/Benchmark_Parameters.sh
  "${compose[@]}" exec -T driver grep -qx "DATABASE_RECORDS_COUNT=$DATABASE_RECORDS_COUNT" /opt/tpcx-iot/Benchmark_Parameters.sh \
    || die 'parameters not applied in driver'
  capture_meta "$run_dir"
  STATUS_SERVICE=driver bash scripts/cluster-status.sh > "$run_dir/cluster-status-before.txt" 2>&1

  # 측정 중 리전 배치·컨테이너 자원을 주기적으로 기록한다(SUT 밖인 driver에서 조회).
  (
    set +e   # 기록 하나가 실패해도 다음 주기에 다시 시도한다
    while true; do
      sleep "$STATUS_INTERVAL_SEC"
      ts=$(date -u +%Y%m%dT%H%M%SZ)
      STATUS_SERVICE=driver bash scripts/cluster-status.sh > "$run_dir/status/$ts-cluster.txt" 2>&1
      docker stats --no-stream --format '{{.Name}} cpu={{.CPUPerc}} mem={{.MemUsage}} blk={{.BlockIO}}' > "$run_dir/status/$ts-stats.txt" 2>&1
    done
  ) &
  sampler=$!

  log "kit start: records=$DATABASE_RECORDS_COUNT warmup=$WARMUP_RECORDS_COUNT instances=$NUM_INSTANCES_PER_CLIENT"
  echo "START=$(date -u +%s)" > "$run_dir/meta/window.env"
  set +e
  "${compose[@]}" exec -T driver ./TPCx-IoT-master.sh Hbase 2>&1 \
    | python3 -u scripts/aws-summarize.py tee "$run_dir/kit" "$KIT_WORK/logs"
  kit_rc=${PIPESTATUS[0]}
  set -e
  echo "END=$(date -u +%s)" >> "$run_dir/meta/window.env"
  log "kit finished (exit $kit_rc)"
  finished=true
)

# weak scaling 본 측정끼리는 worker 수 말고는 조건이 같아야 비교가 된다.
series_key() (
  set -a; source "$1"; set +a
  echo "${RECORDS_PER_WORKER}/${WARMUP_RECORDS_PER_WORKER:-$RECORDS_PER_WORKER}/${NUM_INSTANCES_PER_CLIENT}/${AWS_SPLIT_MIB}/${AWS_FLUSH_MIB}"
)

log 'checking experiment files'
for f in "${files[@]}"; do check_experiment "$f"; done
weak_keys=()
for f in "${files[@]}"; do [[ $(basename "$f") == weak-* ]] && weak_keys+=("$(series_key "$f")"); done
if (( ${#weak_keys[@]} > 1 )) && [[ $(printf '%s\n' "${weak_keys[@]}" | sort -u | wc -l) -ne 1 ]]; then
  die 'weak-* files differ in records/instances/split/flush; only AWS_WORKERS may differ'
fi
[[ -f .env.aws ]] || die '.env.aws missing'
[[ -d $RUNS_ROOT && -w $RUNS_ROOT ]] || die "$RUNS_ROOT must exist and be writable (docs/AWS_ARCHITECTURE.md 4절)"
[[ -d $KIT_WORK ]] || die "$KIT_WORK missing (docs/AWS_ARCHITECTURE.md 4절)"
# 디스크 용량은 몇 시간 뒤가 아니라 시작 전에 모든 실험에 대해 검사한다(행 크기는 최근 결과, 없으면 AWS_ROW_BYTES 또는 1000 B).
if [[ ${AWS_SKIP_DISK_CHECK:-0} != 1 ]]; then
  for f in "${files[@]}"; do
    python3 scripts/aws-summarize.py diskcheck "$f" "$RUNS_ROOT" || die "$f: not enough disk (set AWS_SKIP_DISK_CHECK=1 to override)"
  done
fi

trap 'exit 130' INT
trap 'exit 143' TERM
failed=0
for f in "${files[@]}"; do
  # || 문맥에서 호출하면 함수 안의 set -e가 꺼지므로 반환값을 따로 받는다.
  set +e
  run_one "$f"
  rc=$?
  set -e
  if (( rc == 130 || rc == 143 )); then
    # 사람이 멈춘 경우: 다음 실험(데이터 초기화부터 시작)으로 넘어가지 않는다.
    log "stopped by signal during $f; remaining experiments were not started"
    exit "$rc"
  fi
  if (( rc != 0 )); then failed=$((failed + 1)); log "experiment $f failed (exit $rc); continuing with the next one"; fi
done
log "done: ${#files[@]} experiment(s), $failed failed. Results: $RUNS_ROOT"
(( failed == 0 ))

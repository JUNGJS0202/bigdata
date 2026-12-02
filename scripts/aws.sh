#!/usr/bin/env bash
# Shared Compose context for AWS commands, smoke tests and orderly shutdown.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -f .env.aws ]] || { echo 'Copy .env.aws.example to .env.aws and fill host settings.' >&2; exit 1; }
set -a
source .env.aws
set +a
export COMPOSE_FILE=compose.yaml:compose.aws.yaml COMPOSE_PROJECT_NAME=bigdata-hbase
unset COMPOSE_PROFILES
: "${GRAFANA_ADMIN_PASSWORD:?Set a new Grafana password}"
[[ "$GRAFANA_ADMIN_PASSWORD" != admin ]] || { echo 'Replace the default Grafana password.' >&2; exit 1; }
# 배치 파일(experiments/batches/*.list)이나 실험 파일(*.env)을 실험 파일 목록으로 펼친다.
expand_experiments() {
  local a line
  for a in "$@"; do
    case $a in
      -*) printf '%s\n' "$a" ;;
      *.list)
        [[ -f $a ]] || { echo "batch file not found: $a" >&2; return 1; }
        while IFS= read -r line || [[ -n $line ]]; do
          line=${line%%#*}; line=${line//[[:space:]]/}
          [[ -n $line ]] && printf '%s\n' "$line"
        done < "$a" ;;
      *) printf '%s\n' "$a" ;;
    esac
  done
}

case "${1:-}" in
  preflight) python3 scripts/aws-preflight.py ;;
  up|start|restart|run)
    python3 scripts/aws-preflight.py
    exec docker compose --profile monitoring "$@" ;;
  stop) exec bash scripts/stop-cluster.sh ;;
  experiment) shift; exec bash scripts/aws-experiment.sh "$@" ;;
  plan)
    shift
    mapfile -t items < <(expand_experiments "$@")
    exec python3 scripts/aws-summarize.py plan "${items[@]}" ;;
  batch)
    # 배치 하나를 실행: 예상 시간·디스크를 먼저 보여 주고 한 번만 확인받은 뒤 순서대로 실행한다.
    shift
    yes=false; lists=()
    for a in "$@"; do [[ $a == -y || $a == --yes ]] && yes=true || lists+=("$a"); done
    (( ${#lists[@]} > 0 )) || { echo 'Usage: bash scripts/aws.sh batch [--yes] experiments/batches/<name>.list' >&2; exit 2; }
    mapfile -t items < <(expand_experiments "${lists[@]}")
    (( ${#items[@]} > 0 )) || { echo 'No experiments in batch' >&2; exit 2; }
    python3 scripts/aws-summarize.py plan "${items[@]}" || true
    if [[ $yes != true ]]; then
      echo
      read -r -p "위 ${#items[@]}개 실험을 순서대로 실행합니다(실험마다 HDFS·HBase 데이터 초기화). 계속하려면 yes: " answer
      [[ $answer == yes ]] || { echo 'aborted'; exit 1; }
    fi
    exec bash scripts/aws-experiment.sh --yes "${items[@]}" ;;
  summarize) shift; for d in "$@"; do python3 scripts/aws-summarize.py summary "$d"; done ;;
  compare-sf) shift; exec python3 scripts/aws-summarize.py compare-sf "$@" ;;
  compare) shift; exec python3 scripts/aws-summarize.py compare "$@" ;;
  smoke) exec bash scripts/smoke-test.sh ;;
  status) exec bash scripts/cluster-status.sh ;;
  '') echo 'Usage: bash scripts/aws.sh {preflight|up -d --build|ps|smoke|status|stop|batch [--yes] <list>...|plan <list|file>...|experiment [--yes] <file>...|summarize <run>...|compare <run>...|compare-sf <run>...|exec ...|config ...}' ;;
  *) exec docker compose --profile monitoring "$@" ;;
esac

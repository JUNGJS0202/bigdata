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
case "${1:-}" in
  preflight) python3 scripts/aws-preflight.py ;;
  up|start|restart|run)
    python3 scripts/aws-preflight.py
    exec docker compose --profile monitoring "$@" ;;
  stop) exec bash scripts/stop-cluster.sh ;;
  experiment) shift; exec bash scripts/aws-experiment.sh "$@" ;;
  summarize) shift; for d in "$@"; do python3 scripts/aws-summarize.py summary "$d"; done ;;
  compare-sf) shift; exec python3 scripts/aws-summarize.py compare-sf "$@" ;;
  compare) shift; exec python3 scripts/aws-summarize.py compare "$@" ;;
  smoke) exec bash scripts/smoke-test.sh ;;
  status) exec bash scripts/cluster-status.sh ;;
  '') echo 'Usage: bash scripts/aws.sh {preflight|up -d --build|ps|smoke|status|stop|experiment [--yes] <file>...|summarize <run>...|compare <run>...|compare-sf <run>...|exec ...|config ...}' ;;
  *) exec docker compose --profile monitoring "$@" ;;
esac

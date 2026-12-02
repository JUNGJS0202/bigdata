#!/usr/bin/env bash
# EC2에 SSH 접속. Grafana(3000)·Prometheus(9090)를 로컬로 터널링한다. 인자를 주면 그 명령만 원격 실행.
#   bash infra/aws/connect.sh
#   bash infra/aws/connect.sh 'tail -f /srv/bigdata/observability/runs/*/experiment.log'
source "$(dirname "$0")/common.sh"
load_target
if (( $# > 0 )); then
  exec ssh "${SSH_OPTS[@]}" -t "ubuntu@$IP" "$@"
fi
echo "ubuntu@$IP (터널: http://localhost:3000 Grafana, http://localhost:9090 Prometheus)"
exec ssh "${SSH_OPTS[@]}" -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 "ubuntu@$IP"

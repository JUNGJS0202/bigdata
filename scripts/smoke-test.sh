#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# 생성된 worker 컨테이너 수(= 적용된 scale). 호스트에 python3가 없는 Windows(Git Bash)에서도 동작
expected_workers=$(docker compose ps -a -q worker | wc -l | tr -d '[:space:]')
[[ $expected_workers -ge 2 ]] || { echo 'Replication 2 requires at least two workers.' >&2; exit 1; }
ready_log=$(mktemp)
trap 'rm -f "$ready_log"' EXIT
ready=false
for ((attempt=0; attempt<24; attempt++)); do
  if printf "status 'simple'\n" | docker compose exec -T master timeout 15 hbase shell -n >"$ready_log" 2>&1 && grep -q "^$expected_workers live servers" "$ready_log"; then
    ready=true; break
  fi
  sleep 5
done
cat "$ready_log"
[[ "$ready" == true ]] || { echo 'HBase did not become ready' >&2; exit 1; }
docker compose exec -T master hdfs dfsadmin -report
docker compose exec -T master timeout 120 hbase shell -n <<'RUBY'
status 'simple'
name = 'smoke_' + Time.now.to_i.to_s
create name, 'cf'
put name, 'row1', 'cf:value', 'hello-hbase'
get name, 'row1'
raise 'Unexpected row count' unless count(name) == 1
flush name
scan name
disable name
drop name
RUBY
docker compose exec -T master timeout 120 bash -ec 'printf "replication-test\n" >/tmp/smoke.txt; hdfs dfs -mkdir -p /smoke; hdfs dfs -put -f /tmp/smoke.txt /smoke/data; hdfs dfs -setrep -w 2 /smoke/data; hdfs fsck /smoke/data -files -blocks -locations'

#!/usr/bin/env bash
set -euo pipefail
# Render only the per-container hostname; source configuration stays read-only.
mkdir -p /run/hbase-conf
cp /config/hbase/* /run/hbase-conf/
if [[ ${1:-} == worker ]]; then
  source /usr/local/lib/prepare-worker.sh
  prepare_worker "${2:-}" "${3:-}"
  node_name=$WORKER_NAME
else
  node_name=$(hostname)
fi
sed -i "s/__HOSTNAME__/$node_name/g" /run/hbase-conf/hbase-site.xml
export HBASE_CONF_DIR=/run/hbase-conf
pids=()
stop() {
  trap - TERM INT EXIT
  # Stop HBase before its storage and coordination dependencies.
  if (( ${#pids[@]} == 3 )) || { (( ${#pids[@]} == 2 )) && [[ ${role:-} == worker ]]; }; then
    last=${pids[${#pids[@]}-1]}
    kill "$last" 2>/dev/null || true
    for ((i=0; i<20; i++)); do
      kill -0 "$last" 2>/dev/null || break
      sleep 1
    done
  fi
  kill "${pids[@]}" 2>/dev/null || true
  wait || true
}
role=${1:-}
trap 'stop; exit 0' TERM INT
trap stop EXIT
wait_for_services() {
  local host=$1
  for ((i=0; i<90; i++)); do
    if nc -z "$host" 9000 && nc -z "$host" 2181; then return; fi
    for pid in "${pids[@]}"; do kill -0 "$pid" 2>/dev/null || return 1; done
    sleep 2
  done
  echo "Timed out waiting for $host" >&2
  return 1
}
# HMaster는 첫 기동 때 HDFS에 hbase.version을 쓴다. DataNode가 없으면 쓰기에 실패해 종료되므로
# 복제 수(dfs.replication)만큼 DataNode가 살아날 때까지 기다린다.
wait_for_datanodes() {
  local need live
  need=$(hdfs getconf -confKey dfs.replication 2>/dev/null || echo 2)
  for ((i=0; i<90; i++)); do
    live=$(hdfs dfsadmin -report 2>/dev/null | sed -n 's/^Live datanodes (\([0-9]*\)).*/\1/p' || true)
    if (( ${live:-0} >= need )); then echo "Live DataNodes: $live (need $need)"; return 0; fi
    for pid in "${pids[@]}"; do kill -0 "$pid" 2>/dev/null || return 1; done
    sleep 2
  done
  echo "Timed out waiting for $need live DataNodes" >&2
  return 1
}
[[ ${1:-} == master || ${1:-} == worker ]] || { echo 'Expected master or worker' >&2; exit 2; }
if [[ ${1:-} == master ]]; then
  mkdir -p /data/hdfs/name /data/zk
  if [[ ! -f /data/hdfs/name/current/VERSION ]]; then hdfs namenode -format -nonInteractive; fi
  hdfs namenode & pids+=($!)
  zkServer.sh start-foreground /config/zookeeper/zoo.cfg & pids+=($!)
  wait_for_services master
  wait_for_datanodes
  hbase master start & pids+=($!)
else
  wait_for_services master
  hdfs datanode & pids+=($!)
  hbase regionserver start & pids+=($!)
fi
# 마지막에 띄운 HBase 프로세스(HMaster·RegionServer)가 코드 0으로 끝나면 클러스터 정상 종료
# (scripts/stop-cluster.sh의 hbase master stop)로 본다. 이때 HDFS·ZooKeeper는 내리지 않는다.
# 다른 RegionServer가 아직 flush 중일 수 있기 때문이다(DataNode가 먼저 내려가면 복제 파이프라인이 끊김).
# 나머지 서비스는 컨테이너 중지(SIGTERM)로 내리고 0으로 끝낸다.
# 다른 프로세스가 먼저 끝나거나 비정상 종료하면 1로 끝낸다(재시작하지 않음, 규격 2.3).
set +e
wait -n -p exited_pid "${pids[@]}"
status=$?
set -e
if [[ ${exited_pid:-} == "${pids[${#pids[@]}-1]}" ]] && (( status == 0 )); then
  echo "HBase stopped normally; keeping HDFS/ZooKeeper running until the container is stopped"
  unset 'pids[${#pids[@]}-1]'
  set +e
  wait -n -p exited_pid "${pids[@]}"
  status=$?
  set -e
fi
echo "Process exited unexpectedly (pid=${exited_pid:-unknown}, status=$status)" >&2
exit 1

#!/usr/bin/env bash
# 클러스터 정상 종료. 키트 실행이 끝난 뒤에 사용한다.
#
# docker compose stop만 쓰면 worker들이 동시에 종료된다. 이때 RegionServer를 하나씩 내리는 것으로 처리되어
# HMaster가 리전을 남은 서버로 옮기려 하고, 먼저 꺼진 DataNode 때문에 다른 RegionServer의 flush가 막혀
# 종료 유예 시간(60초)을 넘기고 강제 종료(exit 137)될 수 있다.
#
# 순서
#   1. driver 중지
#   2. hbase master stop: HMaster가 모든 RegionServer에 종료를 지시(리전 이동 없이 flush 후 종료).
#      HMaster·RegionServer 프로세스가 모두 끝날 때까지 기다린다. 이 동안 HDFS·ZooKeeper는 계속 떠 있어서
#      마지막 RegionServer의 flush까지 복제가 정상적으로 이뤄진다.
#   3. 컨테이너 중지: DataNode·NameNode·ZooKeeper·모니터링을 내린다(SUT 컨테이너는 코드 0으로 종료)
set -euo pipefail
cd "$(dirname "$0")/.."
compose=(docker compose --profile monitoring)
timeout_s=${STOP_TIMEOUT:-180}

running() { "${compose[@]}" ps --status running -q "$@" 2>/dev/null | wc -l | tr -d '[:space:]'; }
# 실행 중인 HBase 프로세스 수 (master의 HMaster + 각 worker의 RegionServer)
hbase_processes() {
  local n=0 i workers
  "${compose[@]}" exec -T master pgrep -f org.apache.hadoop.hbase.master.HMaster >/dev/null 2>&1 && n=$((n + 1))
  workers=$("${compose[@]}" ps -a -q worker 2>/dev/null | wc -l | tr -d '[:space:]')
  for ((i=1; i<=workers; i++)); do
    "${compose[@]}" exec -T --index "$i" worker pgrep -f org.apache.hadoop.hbase.regionserver.HRegionServer >/dev/null 2>&1 && n=$((n + 1))
  done
  echo "$n"
}

echo "[1/3] driver 중지"
"${compose[@]}" stop driver

if (( $(running master) > 0 )); then
  echo "[2/3] HBase 클러스터 종료 요청 (hbase master stop)"
  if "${compose[@]}" exec -T master timeout 60 hbase master stop >/dev/null 2>&1; then
    for ((waited=0; waited<timeout_s; waited+=5)); do
      left=$(hbase_processes)
      (( left == 0 )) && break
      echo "      종료 대기 중: HBase 프로세스 ${left}개 실행 중 (${waited}s)"
      sleep 5
    done
    left=$(hbase_processes)
    if (( left > 0 )); then
      echo "      HBase 프로세스 ${left}개가 ${timeout_s}초 안에 끝나지 않아 docker compose stop으로 중지합니다" >&2
    else
      echo "      HBase 종료 완료"
    fi
  else
    echo "      HBase 종료 요청 실패 (HMaster가 떠 있지 않음). 일반 중지로 진행합니다" >&2
  fi
fi

echo "[3/3] HDFS·ZooKeeper·모니터링 컨테이너 중지"
"${compose[@]}" stop
"${compose[@]}" ps -a --format 'table {{.Name}}\t{{.Status}}'

#!/usr/bin/env bash
# 클러스터 정상 종료. 키트 실행이 끝난 뒤에 사용한다.
#
# docker compose stop만 쓰면 worker들이 동시에 종료된다. 이때 RegionServer를 하나씩 내리는 것으로 처리되어
# HMaster가 리전을 남은 서버로 옮기려 하고, 먼저 꺼진 DataNode 때문에 다른 RegionServer의 flush가 막혀
# 종료 유예 시간(60초)을 넘기고 강제 종료(exit 137)될 수 있다.
#
# 순서
#   1. driver 중지
#   2. hbase master stop: HMaster가 모든 RegionServer에 종료를 지시(리전 이동 없이 flush 후 종료)
#      → RegionServer·HMaster가 끝나면 각 컨테이너가 DataNode·NameNode·ZooKeeper를 정리하고 코드 0으로 종료
#   3. 남은 컨테이너(모니터링 등) 중지
set -euo pipefail
cd "$(dirname "$0")/.."
compose=(docker compose --profile monitoring)
timeout_s=${STOP_TIMEOUT:-180}

running() { "${compose[@]}" ps --status running -q "$@" 2>/dev/null | wc -l | tr -d '[:space:]'; }

echo "[1/3] driver 중지"
"${compose[@]}" stop driver

if (( $(running master) > 0 )); then
  echo "[2/3] HBase 클러스터 종료 요청 (hbase master stop)"
  if "${compose[@]}" exec -T master timeout 60 hbase master stop >/dev/null 2>&1; then
    for ((waited=0; waited<timeout_s; waited+=5)); do
      left=$(( $(running master) + $(running worker) ))
      (( left == 0 )) && break
      echo "      종료 대기 중: master·worker ${left}개 실행 중 (${waited}s)"
      sleep 5
    done
  else
    echo "      HBase 종료 요청 실패 (HMaster가 떠 있지 않음). 일반 중지로 진행합니다" >&2
  fi
fi

left=$(( $(running master) + $(running worker) ))
if (( left > 0 )); then
  echo "      master·worker ${left}개가 ${timeout_s}초 안에 끝나지 않아 docker compose stop으로 중지합니다" >&2
fi
echo "[3/3] 나머지 컨테이너 중지"
"${compose[@]}" stop
"${compose[@]}" ps -a --format 'table {{.Name}}\t{{.Status}}'

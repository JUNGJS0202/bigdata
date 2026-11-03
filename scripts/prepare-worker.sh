#!/usr/bin/env bash
# Sourced by start-node.sh. Resolve Compose's stable replica name via Docker DNS.
# No Docker socket access and no Kit modifications.
prepare_worker() {
  local split_mib=${1:-} flush_mib=${2:-} worker_ip ptr candidate
  if [[ ! $split_mib =~ ^[1-9][0-9]*$ ]] || (( ${#split_mib} > 7 )) || (( split_mib > 1048576 )); then
    echo 'Worker split size must be an integer from 1 to 1048576 MiB.' >&2
    return 2
  fi
  if [[ -n $flush_mib ]] && { [[ ! $flush_mib =~ ^[1-9][0-9]*$ ]] || (( ${#flush_mib} > 7 )) || (( flush_mib > 1048576 )); }; then
    echo 'Worker flush size must be an integer from 1 to 1048576 MiB.' >&2
    return 2
  fi
  WORKER_NAME=''
  worker_ip=$(hostname -i | awk '{print $1}')
  for ((attempt=0; attempt<30; attempt++)); do
    while read -r ptr; do
      candidate=${ptr%%.*}
      if [[ $candidate =~ ^[a-zA-Z0-9_-]+-worker-[0-9]+$ ]]; then
        WORKER_NAME=$candidate
        break
      fi
    done < <(dig +time=1 +tries=1 +short @127.0.0.11 -x "$worker_ip")
    [[ -n $WORKER_NAME ]] && break
    sleep 1
  done
  [[ -n $WORKER_NAME ]] || { echo 'Cannot resolve the stable Compose worker name.' >&2; return 1; }
  # Ensure the advertised name resolves back to this container.
  getent ahostsv4 "$WORKER_NAME" | awk '{print $1}' | grep -Fxq "$worker_ip" || {
    echo "Worker name does not resolve to this container: $WORKER_NAME" >&2; return 1;
  }
  WORKER_DATA=/data/workers/$WORKER_NAME
  mkdir -p "$WORKER_DATA/hdfs"
  exec 9>"$WORKER_DATA/.lock"
  flock -n 9 || { echo "Worker data is already in use: $WORKER_DATA" >&2; return 1; }
  mkdir -p /run/hadoop-conf
  cp /config/hadoop/* /run/hadoop-conf/
  sed -i "s#file:///data/hdfs/data#file://$WORKER_DATA/hdfs#" /run/hadoop-conf/hdfs-site.xml
  sed -i "s#</configuration>#<property><name>dfs.datanode.hostname</name><value>$WORKER_NAME</value></property></configuration>#" /run/hadoop-conf/hdfs-site.xml
  export HADOOP_CONF_DIR=/run/hadoop-conf
  local split_bytes=$((split_mib * 1024 * 1024)) flush_bytes
  if [[ -n $flush_mib ]]; then
    # 세 번째 인자로 지정한 flush 크기 (AWS 등 힙이 큰 환경용)
    flush_bytes=$((flush_mib * 1024 * 1024))
  else
    # Flush before the split threshold, with a 64 MiB cap for the small dev heaps.
    flush_bytes=$((split_bytes / 2))
    (( flush_bytes <= 67108864 )) || flush_bytes=67108864
  fi
  sed -i "s#</configuration>#\
<property><name>hbase.regionserver.region.split.policy</name><value>org.apache.hadoop.hbase.regionserver.ConstantSizeRegionSplitPolicy</value></property>\
<property><name>hbase.hregion.max.filesize</name><value>$split_bytes</value></property>\
<property><name>hbase.hregion.max.filesize.jitter</name><value>0</value></property>\
<property><name>hbase.hregion.memstore.flush.size</name><value>$flush_bytes</value></property>\
</configuration>#" /run/hbase-conf/hbase-site.xml
  echo "Worker $WORKER_NAME: data=$WORKER_DATA split=$split_mib MiB flush=$flush_bytes bytes"
}

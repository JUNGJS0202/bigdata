export HBASE_MANAGES_ZK=false
export HBASE_HEAPSIZE=768

# jmx_exporter: HMaster·RegionServer 프로세스에만 붙인다.
# HBASE_OPTS에 넣으면 hbase shell, RowCounter 같은 CLI도 같은 포트를 열다 실패하므로 역할별 변수만 사용한다.
# 주의: bin/hbase는 hbck 명령에도 HBASE_REGIONSERVER_OPTS를 붙이므로, worker 안에서 hbck를 실행하면 포트 충돌이 난다.
JMX_AGENT="-javaagent:/opt/jmx/jmx_prometheus_javaagent.jar"
export HBASE_MASTER_OPTS="$JMX_AGENT=7073:/config/jmx/jmx-exporter.yaml -Xms1g -Xmx2g"
export HBASE_REGIONSERVER_OPTS="$JMX_AGENT=7075:/config/jmx/jmx-exporter.yaml -Xms6g -Xmx6g"

export HADOOP_HEAPSIZE=512

# jmx_exporter: NameNode·DataNode 프로세스에만 붙인다.
# HADOOP_OPTS에 넣으면 hdfs dfsadmin 같은 CLI도 같은 포트를 열다 실패하므로 역할별 변수만 사용한다.
# 이 파일은 여러 번 source될 수 있어 자기 자신을 이어 붙이지 않고 그대로 대입한다.
JMX_AGENT="-javaagent:/opt/jmx/jmx_prometheus_javaagent.jar"
export HADOOP_NAMENODE_OPTS="$JMX_AGENT=7072:/config/jmx/jmx-exporter.yaml -Xms1g -Xmx2g"
export HADOOP_DATANODE_OPTS="$JMX_AGENT=7074:/config/jmx/jmx-exporter.yaml -Xms512m -Xmx1g"

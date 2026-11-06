#!/usr/bin/env bash
# driver 컨테이너 시작 스크립트
#   1) HBase 클라이언트 설정  2) 키트 작업본 준비  3) clush 그룹  4) SSH  5) sshd 로 대기
# 키트 실행은 직접 한다: docker compose exec driver ./TPCx-IoT-master.sh Hbase
set -euo pipefail

KIT_SRC=/kit-src                    # 원본 키트 (읽기 전용 마운트)
KIT_HOME=${KIT_HOME:-/opt/tpcx-iot} # 작업본 (master.sh 가 logs/, confFiles/ 등을 여기에 씀)

# 1) HBase 클라이언트 설정: master/worker 와 같은 원본을 같은 방식으로 렌더링
mkdir -p /run/hbase-conf
cp /config/hbase/* /run/hbase-conf/
sed -i "s/__HOSTNAME__/$(hostname)/g" /run/hbase-conf/hbase-site.xml
# Hadoop 2.7 emits per-task ROWS counters at INFO as well as the final Job total.
# Kit expects one ROWS= value. Keep Job's final counters and Task WARN/ERROR logs.
echo 'log4j.logger.org.apache.hadoop.mapred.Task=WARN' >> /run/hbase-conf/log4j.properties

# driver 전용: HBase 명령의 기본 파일시스템을 로컬로 둔다.
# 키트의 행 수 검사(RowCounter)는 YARN 없이 MapReduce 로컬 모드로 돈다. 이때 Hadoop 2.7의
# JobResourceUploader 가 의존 jar 경로에서 file: 스킴을 떼어 내고, 그 경로가 fs.defaultFS(hdfs)
# 기준으로 다시 해석되어 "File does not exist: hdfs://master:9000/opt/hbase-.../*.jar" 로 실패한다.
# hbase-site.xml 은 core-site.xml 보다 나중에 읽히므로 HBase 명령(hbase shell, RowCounter, YCSB)에만
# 적용되고, 키트의 복제 수 검사(hadoop fs -stat)는 core-site.xml 의 hdfs://master:9000 을 그대로 쓴다.
# HBase 데이터 위치는 hbase.rootdir 에 hdfs:// 로 명시돼 있어 영향 없음.
sed -i 's#</configuration>#  <property><name>fs.defaultFS</name><value>file:///</value></property>\n</configuration>#' /run/hbase-conf/hbase-site.xml

# Kit는 기본 클래스패스의 JAR만 사용한다. HDFS의 추가 JAR 탐색은 driver에서만 끈다.
# hbase12-binding에는 HDFS 구현이 없어 동적 탐색 시 경고가 발생한다.
sed -i 's#</configuration>#  <property><name>hbase.use.dynamic.jars</name><value>false</value></property>\n</configuration>#' /run/hbase-conf/hbase-site.xml

# 2) 키트 작업본 준비 (target.zip 은 키트 전체의 중복 압축본이라 제외)
[[ -f $KIT_SRC/TPCx-IoT-master.sh ]] || { echo "키트가 $KIT_SRC 에 마운트되지 않았습니다" >&2; exit 1; }
mkdir -p "$KIT_HOME"
tar -C "$KIT_SRC" --exclude=./target.zip -cf - . | tar -C "$KIT_HOME" -xf -

# config/driver 의 파일은 같은 이름의 키트 파일을 덮어쓴다 (규격 2.1.3: Java 코드는 그대로, 값만 변경)
# 단, clush-groups.cfg 는 키트 파일이 아니라 clush 설정이므로 제외
find /config/driver -maxdepth 1 -type f ! -name .gitkeep ! -name clush-groups.cfg -exec cp {} "$KIT_HOME/" \;

# YCSB 런처는 <binding>/conf 를 클래스패스 맨 앞에 넣는다.
# 여기에 hbase-site.xml 이 없으면 ZooKeeper 주소가 localhost 로 잡혀 접속에 실패한다.
mkdir -p "$KIT_HOME/tpcx-iot/hbase12-binding/conf"
cp /run/hbase-conf/hbase-site.xml /run/hbase-conf/log4j.properties "$KIT_HOME/tpcx-iot/hbase12-binding/conf/"
chmod +x "$KIT_HOME"/*.sh "$KIT_HOME/tpcx-iot/bin/tpcx-iot"

# 3) clush -a 대상 노드 (IoT_cluster_validate_suite.sh 가 이 노드들의 시스템 정보를 수집)
mkdir -p /etc/clustershell/groups.d
cp /config/driver/clush-groups.cfg /etc/clustershell/groups.d/local.cfg

# 4) SSH: master.sh 가 scp·clush 로 드라이버 자신에게 접속한다
ssh-keygen -A >/dev/null
mkdir -p /root/.ssh && chmod 700 /root/.ssh
[[ -f /root/.ssh/id_ed25519 ]] || ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/id_ed25519
cp /root/.ssh/id_ed25519.pub /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys

# ssh 세션은 Docker ENV 를 물려받지 않는다 → sshd 의 pam_env 가 읽는 /etc/environment 로 전달
# (clush 로 실행되는 TPCx-IoT-client.sh 가 java 를 찾으려면 PATH·JAVA_HOME 이 필요)
env | grep -E '^(PATH|JAVA_HOME|HADOOP_HOME|HBASE_HOME|HADOOP_CONF_DIR|HBASE_CONF_DIR|HBASE_MANAGES_ZK|KIT_HOME|JAVA_TOOL_OPTIONS)=' > /etc/environment

echo "driver 준비 완료: 키트 작업본 $KIT_HOME"
exec /usr/sbin/sshd -D -e

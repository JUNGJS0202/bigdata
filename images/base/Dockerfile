FROM eclipse-temurin:8-jdk-jammy
RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates procps netcat-openbsd && rm -rf /var/lib/apt/lists/*
RUN set -eux; for spec in hadoop:2.7.7 hbase:1.2.12 zookeeper:3.4.14; do name=${spec%:*}; ver=${spec#*:}; case $name in hadoop) url=https://archive.apache.org/dist/hadoop/common/hadoop-$ver/hadoop-$ver.tar.gz;; hbase) url=https://archive.apache.org/dist/hbase/hbase-$ver/hbase-$ver-bin.tar.gz;; zookeeper) url=https://archive.apache.org/dist/zookeeper/zookeeper-$ver/zookeeper-$ver.tar.gz;; esac; curl -fL --retry 3 "$url" -o /tmp/pkg.tgz; tar xzf /tmp/pkg.tgz -C /opt; ln -s /opt/$name-$ver /opt/$name; done; rm /tmp/pkg.tgz
ENV HADOOP_HOME=/opt/hadoop HBASE_HOME=/opt/hbase HADOOP_CONF_DIR=/config/hadoop HBASE_CONF_DIR=/run/hbase-conf HBASE_MANAGES_ZK=false
ENV PATH=/opt/hadoop/bin:/opt/hbase/bin:/opt/zookeeper/bin:$PATH
RUN apt-get update && apt-get install -y --no-install-recommends dnsutils util-linux && rm -rf /var/lib/apt/lists/*
# jmx_exporter Java 에이전트 (Java 8 지원). 릴리스의 SHA-256과 대조해 검증한다.
ARG JMX_EXPORTER_VERSION=1.7.0
ARG JMX_EXPORTER_SHA256=0ad843261c567d1924a017d542e14c40f2afff523d940c25ee000742fde4b3a9
RUN set -eux; mkdir -p /opt/jmx; \
    curl -fL --retry 3 -o /opt/jmx/jmx_prometheus_javaagent.jar \
      "https://github.com/prometheus/jmx_exporter/releases/download/${JMX_EXPORTER_VERSION}/jmx_prometheus_javaagent-${JMX_EXPORTER_VERSION}.jar"; \
    echo "${JMX_EXPORTER_SHA256}  /opt/jmx/jmx_prometheus_javaagent.jar" | sha256sum -c -
COPY scripts/prepare-worker.sh /usr/local/lib/prepare-worker.sh
COPY scripts/start-node.sh /usr/local/bin/start-node
ENTRYPOINT ["bash", "/usr/local/bin/start-node"]

FROM eclipse-temurin:8-jdk-jammy
RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates procps netcat-openbsd && rm -rf /var/lib/apt/lists/*
COPY images/base/apache.sha512 /usr/local/share/apache.sha512
COPY images/base/install-apache.sh images/base/align-hadoop.sh /usr/local/lib/
RUN --mount=type=cache,id=bigdata-apache-dist,target=/var/cache/bigdata-apache,sharing=locked \
    bash /usr/local/lib/install-apache.sh
ENV HADOOP_HOME=/opt/hadoop HBASE_HOME=/opt/hbase HADOOP_CONF_DIR=/config/hadoop HBASE_CONF_DIR=/run/hbase-conf HBASE_MANAGES_ZK=false
ENV PATH=/opt/hadoop/bin:/opt/hbase/bin:/opt/zookeeper/bin:$PATH
RUN bash /usr/local/lib/align-hadoop.sh
RUN apt-get update && apt-get install -y --no-install-recommends dnsutils util-linux && rm -rf /var/lib/apt/lists/*
COPY scripts/prepare-worker.sh /usr/local/lib/prepare-worker.sh
COPY scripts/start-node.sh /usr/local/bin/start-node
ENTRYPOINT ["bash", "/usr/local/bin/start-node"]

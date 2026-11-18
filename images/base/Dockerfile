FROM eclipse-temurin:8-jdk-jammy
RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates procps netcat-openbsd && rm -rf /var/lib/apt/lists/*
COPY images/base/apache.sha512 /usr/local/share/apache.sha512
COPY images/base/install-apache.sh images/base/align-hadoop.sh /usr/local/lib/
# 다운로드 미러(선택). 비우면 archive.apache.org에서 받는다. 해시 검증은 항상 수행.
ARG APACHE_MIRROR=
# downloads/에 미리 받아 둔 배포본이 있으면 네트워크 대신 사용한다 (scripts/fetch-apache.sh).
RUN --mount=type=cache,id=bigdata-apache-dist,target=/var/cache/bigdata-apache,sharing=locked \
    --mount=type=bind,source=downloads,target=/ctx-downloads \
    APACHE_MIRROR="$APACHE_MIRROR" bash /usr/local/lib/install-apache.sh
ENV HADOOP_HOME=/opt/hadoop HBASE_HOME=/opt/hbase HADOOP_CONF_DIR=/config/hadoop HBASE_CONF_DIR=/run/hbase-conf HBASE_MANAGES_ZK=false
ENV PATH=/opt/hadoop/bin:/opt/hbase/bin:/opt/zookeeper/bin:$PATH
RUN bash /usr/local/lib/align-hadoop.sh
RUN apt-get update && apt-get install -y --no-install-recommends dnsutils util-linux && rm -rf /var/lib/apt/lists/*
# jmx_exporter Java 에이전트 (Java 8 지원). 릴리스의 SHA-256과 대조해 검증한다.
ARG JMX_EXPORTER_VERSION=1.7.0
ARG JMX_EXPORTER_SHA256=0ad843261c567d1924a017d542e14c40f2afff523d940c25ee000742fde4b3a9
# downloads/에 같은 이름의 jar가 있으면 그것을 쓰고, 없으면 GitHub에서 재시도하며 받는다(일시적 502/504 대비).
RUN --mount=type=bind,source=downloads,target=/ctx-downloads \
    set -eux; mkdir -p /opt/jmx; \
    jar="jmx_prometheus_javaagent-${JMX_EXPORTER_VERSION}.jar"; \
    if [ -f "/ctx-downloads/$jar" ]; then cp "/ctx-downloads/$jar" /opt/jmx/jmx_prometheus_javaagent.jar; \
    else curl -fL --retry 10 --retry-all-errors --retry-delay 5 --connect-timeout 20 \
           -o /opt/jmx/jmx_prometheus_javaagent.jar \
           "https://github.com/prometheus/jmx_exporter/releases/download/${JMX_EXPORTER_VERSION}/$jar"; fi; \
    echo "${JMX_EXPORTER_SHA256}  /opt/jmx/jmx_prometheus_javaagent.jar" | sha256sum -c -
COPY scripts/prepare-worker.sh /usr/local/lib/prepare-worker.sh
COPY scripts/start-node.sh /usr/local/bin/start-node
ENTRYPOINT ["bash", "/usr/local/bin/start-node"]

# driver 이미지 = base 이미지(Java 8 + Hadoop·HBase 바이너리) + 키트 실행 도구
#
# base 는 compose 의 additional_contexts(base: service:master)로 연결한다.
# 키트는 이미지에 넣지 않는다. compose 가 ./kit/TPCx-IoT_Tools_v2.1.2 를 /kit-src 에
# 읽기 전용으로 마운트하고, scripts/start-driver.sh 가 시작할 때 /opt/tpcx-iot 로 복사한다.
FROM base

# python2      : 키트 런처(tpcx-iot/bin/tpcx-iot)가 Python 2 문법(print >>, except X, e)
#                jammy 에는 python-is-python2 패키지가 없어서 python 링크를 직접 만든다
# openssh-*    : TPCx-IoT-master.sh 가 scp·clush 로 드라이버(자기 자신 포함)에 ssh 접속
# clustershell : clush, clubak
# bc           : master.sh·client.sh 의 레코드 수·시간 계산
# dmidecode 등 : IoT_cluster_validate_suite.sh 가 수집하는 시스템 정보 (없어도 실행은 됨)
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      python2 \
      openssh-server openssh-client clustershell \
      bc \
      dmidecode pciutils ethtool net-tools iproute2 \
 && rm -rf /var/lib/apt/lists/* \
 && ln -sf /usr/bin/python2 /usr/bin/python \
 && mkdir -p /run/sshd \
 && printf 'PasswordAuthentication no\nPermitRootLogin prohibit-password\n' > /etc/ssh/sshd_config.d/tpcx-iot.conf

COPY images/driver/ssh_config /etc/ssh/ssh_config.d/tpcx-iot.conf
COPY scripts/start-driver.sh /usr/local/bin/start-driver

ENV KIT_HOME=/opt/tpcx-iot
WORKDIR /opt/tpcx-iot

# base 의 ENTRYPOINT(start-node)를 덮어쓴다
ENTRYPOINT ["bash", "/usr/local/bin/start-driver"]

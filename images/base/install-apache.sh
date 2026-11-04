#!/usr/bin/env bash
set -euo pipefail
mkdir -p /var/cache/bigdata-apache
cd /var/cache/bigdata-apache
for package in hadoop hbase zookeeper; do
  case "$package" in
    hadoop) version=2.7.7; archive=hadoop-$version.tar.gz; directory=hadoop/common/hadoop-$version ;;
    hbase) version=1.2.12; archive=hbase-$version-bin.tar.gz; directory=hbase/hbase-$version ;;
    zookeeper) version=3.4.14; archive=zookeeper-$version.tar.gz; directory=zookeeper/zookeeper-$version ;;
  esac
  if [[ ! -f $archive ]]; then
    curl -fL --retry 3 "https://archive.apache.org/dist/$directory/$archive" -o "$archive.part"
    mv "$archive.part" "$archive"
  fi
  # Pin the official digest in Git; never extract an unverified archive.
  grep -F "  $archive" /usr/local/share/apache.sha512 > /tmp/package.sha512
  sha512sum --check --strict /tmp/package.sha512
  tar xzf "$archive" -C /opt
  ln -s "/opt/$package-$version" "/opt/$package"
done
rm /tmp/package.sha512

#!/usr/bin/env bash
set -euo pipefail
# Apache 배포본 설치: 다운로드(캐시) → SHA-512 검증 → 압축 해제.
# 가져오는 순서: 다운로드 캐시 → 저장소의 downloads/ (scripts/fetch-apache.sh로 미리 받은 파일)
#               → APACHE_MIRROR(선택, 공백으로 여러 개) → archive.apache.org
# 해시가 저장소에 고정돼 있으므로 미러에서 받아도 원본과 다르면 설치하지 않는다.
# 중단된 다운로드(.part)는 다음 빌드에서 이어받는다.
mirrors=(${APACHE_MIRROR:-} https://archive.apache.org/dist)
mkdir -p /var/cache/bigdata-apache
cd /var/cache/bigdata-apache
for package in hadoop hbase zookeeper; do
  case "$package" in
    hadoop) version=2.7.7; archive=hadoop-$version.tar.gz; directories=(hadoop/common/hadoop-$version) ;;
    hbase) version=1.2.12; archive=hbase-$version-bin.tar.gz; directories=(hbase/hbase-$version hbase/$version) ;;
    zookeeper) version=3.4.14; archive=zookeeper-$version.tar.gz; directories=(zookeeper/zookeeper-$version) ;;
  esac
  if [[ ! -f $archive && -f /ctx-downloads/$archive ]]; then
    echo "local: downloads/$archive"
    cp "/ctx-downloads/$archive" "$archive"
  fi
  if [[ ! -f $archive ]]; then
    for base in "${mirrors[@]}"; do
      for directory in "${directories[@]}"; do
        url="${base%/}/$directory/$archive"
        echo "download: $url"
        if curl -fL --retry 10 --retry-all-errors --retry-delay 5 --connect-timeout 20 -C - -o "$archive.part" "$url"; then
          mv "$archive.part" "$archive"
          break 2
        fi
      done
    done
    [[ -f $archive ]] || { echo "Failed to download $archive" >&2; exit 1; }
  fi
  # Pin the official digest in Git; never extract an unverified archive.
  grep -F "  $archive" /usr/local/share/apache.sha512 > /tmp/package.sha512
  if ! sha512sum --check --strict /tmp/package.sha512; then
    rm -f "$archive"   # 손상·불일치 파일을 캐시에 남기지 않는다. 다시 빌드하면 새로 받는다.
    echo "Checksum mismatch for $archive; removed from cache" >&2
    exit 1
  fi
  tar xzf "$archive" -C /opt
  ln -s "/opt/$package-$version" "/opt/$package"
done
rm /tmp/package.sha512

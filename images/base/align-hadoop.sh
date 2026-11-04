#!/usr/bin/env bash
set -euo pipefail
# HBase 1.2.12 bundles Hadoop 2.5.1. Use the installed 2.7.7 modules instead.
# Do not change the independent, vendor-supplied TPCx-IoT binding jars.
root=/opt/hadoop/share/hadoop
lib=/opt/hbase/lib
modules=(
  common/lib/hadoop-annotations
  common/lib/hadoop-auth
  common/hadoop-common
  hdfs/hadoop-hdfs
  mapreduce/hadoop-mapreduce-client-app
  mapreduce/hadoop-mapreduce-client-common
  mapreduce/hadoop-mapreduce-client-core
  mapreduce/hadoop-mapreduce-client-jobclient
  mapreduce/hadoop-mapreduce-client-shuffle
  yarn/hadoop-yarn-api
  yarn/hadoop-yarn-client
  yarn/hadoop-yarn-common
  yarn/hadoop-yarn-server-common
)
for module in "${modules[@]}"; do
  test -f "$root/$module-2.7.7.jar"
  test -f "$lib/${module##*/}-2.5.1.jar"
done
# This aggregate artifact contains Maven metadata only, no runtime classes.
test -f "$lib/hadoop-client-2.5.1.jar"
if jar tf "$lib/hadoop-client-2.5.1.jar" | grep '\.class$' > /dev/null; then
  echo 'Unexpected runtime classes in hadoop-client; refusing removal.' >&2
  exit 1
fi
rm "$lib/hadoop-client-2.5.1.jar"
for module in "${modules[@]}"; do
  rm "$lib/${module##*/}-2.5.1.jar"
  ln -s "$root/$module-2.7.7.jar" "$lib/${module##*/}-2.7.7.jar"
done
for file in "$lib"/hadoop-*.jar; do
  if [[ $file != *-2.7.7.jar ]] || [[ ! -f $file ]]; then
    echo "Unexpected or missing Hadoop module: $file" >&2
    exit 1
  fi
done
# Exercise HBase's actual launcher, not only filenames.
/opt/hbase/bin/hbase org.apache.hadoop.util.VersionInfo | grep -Fx 'Hadoop 2.7.7'

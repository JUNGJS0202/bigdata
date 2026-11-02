#!/usr/bin/env bash
# Read-only: region placement and cumulative request counts; does not split/move regions.
set -euo pipefail
cd "$(dirname "$0")/.."
docker compose exec -T master timeout 60 hbase shell -n <<'RUBY'
connection = org.apache.hadoop.hbase.client.ConnectionFactory.createConnection(org.apache.hadoop.hbase.HBaseConfiguration.create)
admin = connection.getAdmin
cluster = admin.getClusterStatus
puts "CLUSTER live_servers=#{cluster.getServers.size} dead_servers=#{cluster.getDeadServerNames.size}"
cluster.getServers.each do |server|
  load = cluster.getLoad(server)
  puts "SERVER name=#{server.getHostname} regions=#{load.getNumberOfRegions}"
  load.getRegionsLoad.values.each do |region|
    puts "REGION server=#{server.getHostname} name=#{region.getNameAsString} reads=#{region.getReadRequestsCount} writes=#{region.getWriteRequestsCount} store_mb=#{region.getStorefileSizeMB}"
  end
end
admin.close
connection.close
RUBY
docker compose exec -T master hdfs dfsadmin -report

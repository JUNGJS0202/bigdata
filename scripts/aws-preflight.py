#!/usr/bin/env python3
"""Read-only host validation; never formats disks or starts containers."""
import json
import os
import platform
import re
import subprocess
from pathlib import Path


def require(ok, message):
    if not ok:
        raise SystemExit('AWS preflight: ' + message)


require(platform.system() == 'Linux' and platform.machine() == 'x86_64',
        'Run on the amd64 AWS Linux host.')
n = int(os.environ.get('AWS_WORKERS', '4'))
require(3 <= n <= 6, 'Supported worker count is 3..6; update monitoring and budgets beyond 6.')
m = re.fullmatch(r'(\d+)g', os.environ.get('AWS_WORKER_MEMORY', '16g'))
require(m is not None and int(m[1]) >= 10, 'Worker memory must be >=10g (7 GiB daemon heaps plus overhead).')
mem_kib = int(re.search(r'MemTotal:\s+(\d+)', Path('/proc/meminfo').read_text())[1])
require(8 + n * int(m[1]) + 24 + 3.25 + 16 <= mem_kib / 1024**2,
        'Memory budget leaves less than 16 GiB for the host; reduce workers or per-worker limit.')
rows = json.loads(subprocess.check_output(['lscpu', '-J', '-e=CPU,CORE,SOCKET'], text=True))['cpus']
cores = {}
for r in rows:
    cores.setdefault((str(r['socket']), str(r['core'])), set()).add(int(r['cpu']))
available = set().union(*cores.values())
used = set()
for name in ('AWS_SUT_CPUSET', 'AWS_DRIVER_CPUSET', 'AWS_MONITOR_CPUSET'):
    value = os.environ.get(name, '')
    require(re.fullmatch(r'\d+(-\d+)?(,\d+(-\d+)?)*', value), name + ' must contain CPU IDs/ranges.')
    chosen = set()
    for part in value.split(','):
        bounds = list(map(int, part.split('-')))
        require(bounds[0] <= bounds[-1], name + ': reversed CPU range.')
        chosen.update(range(bounds[0], bounds[-1] + 1))
    require(chosen <= available and not chosen & used, name + ': unavailable or overlapping CPUs.')
    require(all(not chosen & siblings or siblings <= chosen for siblings in cores.values()),
            name + ': keep SMT siblings together.')
    used |= chosen
require(Path('kit/TPCx-IoT_Tools_v2.1.2/TPCx-IoT-master.sh').is_file(), 'Original Kit is missing.')
paths = ['/srv/bigdata/master', '/srv/bigdata/observability'] + [
    f'/srv/bigdata/worker-root/workers/bigdata-hbase-worker-{i}' for i in range(1, n + 1)]
disks = set()
for path in paths:
    require(subprocess.run(['mountpoint', '-q', path]).returncode == 0, path + ' must be a separate mount.')
    source = subprocess.check_output(['findmnt', '-n', '-o', 'SOURCE', '--target', path], text=True).strip()
    require(source.startswith('/dev/'), path + ': expected a block device.')
    # Partitions on one disk are not independent worker volumes.
    chain = subprocess.check_output(['lsblk', '-s', '-n', '-r', '-o', 'NAME,TYPE', source], text=True)
    parents = {line.split()[0] for line in chain.splitlines() if line.split()[-1] == 'disk'}
    require(len(parents) == 1 and not disks & parents, path + ': use a distinct EBS disk for every mount.')
    disks |= parents
for name in ('kit-work', 'prometheus', 'grafana'):
    require(Path('/srv/bigdata/observability', name).is_dir(), 'Create observability/' + name + ' first.')
print(f'AWS preflight OK: {n} workers, distinct mounted disks, CPU topology and memory budget checked.')

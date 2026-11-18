#!/usr/bin/env python3
"""실험 결과 처리 도구 (표준 라이브러리만 사용).

  tee <kit결과폴더> <키트 logs 폴더>   키트 콘솔을 원본·타임스탬프본으로 저장하고, Run마다 db*.dat를 보존
  prom <실험폴더>                      측정 구간의 Prometheus 지표를 대시보드 쿼리 그대로 JSON으로 저장
  summary <실험폴더>                   실험 하나 요약(Markdown, summary.json 함께 저장)
  compare-sf <실험폴더>...             worker=6 고정 SF 증가 비교표
  compare <실험폴더>...                weak scaling 비교표(IoTps, 확장 효율, 지연)
"""
import glob
import json
import math
import os
import re
import shutil
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

ANSI = re.compile(r'\x1b\[[0-9;]*m')
MIN_SECONDS = 1800          # 규격: 워밍업·측정 각각 30분 이상
MARGIN = 1.3                # 실측 처리량에 곱하는 여유
TARGET_REGIONS_PER_RS = 20  # 분할 기준 추천용 목표 리전 수 (RegionServer당 수십 개)


def utc(ts):
    return datetime.fromtimestamp(ts, timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


# ── tee ───────────────────────────────────────────────────────────────
def cmd_tee(kit_dir, kit_logs):
    """키트는 Run 2에서 dbrun*.dat·dbwarmup*.dat를 같은 이름으로 덮어쓴다.
    'Starting Data Validation'이 찍히는 시점(해당 Run의 YCSB가 모두 끝난 뒤)에 Run별로 복사해 둔다."""
    kit_dir = Path(kit_dir)
    kit_dir.mkdir(parents=True, exist_ok=True)
    run_no = 0
    with open(kit_dir / 'kit-console.txt', 'w', encoding='utf-8', errors='replace') as raw, \
         open(kit_dir / 'kit-console-ts.txt', 'w', encoding='utf-8', errors='replace') as ts:
        for line in sys.stdin:
            raw.write(line); raw.flush()
            ts.write(f'{utc(time.time())} {ANSI.sub("", line)}'); ts.flush()
            sys.stdout.write(line); sys.stdout.flush()
            if 'Starting Data Validation' in line:
                run_no += 1
                dest = kit_dir / f'run{run_no}-dat'
                dest.mkdir(exist_ok=True)
                for f in glob.glob(os.path.join(kit_logs, 'db*.dat')):
                    shutil.copy2(f, dest)


# ── prom ──────────────────────────────────────────────────────────────
def read_env(path):
    out = {}
    if Path(path).is_file():
        for line in Path(path).read_text().splitlines():
            if '=' in line and not line.lstrip().startswith('#'):
                k, v = line.split('=', 1)
                out[k.strip()] = v.strip().strip("'\"")
    return out


def cmd_prom(run_dir, url='http://127.0.0.1:9090', step=15):
    run_dir = Path(run_dir)
    win = read_env(run_dir / 'meta/window.env')
    start = int(win.get('START', time.time() - 3600)) - 60
    end = int(win.get('END', time.time())) + 60
    out_dir = run_dir / 'prometheus'
    out_dir.mkdir(exist_ok=True)
    # 대시보드에 있는 쿼리를 그대로 쓴다(지표 이름을 한 곳에서만 관리).
    queries = []
    for f in sorted(glob.glob('config/grafana/dashboards/*.json')):
        def walk(node):
            for panel in node.get('panels', []):
                for t in panel.get('targets', []):
                    expr = t.get('expr')
                    if expr and '$' not in expr:
                        queries.append((panel.get('title', 'panel'), expr))
                walk(panel)
        walk(json.load(open(f, encoding='utf-8')))
    index = []
    for n, (title, expr) in enumerate(queries, 1):
        q = urllib.parse.urlencode({'query': expr, 'start': start, 'end': end, 'step': step})
        name = f'{n:02d}.json'
        try:
            with urllib.request.urlopen(f'{url}/api/v1/query_range?{q}', timeout=60) as r:
                (out_dir / name).write_bytes(r.read())
            index.append({'file': name, 'title': title, 'expr': expr})
        except Exception as e:  # Prometheus가 없어도 실험 결과 보존은 계속한다
            index.append({'file': None, 'title': title, 'expr': expr, 'error': str(e)})
    (out_dir / 'index.json').write_text(json.dumps(
        {'start': utc(start), 'end': utc(end), 'step_s': step, 'queries': index}, ensure_ascii=False, indent=1))
    print(f'prometheus: {sum(1 for i in index if i["file"])}/{len(index)} queries saved ({utc(start)} ~ {utc(end)})')


# ── summary ───────────────────────────────────────────────────────────
def total_time(path):
    m = re.search(r'Total Time = ([0-9.]+)', ANSI.sub('', Path(path).read_text(errors='replace')))
    return float(m[1]) if m else None


def phase_seconds(logs, phase, run):
    # 드라이버(클라이언트)가 여러 대면 키트처럼 가장 늦은 값을 쓴다.
    vals = [total_time(f) for f in glob.glob(str(logs / f'TPCx-IoT-result-*-{phase}{run}.log'))]
    vals = [v for v in vals if v is not None]
    return max(vals) if vals else None


def dat_stats(folder):
    ops = lat_sum = 0.0
    p95 = []; p99 = []; mx = []; thr = 0.0
    for f in glob.glob(str(folder / 'dbrun*.dat')):
        d = {}
        for line in Path(f).read_text(errors='replace').splitlines():
            parts = [p.strip() for p in line.split(',')]
            if len(parts) == 3:
                d[(parts[0], parts[1])] = parts[2]
        try:
            o = float(d[('[INSERT]', 'Operations')])
            ops += o
            lat_sum += o * float(d[('[INSERT]', 'AverageLatency(us)')])
            p95.append(float(d[('[INSERT]', '95thPercentileLatency(us)')]))
            p99.append(float(d[('[INSERT]', '99thPercentileLatency(us)')]))
            mx.append(float(d[('[INSERT]', 'MaxLatency(us)')]))
            thr += float(d[('[OVERALL]', 'Throughput(ops/sec)')])
        except (KeyError, ValueError):
            continue
    if not ops:
        return None
    return {'instances': len(p95), 'insert_ops': int(ops), 'avg_ms': lat_sum / ops / 1000,
            'p95_ms_mean': sum(p95) / len(p95) / 1000, 'p95_ms_max': max(p95) / 1000,
            'p99_ms_mean': sum(p99) / len(p99) / 1000, 'p99_ms_max': max(p99) / 1000,
            'max_ms': max(mx) / 1000, 'ycsb_throughput_sum': thr}


def validation_seconds(ts_file):
    """'Starting Data Validation' ~ 행 수 검사 결과 줄 사이 시간(Run별)."""
    out, start = [], None
    if not Path(ts_file).is_file():
        return out
    for line in Path(ts_file).read_text(errors='replace').splitlines():
        stamp = line[:20]
        if 'Starting Data Validation' in line:
            start = stamp
        elif start and ('records are inserted' in line or 'Run result is not ok' in line):
            fmt = '%Y-%m-%dT%H:%M:%SZ'
            out.append((datetime.strptime(stamp, fmt) - datetime.strptime(start, fmt)).total_seconds())
            start = None
    return out


def summarize(run_dir):
    run_dir = Path(run_dir)
    p = read_env(run_dir / 'meta/params.env')
    kit = run_dir / 'kit'
    logs = kit / 'logs'
    n = int(p.get('AWS_WORKERS', 0) or 0)
    records = int(p.get('DATABASE_RECORDS_COUNT', 0) or 0)
    warm_records = int(p.get('WARMUP_RECORDS_COUNT', 0) or 0)
    console = ''
    if (kit / 'kit-console.txt').is_file():
        console = ANSI.sub('', (kit / 'kit-console.txt').read_text(errors='replace'))
    official = [float(x) for x in re.findall(r'TPCx-IoT Performance Metric \(IoTps\): ([0-9.]+)', console)]
    repl_ok = len(re.findall(r'Data Validation Success === Replication', console))
    rows_ok = re.findall(r'Run result is ok, (\d+) records are inserted', console)
    fails = re.findall(r'Data Validation Failure[^\n]*', console)
    vsec = validation_seconds(kit / 'kit-console-ts.txt')
    runs = []
    for i in (1, 2):
        w = phase_seconds(logs, 'warmup', i)
        r = phase_seconds(logs, 'run', i)
        if w is None and r is None:
            continue
        runs.append({
            'run': i, 'warmup_s': w, 'run_s': r,
            'warmup_rate': warm_records / w if w else None,
            # 키트와 같은 식(설정 레코드 수 ÷ 측정 시간). 1800초 미만이어도 비교용으로 계산한다.
            'iotps_calc': records / r if r else None,
            'iotps_official': official[i - 1] if len(official) >= i else None,
            'both_ge_1800': bool(w and r and w >= MIN_SECONDS and r >= MIN_SECONDS),
            'validation_s': vsec[i - 1] if len(vsec) >= i else None,
            'latency': dat_stats(kit / f'run{i}-dat'),
        })
    # 행 크기: 마지막 Run 뒤 usertable 논리 크기 ÷ 행 수 (du 첫 열은 복제 전 논리 바이트)
    row_bytes = None
    du = run_dir / 'meta/usertable-du.txt'
    if du.is_file() and rows_ok:
        m = re.search(r'^(\d+)\s', du.read_text(), re.M)
        if m:
            row_bytes = int(m[1]) / int(rows_ok[-1])
    s = {'run_dir': run_dir.name, 'failed': (run_dir / 'FAILED').is_file(), 'params': p,
         'workers': n, 'records': records, 'warmup_records': warm_records, 'runs': runs,
         'replication_checks_ok': repl_ok, 'rows_inserted': [int(x) for x in rows_ok],
         'validation_failures': fails, 'row_bytes': row_bytes}
    # 다음 실험값 추천: 두 단계 중 빠른 쪽도 1800초 × 여유를 넘기도록
    rates = [x for r in runs for x in (r['warmup_rate'], r['iotps_calc']) if x]
    inst = int(p.get('NUM_INSTANCES_PER_CLIENT', 1) or 1)
    if rates and n:
        unit = inst * 10000
        per_worker = math.ceil(max(rates) * MIN_SECONDS * MARGIN / n / unit) * unit
        rec = {'records_per_worker': per_worker, 'based_on_rate': max(rates)}
        if row_bytes:
            per_worker_mib = 2 * per_worker * row_bytes / 2**20  # 워밍업 + 측정이 한 Run에 쌓임
            rec['split_mib'] = max(256, math.ceil(per_worker_mib / TARGET_REGIONS_PER_RS / 256) * 256)
            rec['per_worker_data_mib_per_run'] = round(per_worker_mib)
        s['recommendation'] = rec
    return s


def fmt(v, nd=1):
    return '-' if v is None else (f'{v:,.{nd}f}' if isinstance(v, float) else f'{v:,}')


def cmd_summary(run_dir):
    s = summarize(run_dir)
    Path(run_dir, 'summary.json').write_text(json.dumps(s, ensure_ascii=False, indent=1))
    p = s['params']
    out = [f"# {p.get('EXPERIMENT_NAME', '?')} ({s['run_dir']})", '']
    if s['failed']:
        out += ['**실험이 끝까지 진행되지 않았습니다** (`FAILED`, `experiment.log` 확인).', '']
    out += [f"- worker {s['workers']}개 × (CPU {p.get('AWS_WORKER_CPUS')}, 메모리 {p.get('AWS_WORKER_MEMORY')}), "
            f"인스턴스 {p.get('NUM_INSTANCES_PER_CLIENT')}개, 분할 {p.get('AWS_SPLIT_MIB')} MiB / flush {p.get('AWS_FLUSH_MIB')} MiB",
            f"- 레코드: 측정 {fmt(s['records'])}, 워밍업 {fmt(s['warmup_records'])} (worker당 {fmt(int(p.get('RECORDS_PER_WORKER', 0) or 0))})",
            f"- 검증: 복제 수 Success {s['replication_checks_ok']}회, 행 수 {', '.join(fmt(x) for x in s['rows_inserted']) or '-'}"
            + (f", **실패 {len(s['validation_failures'])}건**" if s['validation_failures'] else ''), '',
            '| Run | 워밍업(s) | 측정(s) | 둘 다 ≥1800s | IoTps(키트) | IoTps(계산) | 검증(s) | 평균 지연(ms) | p99(ms, 인스턴스 최대) |',
            '|---|---|---|---|---|---|---|---|---|']
    for r in s['runs']:
        lat = r['latency'] or {}
        out.append(f"| {r['run']} | {fmt(r['warmup_s'])} | {fmt(r['run_s'])} | {'예' if r['both_ge_1800'] else '**아니오**'} | "
                   f"{fmt(r['iotps_official'])} | {fmt(r['iotps_calc'])} | {fmt(r['validation_s'], 0)} | "
                   f"{fmt(lat.get('avg_ms'), 2)} | {fmt(lat.get('p99_ms_max'), 1)} |")
    out += ['', 'IoTps(계산) = 설정 레코드 수 ÷ 측정 시간(키트와 같은 식). 1800초 미만이면 키트가 공식 값을 내지 않으므로 비교용입니다.']
    if s['row_bytes']:
        out.append(f"행 크기(논리): 약 {s['row_bytes']:.0f} B")
    rec = s.get('recommendation')
    if rec:
        out += ['', '## 다음 실험값 추천 (예비 측정용)', '',
                f"- `RECORDS_PER_WORKER={rec['records_per_worker']}` "
                f"(가장 빠른 단계 {rec['based_on_rate']:,.0f} 건/s × 1800 s × {MARGIN} ÷ worker {s['workers']})"]
        if 'split_mib' in rec:
            out.append(f"- `AWS_SPLIT_MIB={rec['split_mib']}` (worker당 Run 데이터 약 {rec['per_worker_data_mib_per_run']:,} MiB ÷ 목표 리전 {TARGET_REGIONS_PER_RS}개)")
        out.append('- weak scaling에서는 worker당 처리량이 가장 높은 구성(보통 worker 2개)의 값을 쓰세요. 그래야 모든 구성이 1800초를 넘깁니다.')
    print('\n'.join(out))


def cmd_compare(dirs):
    rows = []
    for d in dirs:
        f = Path(d, 'summary.json')
        s = json.loads(f.read_text()) if f.is_file() else summarize(d)
        vals = [r['iotps_official'] or r['iotps_calc'] for r in s['runs'] if (r['iotps_official'] or r['iotps_calc'])]
        p99 = [r['latency']['p99_ms_max'] for r in s['runs'] if r.get('latency')]
        rows.append({'name': s['params'].get('EXPERIMENT_NAME', d), 'n': s['workers'], 'vals': vals,
                     'iotps': min(vals) if vals else None, 'p99': max(p99) if p99 else None,
                     'ok': all(r['both_ge_1800'] for r in s['runs']) and len(s['runs']) == 2 and not s['validation_failures']})
    rows.sort(key=lambda r: r['n'])
    base = next((r for r in rows if r['iotps']), None)
    print('| 실험 | worker | IoTps Run1 / Run2 | IoTps(낮은 값) | 속도 향상 | 확장 효율 | p99 최대(ms) | 규격 조건 |')
    print('|---|---|---|---|---|---|---|---|')
    for r in rows:
        sp = eff = None
        if base and r['iotps']:
            sp = r['iotps'] / base['iotps']
            eff = sp / (r['n'] / base['n'])
        print(f"| {r['name']} | {r['n']} | {' / '.join(fmt(v) for v in r['vals']) or '-'} | {fmt(r['iotps'])} | "
              f"{fmt(sp, 2)} | {fmt(eff, 2)} | {fmt(r['p99'])} | {'충족' if r['ok'] else '**미충족**'} |")
    if base:
        print(f"\n속도 향상 = IoTps(N) ÷ IoTps({base['n']}), 확장 효율 = 속도 향상 ÷ (N/{base['n']}). "
              'weak scaling이므로 이상적인 값은 속도 향상 = N/기준, 효율 = 1.0입니다.')
    print('Run 1과 Run 2의 차이가 측정 편차입니다. 구성 간 차이가 이보다 작으면 의미 있는 차이로 보기 어렵습니다.')


def cmd_compare_sf(dirs):
    summaries = [summarize(Path(d)) for d in dirs]
    if any(s['workers'] != 6 for s in summaries):
        raise SystemExit('compare-sf requires worker=6 results.')
    # Changing client concurrency or split policy confounds the SF comparison.
    keys = ('NUM_INSTANCES_PER_CLIENT', 'AWS_SPLIT_MIB', 'AWS_FLUSH_MIB',
            'AWS_WORKER_CPUS', 'AWS_WORKER_MEMORY', 'AWS_MASTER_CPUS')
    configs = {tuple(s['params'].get(k) for k in keys) for s in summaries}
    if len(configs) != 1:
        raise SystemExit('SF series has different JVM/split/flush/resource settings.')
    print('| 실험 | SF | 워밍업 건수 | Run | 워밍업 초 | 측정 초 | 계산 IoTps | p99 최대 ms | 시간 조건 |')
    print('|---|---:|---:|---:|---:|---:|---:|---:|---|')
    for s in sorted(summaries, key=lambda s: s['records']):
        for r in s['runs']:
            latency = r.get('latency') or {}
            print(f"| {s['params'].get('EXPERIMENT_NAME', s['run_dir'])} | {s['records']} | "
                  f"{s['warmup_records']} | {r['run']} | {fmt(r['warmup_s'])} | {fmt(r['run_s'])} | "
                  f"{fmt(r['iotps_calc'])} | {fmt(latency.get('p99_ms_max'))} | "
                  f"{'충족' if r['both_ge_1800'] else '미충족'} |")
        if not s['runs'] or s['failed'] or s['validation_failures']:
            print(f"\n주의: {s['run_dir']} 결과 누락/실패 표시 — 원본 로그 확인.\n")
    print('\n시간 조건은 성공 판정이 아닙니다. 행 수·복제 검증과 원본 로그를 확인하세요. '
          'SF와 워밍업 크기가 함께 증가하는 실험이며 weak-scaling 효율은 계산하지 않습니다.')


def main(argv):
    if len(argv) >= 3 and argv[0] == 'tee':
        cmd_tee(argv[1], argv[2])
    elif len(argv) == 2 and argv[0] == 'prom':
        cmd_prom(argv[1])
    elif len(argv) == 2 and argv[0] == 'summary':
        cmd_summary(argv[1])
    elif len(argv) >= 2 and argv[0] == 'compare-sf':
        cmd_compare_sf(argv[1:])
    elif len(argv) >= 2 and argv[0] == 'compare':
        cmd_compare(argv[1:])
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main(sys.argv[1:])

#!/usr/bin/env python3
"""실험 결과 처리 도구 (표준 라이브러리만 사용).

  tee <kit결과폴더> <키트 logs 폴더>   키트 콘솔을 원본·타임스탬프본으로 저장하고, Run마다 db*.dat를 보존
  prom <실험폴더>                      측정 구간의 Prometheus 지표를 대시보드 쿼리 그대로 JSON으로 저장
  summary <실험폴더>                   실험 하나 요약(Markdown, summary.json 함께 저장)
  compare-sf <실험폴더>...             worker=6 고정 SF 증가 비교표
  compare <실험폴더>...                weak scaling 비교표(IoTps, 확장 효율, 지연)
  plan [--from <실험폴더>] <실험파일>...  실험별 예상 시간·worker당 디스크 (기본: 가장 최근 결과로 추정)
  diskcheck <실험파일> [<결과루트>]     worker 디스크가 이 실험에 충분한지 검사(부족하면 종료 코드 1)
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
MIN_SECONDS = 1800          # 키트(TPCx-IoT-master.sh 265행)의 시간 조건. 규격 본문에는 실행 시간 하한이 없다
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
            # 키트는 워밍업·측정이 '둘 다' 1800초 미만일 때만 IoTps를 막는다(조건식이 &&).
            'kit_metric': bool((w and w >= MIN_SECONDS) or (r and r >= MIN_SECONDS)),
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
    # 대표 IoTps: 규격 2.3처럼 두 측정 Run 중 낮은 값. 규격 4.3 식(SF ÷ T)으로 직접 계산한 비공식 값이다.
    vals = [r['iotps_calc'] for r in runs if r['iotps_calc']]
    s['iotps_rep'] = min(vals) if len(vals) == 2 else None
    s['complete'] = len(runs) == 2 and not fails and not s['failed'] and len(rows_ok) == 2 and repl_ok >= 2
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


UNOFFICIAL_NOTE = ('비공식 측정입니다. 키트는 워밍업·측정이 둘 다 1800초 미만이면 IoTps를 내지 않고 실패로 표시합니다'
                   '(규격 본문에는 실행 시간 하한이 없고, 규격 2.1.2에 따라 키트 코드가 우선). '
                   'IoTps(계산)은 같은 식으로 직접 계산한 값이며 TPC 감사를 받은 결과가 아닙니다.')


def time_label(r):
    if r['both_ge_1800']:
        return '충족(둘 다 ≥1800s)'
    if r['kit_metric']:
        return '한쪽만 ≥1800s(키트는 IoTps 출력)'
    return '미충족(비공식)'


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
            '| Run | 워밍업(s) | 측정(s) | 키트 시간 조건 | IoTps(키트 출력) | IoTps(계산) | 검증(s) | 평균 지연(ms) | p99(ms, 인스턴스 최대) |',
            '|---|---|---|---|---|---|---|---|---|']
    for r in s['runs']:
        lat = r['latency'] or {}
        out.append(f"| {r['run']} | {fmt(r['warmup_s'])} | {fmt(r['run_s'])} | {time_label(r)} | "
                   f"{fmt(r['iotps_official'])} | {fmt(r['iotps_calc'])} | {fmt(r['validation_s'], 0)} | "
                   f"{fmt(lat.get('avg_ms'), 2)} | {fmt(lat.get('p99_ms_max'), 1)} |")
    out += ['', f"**대표 IoTps(비공식): {fmt(s['iotps_rep'])}** — Run 1·2 중 낮은 값(규격 2.3), 계산식 SF ÷ 측정 시간(규격 4.3)"
            + ('' if s['complete'] else ' · **두 Run의 검증이 모두 끝나지 않아 대표값으로 쓰지 않음**'), '',
            UNOFFICIAL_NOTE]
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
    for s in latest_per_name([summarize(Path(d.rstrip('/'))) for d in dirs]):
        vals = [r['iotps_calc'] for r in s['runs'] if r['iotps_calc']]
        p99 = [r['latency']['p99_ms_max'] for r in s['runs'] if r.get('latency')]
        rows.append({'name': s['params'].get('EXPERIMENT_NAME', d), 'n': s['workers'], 'vals': vals,
                     'iotps': min(vals) if len(vals) == 2 else None, 'p99': max(p99) if p99 else None,
                     'time': ', '.join(time_label(r) for r in s['runs']) or '-',
                     'ok': len(s['runs']) == 2 and not s['validation_failures'] and not s.get('failed')})
    rows.sort(key=lambda r: r['n'])
    base = next((r for r in rows if r['iotps']), None)
    print('| 실험 | worker | IoTps Run1 / Run2 (계산) | 대표 IoTps(낮은 값) | 속도 향상 | 확장 효율 | p99 최대(ms) | 검증 | 키트 시간 조건 |')
    print('|---|---|---|---|---|---|---|---|---|')
    for r in rows:
        sp = eff = None
        if base and r['iotps']:
            sp = r['iotps'] / base['iotps']
            eff = sp / (r['n'] / base['n'])
        print(f"| {r['name']} | {r['n']} | {' / '.join(fmt(v) for v in r['vals']) or '-'} | {fmt(r['iotps'])} | "
              f"{fmt(sp, 2)} | {fmt(eff, 2)} | {fmt(r['p99'])} | {'완료' if r['ok'] else '**실패·누락**'} | {r['time']} |")
    if base:
        print(f"\n속도 향상 = IoTps(N) ÷ IoTps({base['n']}), 확장 효율 = 속도 향상 ÷ (N/{base['n']}). "
              'weak scaling이므로 이상적인 값은 속도 향상 = N/기준, 효율 = 1.0입니다.')
    print('Run 1과 Run 2의 차이가 측정 편차입니다. 구성 간 차이가 이보다 작으면 의미 있는 차이로 보기 어렵습니다.')
    print(UNOFFICIAL_NOTE)


def latest_per_name(summaries):
    """같은 실험을 다시 돌린 경우 가장 최근 결과(폴더 이름의 UTC 시각 기준)만 남긴다."""
    by = {}
    for s in sorted(summaries, key=lambda s: s['run_dir']):
        name = s['params'].get('EXPERIMENT_NAME', s['run_dir'])
        if name in by:
            print(f"참고: {name} 결과가 여러 개라 최근 것({s['run_dir']})만 씁니다.", file=sys.stderr)
        by[name] = s
    return list(by.values())


def cmd_compare_sf(dirs):
    summaries = latest_per_name([summarize(Path(d.rstrip('/'))) for d in dirs])
    if any(s['workers'] != 6 for s in summaries):
        raise SystemExit('compare-sf requires worker=6 results.')
    # Changing client concurrency or split policy confounds the SF comparison.
    keys = ('NUM_INSTANCES_PER_CLIENT', 'AWS_SPLIT_MIB', 'AWS_FLUSH_MIB',
            'AWS_WORKER_CPUS', 'AWS_WORKER_MEMORY', 'AWS_MASTER_CPUS')
    configs = {tuple(s['params'].get(k) for k in keys) for s in summaries}
    if len(configs) != 1:
        raise SystemExit('SF series has different JVM/split/flush/resource settings.')
    rows = sorted(summaries, key=lambda s: s['records'])
    base = next((s for s in rows if s['iotps_rep'] and s['complete']), None)
    print('| 실험 | SF | IoTps Run1 / Run2 (계산) | 대표 IoTps(낮은 값) | 최소 SF 대비 | 측정 시간 Run1 / Run2 (s) | 검증 시간(s) | p99 최대(ms) | 검증 | 키트 시간 조건 |')
    print('|---|---:|---|---:|---:|---|---|---:|---|---|')
    for s in rows:
        vals = ' / '.join(fmt(r['iotps_calc']) for r in s['runs']) or '-'
        times = ' / '.join(fmt(r['run_s']) for r in s['runs']) or '-'
        vtimes = ' / '.join(fmt(r['validation_s'], 0) for r in s['runs']) or '-'
        p99 = [r['latency']['p99_ms_max'] for r in s['runs'] if r.get('latency')]
        rel = s['iotps_rep'] / base['iotps_rep'] if base and s['iotps_rep'] and s['complete'] else None
        print(f"| {s['params'].get('EXPERIMENT_NAME', s['run_dir'])} | {fmt(s['records'])} | {vals} | "
              f"{fmt(s['iotps_rep'])} | {fmt(rel, 2)} | {times} | {vtimes} | {fmt(max(p99) if p99 else None)} | "
              f"{'완료' if s['complete'] else '**실패·누락**'} | {', '.join(time_label(r) for r in s['runs']) or '-'} |")
    print('\n최소 SF 대비 = 대표 IoTps(SF) ÷ 대표 IoTps(가장 작은 SF). 1.0에 가까울수록 데이터가 커져도 처리량이 유지됩니다.')
    print('짧은 실행(작은 SF)은 초반 구간(리전 1개, balancer 5분 주기)의 비중이 커서 IoTps가 낮게 나올 수 있습니다. '
          '해석할 때 status/ 리전 기록과 Prometheus 리전 수 지표를 함께 봅니다.')
    print('SF와 워밍업 크기가 함께 증가하는 실험이며 weak-scaling 효율은 계산하지 않습니다.')
    print(UNOFFICIAL_NOTE)


# ── plan / diskcheck ─────────────────────────────────────────────────
KIT_EXTRA = 1.04          # 키트는 인스턴스마다 설정보다 약 4% 더 넣는다(로컬 실측 83,190 / 80,000)
REPLICATION = 2
COMPACTION_FACTOR = 2     # compaction 중 옛 파일과 새 파일이 함께 있는 구간
DISK_BUDGET = 0.8         # 파일시스템의 80%까지만 계획에 쓴다
OVERHEAD_MIN = 25         # 빌드 캐시·초기화·기동·smoke·클러스터 검증·Run 사이 대기·종료·압축


def experiment_params(path):
    e = read_env(path)
    n = int(e['AWS_WORKERS'])
    rpw = int(e['RECORDS_PER_WORKER'])
    wpw = int(e.get('WARMUP_RECORDS_PER_WORKER') or rpw)
    return {'file': str(path), 'name': e.get('EXPERIMENT_NAME', Path(path).stem), 'n': n,
            'sf': rpw * n, 'warm': wpw * n, 'inst': e.get('NUM_INSTANCES_PER_CLIENT')}


def calibration(runs_root, only=None):
    """가장 최근 실험 요약(또는 only로 지정한 폴더)에서 처리량·행 크기·검증 속도를 가져온다."""
    best = []
    pattern = os.path.join(only, 'summary.json') if only else os.path.join(runs_root, '*', 'summary.json')
    for f in glob.glob(pattern):
        try:
            s = json.loads(Path(f).read_text())
        except (OSError, ValueError):
            continue
        rates = [x for r in s.get('runs', []) for x in (r.get('warmup_rate'), r.get('iotps_calc')) if x]
        if not rates or not s.get('workers') or s.get('failed'):
            continue
        scan = [(s['records'] + s['warmup_records']) * KIT_EXTRA / r['validation_s']
                for r in s['runs'] if r.get('validation_s')]
        best.append((Path(f).parent.name, {'src': Path(f).parent.name, 'n': s['workers'],
                     'rate_per_worker': min(rates) / s['workers'],  # 느린 단계 기준(시간은 보수적으로)
                     'row_bytes': s.get('row_bytes'), 'scan_rate': min(scan) if scan else None}))
    return sorted(best)[-1][1] if best else None


def disk_need_per_worker(x, row_bytes):
    return (x['sf'] + x['warm']) * KIT_EXTRA * row_bytes * REPLICATION * COMPACTION_FACTOR / x['n']


def cmd_plan(args):
    runs_root, only = '/srv/bigdata/observability/runs', None
    while args[:1] in (['--runs'], ['--from']):
        if args[0] == '--runs':
            runs_root = args[1]
        else:
            only = args[1]
        args = args[2:]
    cal = calibration(runs_root, only)
    row_bytes = (cal or {}).get('row_bytes') or float(os.environ.get('AWS_ROW_BYTES', 1000))
    if cal:
        print(f"기준: {cal['src']} (worker당 처리량 {cal['rate_per_worker']:,.0f} 건/s, "
              f"행 {row_bytes:,.0f} B, 검증 {fmt(cal['scan_rate'], 0)} 행/s)")
        print('worker 수가 다르면 worker당 처리량이 같다고(선형) 가정하므로 큰 구성은 낙관적인 추정입니다.\n')
    else:
        print(f'예비 측정 결과가 없어 시간은 추정하지 않습니다(행 크기 {row_bytes:,.0f} B 가정, AWS_ROW_BYTES로 변경 가능).\n')
    print('| 실험 | worker | SF(측정) | 워밍업 | 부하 4단계 | 검증 2회 | 준비·정리 | 합계 | worker당 디스크(계획) |')
    print('|---|---:|---:|---:|---:|---:|---:|---:|---:|')
    total = 0.0
    for f in args:
        try:
            x = experiment_params(f)
        except (KeyError, ValueError):
            print(f'| {Path(f).stem} | - | (RECORDS_PER_WORKER 등 값이 비어 있음) | | | | | | |')
            continue
        disk = disk_need_per_worker(x, row_bytes) / 2**30
        if cal:
            rate = cal['rate_per_worker'] * x['n']
            load = 2 * (x['sf'] + x['warm']) / rate / 60
            val = 2 * (2 * x['sf'] * KIT_EXTRA) / cal['scan_rate'] / 60 if cal['scan_rate'] else None
            sub = load + (val or 0) + OVERHEAD_MIN
            total += sub
            print(f"| {x['name']} | {x['n']} | {x['sf']:,} | {x['warm']:,} | {load:,.0f}분 | {'-' if val is None else f'{val:,.0f}분'} | "
                  f"{OVERHEAD_MIN}분 | **{sub / 60:,.1f}시간** | {disk:,.0f} GiB |")
        else:
            print(f"| {x['name']} | {x['n']} | {x['sf']:,} | {x['warm']:,} | - | - | {OVERHEAD_MIN}분 | - | {disk:,.0f} GiB |")
    if cal:
        print(f"\n합계 약 {total / 60:,.1f}시간. 데이터가 커질수록 처리량이 떨어지면 더 걸립니다.")
    print(f'디스크 계획 = (워밍업 + 측정) × {KIT_EXTRA} × 행 크기 × 복제 {REPLICATION} × compaction 여유 {COMPACTION_FACTOR} ÷ worker 수. '
          f'파일시스템의 {int(DISK_BUDGET * 100)}% 이내여야 실행합니다(diskcheck).')


def cmd_diskcheck(path, runs_root='/srv/bigdata/observability/runs'):
    x = experiment_params(path)
    cal = calibration(runs_root)
    row_bytes = (cal or {}).get('row_bytes') or float(os.environ.get('AWS_ROW_BYTES', 1000))
    need = disk_need_per_worker(x, row_bytes)
    worst = None
    for i in range(1, x['n'] + 1):
        mnt = f'/srv/bigdata/worker-root/workers/bigdata-hbase-worker-{i}'
        st = os.statvfs(mnt)
        cap = st.f_blocks * st.f_frsize * DISK_BUDGET
        worst = cap if worst is None else min(worst, cap)
    root = os.statvfs('/')
    obs = os.statvfs('/srv/bigdata/observability')
    problems = []
    if need > worst:
        problems.append(f'worker당 계획 공간 {need / 2**30:,.0f} GiB > 디스크의 {int(DISK_BUDGET * 100)}% {worst / 2**30:,.0f} GiB '
                        f'(행 {row_bytes:,.0f} B 가정). EBS를 늘리거나(AWS_ARCHITECTURE.md 5절) AWS_SKIP_DISK_CHECK=1로 건너뜁니다')
    for label, st, gib in (('루트(/)', root, 20), ('결과(/srv/bigdata/observability)', obs, 10)):
        free = st.f_bavail * st.f_frsize / 2**30
        if free < gib:
            problems.append(f'{label} 여유 {free:,.1f} GiB < {gib} GiB')
    print(f"diskcheck {x['name']}: worker당 계획 {need / 2**30:,.1f} GiB / 허용 {worst / 2**30:,.0f} GiB"
          + ('' if not problems else ' → 부족'))
    if problems:
        for p in problems:
            print('  - ' + p, file=sys.stderr)
        sys.exit(1)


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
    elif len(argv) >= 2 and argv[0] == 'plan':
        cmd_plan(argv[1:])
    elif len(argv) in (2, 3) and argv[0] == 'diskcheck':
        cmd_diskcheck(*argv[1:])
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main(sys.argv[1:])

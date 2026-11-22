from pathlib import Path
import json,re,math,statistics,html,base64,io
from urllib.parse import quote
from datetime import datetime,timezone,timedelta
import os
os.environ['MPLCONFIGDIR']='/tmp/bigdata-mpl'
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import matplotlib.dates as mdates
from matplotlib.backends.backend_pdf import PdfPages
from matplotlib.patches import Patch
ROOT=Path(__file__).resolve().parent.parent
OUT=ROOT/'analysis'; TZ=timezone(timedelta(hours=9))
COL={'warmup':'#f5b942','measured':'#57b9e8','validation':'#ba9be3'}
KR={'warmup':'워밍업','measured':'본 측정','validation':'검증'}
def timestamp(s):return datetime.fromisoformat(s.replace('Z','+00:00')).timestamp()
def clock(t):return datetime.fromtimestamp(t,TZ).strftime('%m-%d %H:%M:%S')
def dates(ts):return [datetime.fromtimestamp(t,TZ) for t in ts]
def loadseries(d,q):
 j=json.loads((d/'prometheus'/f'{q:02}.json').read_text()); assert j['status']=='success'
 return [(s['metric'],{float(t):float(v) for t,v in s['values'] if math.isfinite(float(v))}) for s in j['data']['result']]
def selected(series,needle):return [(m,v) for m,v in series if needle in m.get('name','')]
def combined(series,op=sum):
 if not series:return {}
 times=set.intersection(*(set(v) for _,v in series))
 return {t:op([v[t] for _,v in series]) for t in sorted(times)}
def stat(v,a,b):
 x=[n for t,n in v.items() if a<=t<b]
 return {'n':len(x),'mean':statistics.mean(x) if x else None,'max':max(x) if x else None,'pct_ge_7_6':100*sum(z>=7.6 for z in x)/len(x) if x else None}
def plotline(ax,v,label,scale=1,**kw):
 ts=[];ys=[]
 for t in sorted(v):
  if ts and t-ts[-1]>22.5:ts.append(ts[-1]+.01);ys.append(float('nan'))
  ts.append(t);ys.append(v[t]*scale)
 ax.plot(dates(ts),ys,label=label,linewidth=1.25,**kw)
def shade(ax,phases):
 for p in phases:ax.axvspan(*dates([p['start'],p['end']]),color=COL[p['phase']],alpha=.18,lw=0)
 ax.grid(alpha=.2);ax.set_ylim(bottom=0)
 ax.xaxis.set_major_formatter(mdates.DateFormatter('%H:%M',tz=TZ))
 if ax.get_legend_handles_labels()[0]:ax.legend(fontsize=7,loc='upper right',ncol=3)
 else:ax.text(.5,.5,'NO EXPORTED SAMPLES',transform=ax.transAxes,ha='center',color='gray')
def label(m):
 s=m.get('node') or (m.get('name') if m.get('name','').startswith('bigdata-') else None) or m.get('instance') or m.get('name') or 'host'
 return s.replace('bigdata-hbase-','')+('/'+m['job'] if m.get('job') in ['namenode','datanode'] else '')

# Rebuild: python3 build_report.py (requires matplotlib). Inputs are read-only.
def pic(fig):
 b=io.BytesIO();fig.savefig(b,format='png',dpi=110,bbox_inches='tight');plt.close(fig)
 return '<img src="data:image/png;base64,'+base64.b64encode(b.getvalue()).decode()+'">'
def fmt(v):return '—' if v is None else f'{v:,.2f}'
def table(headers,rows):
 return '<div class="scroll"><table><tr>'+''.join('<th>'+html.escape(str(h))+'</th>' for h in headers)+'</tr>'+''.join('<tr>'+''.join('<td>'+str(c)+'</td>' for c in row)+'</tr>' for row in rows)+'</table></div>'
def link(d,f,title):return '<a href="'+quote('../'+d.name+'/'+f)+'">'+html.escape(title)+'</a>'
records=[]
for sp in sorted(ROOT.glob('*/summary.json')):
 d=sp.parent;s=json.loads(sp.read_text());ph=[];active={};run=0
 lines=(d/'kit/kit-console-ts.txt').read_text().splitlines()
 for no,l in enumerate(lines,1):
  m=re.search(r'(Warmup|Measured) Run - (Start|End) -',l)
  if m:
   k={'Warmup':'warmup','Measured':'measured'}[m[1]];t=timestamp(l[:20])
   if m[2]=='Start':
    if k=='warmup':run+=1
    active[k]=(t,no)
   else:
    a,n=active.pop(k);ph.append(dict(run=run,phase=k,start=a,end=t,line_start=n,line_end=no))
  if 'Starting Data Validation' in l:active['validation']=(timestamp(l[:20]),no)
  if 'Data Validation Success === Run result is ok' in l:
   a,n=active.pop('validation');ph.append(dict(run=run,phase='validation',start=a,end=timestamp(l[:20]),line_start=n,line_end=no))
 assert len(ph)==6 and not active, d
 qs=json.loads((d/'prometheus/index.json').read_text())['queries']
 assert len(qs)==28,d
 metrics={q:loadseries(d,q) for q in range(1,29)}
 # Remove stale container IDs: use longest-lived series for each container name.
 mem={}
 for m,v in metrics[20]:
  name=m.get('name','')
  if name not in mem or len(v)>len(mem[name][1]):mem[name]=(m,v)
 driver=combined(selected(metrics[19],'driver'));w=selected(metrics[19],'worker')
 for p in ph:
  a,b=p['start']+60,p['end']
  p['stats']={k:stat(v,a,b) for k,v in {
   'driver':driver,'workers':combined(w),'memory':combined(selected(list(mem.values()),'driver')),
   'throttle':combined(metrics[23],max),'regions':combined(metrics[9]),
   'flush':combined(metrics[13]),'compaction':combined(metrics[14]),'host':combined(metrics[26])}.items()}
 ts=sorted(driver);gap=max((b-a for a,b in zip(ts,ts[1:])),default=0)
 actual=[float(l.rsplit(':',1)[1]) for l in lines if 'TPCx-IoT Performance Metric (IoTps):' in l]
 rows_ok=[l for l in lines if 'Data Validation Success === Run result is ok' in l]
 repl=[l for l in lines if 'Data Validation Success === Replication factor' in l]
 records.append(dict(d=d,s=s,ph=ph,m=metrics,mem=mem,qs=qs,gap=gap,official=actual,checks=(len(rows_ok),len(repl))))
 print(d.name, 'CPU', [round(p['stats']['driver']['mean'],2) for p in ph if p['phase']=='measured'], 'regions', [round(p['stats']['regions']['mean'],1) for p in ph if p['phase']=='measured'])
h=['<!doctype html><html lang="ko"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>TPCx-IoT 통합 실험 분석</title><style>body{font:16px/1.65 -apple-system,BlinkMacSystemFont,sans-serif;color:#253448;background:#f6f8fb;margin:0}main{max-width:1200px;margin:auto;padding:32px}h1,h2,h3{line-height:1.3}section,details,.card{background:white;border:1px solid #dde4ed;border-radius:12px;padding:22px;margin:20px 0}nav{display:flex;gap:20px;flex-wrap:wrap}a{color:#17699c}table{width:100%;border-collapse:collapse;font-size:13px}th,td{padding:9px;border-bottom:1px solid #e2e6ed;text-align:left;white-space:nowrap}th{background:#f0f4f8}img{width:100%;height:auto}.scroll{overflow:auto}summary{cursor:pointer;font-weight:650}small{color:#576578}code{font-size:13px}.note{border-left:4px solid #3b86b0;padding:14px;background:#edf6fc}@media print{details{display:block}body{background:white}}</style><main><h1>TPCx-IoT 통합 실험 분석</h1><p>2026-11-20 ~ 11-22 · 8개 실험 / 16개 Run · 모든 시각 KST(UTC+9)</p><nav><a href="#overview">전체 결과</a><a href="#sf">SF 비교</a><a href="#jvm">JVM 비교</a><a href="#findings">판단 및 한계</a><a href="#details">실험별 상세</a><a href="#method">계산 방법</a></nav>']
h.append('<section id="overview"><h2>결과 요약</h2><p class="note"><b>96M과 192M은 두 Run 모두 워밍업·본 측정 30분 조건을 충족했고 Kit IoTps가 출력됐다.</b> 로그에서 모든 실험의 행 수·복제 검증 성공을 각각 2회 확인했다. 이는 Kit 실행 결과이며 TPC 감사·공식 등록을 받았다는 뜻은 아니다.</p>')
rows=[]
for r in records:
 s=r['s'];dur=(r['ph'][-1]['end']-r['ph'][0]['start'])/3600
 ok=all(x['warmup_s']>=1800 and x['run_s']>=1800 for x in s['runs'])
 rows.append([link(r['d'],'summary.json',s['params']['EXPERIMENT_NAME']),int(s['params']['NUM_INSTANCES_PER_CLIENT']),'/'.join(fmt(x['iotps_calc']) for x in s['runs']),fmt(min(r['official'])) if len(r['official'])==2 else '미출력', '충족' if ok else '미달',fmt(dur)+'시간'])
h.append(table(['실험','JVM','참고 처리율 R1 / R2 (records/s)','Kit IoTps 낮은 값','30분×각 단계','첫 워밍업~최종 검증'],rows))
h.append('<p>192M의 Kit 대표값은 <b>35,900.4659 IoTps</b>, 96M은 <b>34,027.8681 IoTps</b>다. 192M의 본 측정 평균 리전 수는 시스템 테이블 포함 약 415–420개로, 96M의 약 204–208개보다 늘었다. 그럼에도 이번 표본에서는 192M 처리율이 96M보다 낮아지지 않아 리전 증가만으로 성능 악화를 단정할 수 없다. 192M 전체 로그 구간은 약 <b>7시간 29분</b>이며 빌드·초기화·압축 시간은 별도다. 대표값은 두 Run 중 낮은 Kit 출력값이다.</p></section>')
sf=[r for r in records if int(r['s']['params']['NUM_INSTANCES_PER_CLIENT'])==12]
sf.sort(key=lambda r:r['s']['records'])
fig,axs=plt.subplots(2,2,figsize=(12,7),layout='constrained')
for ri in [0,1]:
 xs=[r['s']['records']/1e6 for r in sf];ps=[[p for p in r['ph'] if p['phase']=='measured'][ri] for r in sf]
 ys=[[r['s']['runs'][ri]['iotps_calc']/1000 for r in sf],[r['s']['runs'][ri]['run_s']/60 for r in sf],[p['stats']['driver']['mean'] for p in ps],[p['stats']['workers']['mean'] for p in ps]]
 for ax,y in zip(axs.flat,ys):ax.plot(xs,y,'o-',label=f'Run {ri+1}')
for ax,title,ylim in zip(axs.flat,['Throughput (thousand records/s)','Measured duration (min)','Driver CPU / 8 vCPU','Worker CPU sum / 18 vCPU'],[45,100,9,20]):
 ax.set_title(title);ax.set_xscale('log',base=2);ax.set_xticks(xs,[str(int(x)) for x in xs]);ax.set_xlabel('SF (million records)');ax.set_ylim(0,ylim);ax.grid(alpha=.2);ax.legend()
axs[0,1].axhline(30,ls='--',color='gray');axs[1,0].axhline(8,ls='--',color='gray');axs[1,1].axhline(18,ls='--',color='gray')
h.append('<section id="sf"><h2>JVM 12개 고정: SF 증가 비교</h2><p>worker 6개, worker당 3 vCPU·12 GiB, driver 8 vCPU·24 GiB, split 1 GiB·flush 128 MiB. 192M은 worker EBS를 각 400 GiB로 확장한 실행이다. 호스트 재생성·실행일·리전 배치가 달라 완전한 단일 변수 대조 실험은 아니다. SF 간 비교는 내부 규모 탐색용이며 공식 순위 비교로 해석하지 않는다.</p>'+pic(fig))
rows=[]
for r in sf:
 for p,s in zip([x for x in r['ph'] if x['phase']=='measured'],r['s']['runs']):
  st=p['stats'];rows.append([int(r['s']['records']/1e6),p['run'],fmt(s['warmup_s']/60),fmt(s['run_s']/60),fmt(s['validation_s']/60),fmt(st['driver']['mean']),fmt(st['driver']['max']),fmt(st['workers']['mean']),fmt(st['memory']['max']*100),fmt(st['regions']['mean'])])
h.append(table(['SF M','Run','워밍업 분','측정 분','검증 분','driver 평균','driver 최대','workers 합계 평균','driver 메모리 최대 %','평균 리전 수¹'],rows))
h.append('<p>¹ 리전 수는 시스템 테이블 포함. CPU 등 자원 통계는 각 단계 첫 60초를 제외했다. 12M~192M의 처리율은 약 3.4만~3.9만 records/s 범위에 머물렀다. 데이터가 커진다고 일관되게 빨라지거나 느려지는 패턴은 아니다. 데이터 검증 시간은 규모에 따라 증가해 192M에서 Run당 약 47분을 차지했다.</p></section>')
h.append('<section id="jvm"><h2>SF 12M: JVM 수 비교</h2>')
rows=[]
for r in sorted([r for r in records if r['s']['records']==12000000],key=lambda r:int(r['s']['params']['NUM_INSTANCES_PER_CLIENT'])):
 ps=[p for p in r['ph'] if p['phase']=='measured'];rows.append([r['s']['params']['NUM_INSTANCES_PER_CLIENT'],' / '.join(fmt(x['iotps_calc']) for x in r['s']['runs']),' / '.join(fmt(p['stats']['driver']['mean']) for p in ps),' / '.join(fmt(p['stats']['driver']['max']) for p in ps)])
h.append(table(['JVM','처리율 R1 / R2','driver 평균 R1 / R2','driver 최대 R1 / R2'],rows))
h.append('<p>12개가 이번 표본에서는 높은 처리율과 16개보다 낮은 driver CPU 사용을 보였다. 다음 실험 기준으로 적절하지만 최적값으로 확정할 수 없다. 각 조건은 두 Run뿐이고, 12개 실험은 별도 생성한 EC2에서 실행했다. JVM별 client ID가 row key에 포함되어 JVM 수 변화는 요청 동시성 외에 키 범위 구성에도 영향을 준다.</p></section>')
h.append('<section id="findings"><h2>병목·분산 해석</h2><ul><li><b>driver의 지속적인 8 vCPU 포화는 확인되지 않았다.</b> 특정 구간의 CPU 제약은 남아 있으며 평균에 여유가 있다는 이유로 완전히 배제할 수 없다.</li><li><b>worker별 CPU 상한과 부하 편중이 함께 관측된다.</b> 합계가 18코어 미만이어도 개별 worker는 짧은 구간에 quota를 소진할 수 있다. 스로틀링 주기 비율은 실행시간 손실률이 아니다.</li><li><b>초기 리전 구조가 실험에 영향을 준다.</b> 기존 매크로는 rhel 접두사로 사전 분할하지만 실제 키는 driver 접두사이고, 매 Run의 truncate가 리전 경계를 초기화한다. 자동 분할과 재배치가 충분히 진행되기 전까지 일부 worker에 집중될 수 있다. 앞선 12M-i16에서는 본 측정 시작 2초 전에도 두 worker에 usertable 리전이 없었다.</li><li><b>1 GiB 고정 분할은 SF 증가에 따라 리전 수를 늘린다.</b> 리전 수 증가 자체를 성능 저하의 증거로 취급하지 않는다. worker별 지연·대기열·메모리와 함께 판단해야 한다.</li><li>다음 개선 비교는 실제 키 범위에 맞춘 동일한 사전 분할·초기화, 또는 split 1→2/4 GiB 중 한 변수만 변경하는 방식이 적절하다. 실행 중 조건을 바꾸지 않는다. driver CPU 증설도 별도 대조 실험으로 분리한다.</li></ul></section><h2 id="details">실험별 상세</h2><p>아래 항목을 펼치면 시간대·검증·자원 그래프·worker별 수치·원본 링크를 볼 수 있다. 노랑=워밍업, 파랑=본 측정, 보라=검증. 그래프 간 세로축 범위는 다를 수 있다.</p>')
for r in records:
 d,s,ph,metrics=r['d'],r['s'],r['ph'],r['m'];h.append('<details><summary>'+html.escape(d.name)+' · JVM '+s['params']['NUM_INSTANCES_PER_CLIENT']+'</summary>')
 rows=[]
 for p in ph:
  rows.append([p['run'],KR[p['phase']],clock(p['start']),clock(p['end']),fmt((p['end']-p['start'])/60),fmt(p['stats']['driver']['mean']),p['stats']['driver']['n'],str(p['line_start'])+'–'+str(p['line_end'])])
 h.append(table(['Run','단계','시작 KST','종료 KST','로그 구간 분','driver 평균 코어','샘플 수','콘솔 원본 줄'],rows))
 lr=[]
 for sr in s['runs']:
  la=sr.get('latency',{});lr.append([sr['run'],fmt(sr['warmup_s']),fmt(sr['run_s']),fmt(la.get('avg_ms')),fmt(la.get('p95_ms_mean')),fmt(la.get('p99_ms_mean')),fmt(la.get('max_ms'))])
 h.append(table(['Run','Kit 워밍업 초','Kit 측정 초','삽입 평균 ms','JVM별 p95 평균 ms','JVM별 p99 평균 ms','최대 지연 ms'],lr))
 h.append('<p><small>지연 통계는 각 JVM의 YCSB 결과 요약이다. JVM별 percentile의 평균은 전체 요청을 합친 percentile이 아니다. 최대 지연의 단발성 증가와 지속적 처리율 저하는 구분해야 한다.</small></p>')
 h.append('<p>검증 성공: 행 수 '+str(r['checks'][0])+'회 / 복제 '+str(r['checks'][1])+'회. Kit IoTps 출력: '+(' / '.join(map(str,r['official'])) or '없음')+'. driver 샘플 최대 간격: '+str(int(r['gap']))+'초.</p>')
 fig,axs=plt.subplots(8,1,figsize=(13,16),sharex=True,layout='constrained')
 for m,v in selected(metrics[19],'driver'):plotline(axs[0],v,'driver',color='#c62c45')
 axs[0].axhline(8,ls='--',color='gray',label='8 vCPU');axs[0].set_ylim(0,9)
 for m,v in selected(metrics[19],'worker'):plotline(axs[1],v,label(m))
 axs[1].axhline(3,ls='--',color='gray',label='3 vCPU')
 for m,v in metrics[23]:plotline(axs[2],v,label(m))
 for m,v in r['mem'].values():
  if any(k in m.get('name','') for k in ['driver','worker']):plotline(axs[3],v,label(m),100)
 for m,v in metrics[9]:plotline(axs[4],v,label(m))
 plotline(axs[5],combined(metrics[7]),'HBase writes/s');plotline(axs[5],combined(metrics[8]),'HBase reads/s')
 for m,v in metrics[10]:plotline(axs[6],v,label(m))
 plotline(axs[7],combined(metrics[13]),'Flush queue');plotline(axs[7],combined(metrics[14]),'Compaction queue')
 for ax,title in zip(axs,['Driver CPU cores','Worker CPU cores','Throttled periods %','Memory / limit %','Region count (incl. system)','HBase requests/s','Mutate p99 (ms)','Total queued tasks']):shade(ax,ph);ax.set_ylabel(title,fontsize=8)
 axs[0].set_title(d.name+' | KST',loc='left');axs[-1].set_xlabel('KST | yellow warmup / blue measured / purple validation')
 h.append(pic(fig))
 wr=[]
 for p in ph:
  if p['phase']!='measured':continue
  for w in range(1,7):
   vv=[]
   for q in [19,23,9]:
    ss=[(m,v) for m,v in metrics[q] if (m.get('node') or m.get('name'))==f'bigdata-hbase-worker-{w}']
    st=stat(combined(ss),p['start']+60,p['end']);vv.append(fmt(st['mean']))
   wr.append([p['run'],w,*vv])
 h.append(table(['Run','worker','CPU 평균 코어','스로틀링 %','리전 수 평균'],wr).replace('CPU 평균 코어','CPU 평균 코어'))
 h.append('<details><summary>전체 Prometheus 쿼리와 원본 데이터</summary><p>빈 결과는 0이 아닌 미수집이다. CPU 이외의 JVM heap/GC 지표는 driver JVM을 직접 계측한 것이 아니다.</p>')
 h.append(table(['지표','시계열 수','원본'],[[html.escape(q['title']),len(metrics[i]),link(d,'prometheus/'+q['file'],q['file'])] for i,q in enumerate(r['qs'],1)]))
 h.append('</details><p>'+ ' · '.join(link(d,f,t) for f,t in [('summary.json','요약 JSON'),('kit/kit-console-ts.txt','시각 포함 Kit 로그'),('meta/resources.txt','실제 CPU·메모리 설정'),('meta/git.txt','Git 버전'),('meta/experiment.env','실험 설정'),('cluster-status-after.txt','종료 시 리전 배치')])+'</p></details>')
h.append('<section id="method"><h2>계산 방법·재현·한계</h2><ul><li>원본은 상위 폴더의 각 실행 결과이며 수정하지 않았다. 본 보고서는 summary.json, Kit 콘솔, Prometheus query-range JSON을 읽어 재생성한다. Kit 출력 IoTps는 콘솔에서 직접 추출했다.</li><li>단계 경계는 UTC 타임스탬프가 붙은 콘솔 수신 시각이다. 원문 내부 시각과 드물게 1초 차이날 수 있으며, Kit Total Time과 로그 구간 시간은 동일하지 않다. 처리율은 SF/Kit 측정초를 사용한다.</li><li>rate 지표는 직전 1분 평균, 내보내기 간격은 15초다. 단계 간 혼입을 줄이려고 자원 통계는 시작 후 60초부터 종료 직전까지 관측 샘플의 산술평균을 사용한다. 결측을 0으로 채우지 않고 22.5초 초과 공백은 그래프에서 연결하지 않는다. 짧은 단계에는 샘플이 없을 수 있다.</li><li>같은 이름의 이전 컨테이너 메모리 시계열은 샘플이 가장 많은 ID를 선택해 제외했다. worker 합계는 모든 worker 샘플이 함께 있는 시각에서 계산한다. HBase 요청 카운터는 Kit records/s와 다른 의미이며 리전 이동·재시작의 영향을 받을 수 있다.</li><li>모든 실험의 네트워크 수신 쿼리는 비어 있다. EBS 장치별 지연·대기열과 driver JVM별 GC/프로파일이 없어 단일 병목을 확정할 수 없다. 96M은 팀원 실행, 192M은 400 GiB worker EBS 설정이며 실행일·호스트·리전 배치 차이도 있다.</li><li>분할 정책·용량은 설정 정보이며 실제 디스크 여유는 별도 관측이 필요하다. HDFS 복제본은 여러 DataNode에 분산되므로 리전 배치와 물리 블록 배치를 혼동하지 않는다.</li></ul><p><b>폴더 구성:</b> report.html 하나에 표와 모든 핵심 그래프를 포함했다. build_report.py는 재생성용 코드이며 Python 3와 matplotlib이 필요하다. 이 폴더에서 <code>python3 build_report.py</code>로 갱신한다. 원본 링크를 쓰려면 상위 실행 폴더를 함께 유지한다. 보고서 자체는 외부 네트워크 없이 열린다.</p></section></main></html>')
(OUT/'report.html').write_text('\n'.join(h))
print('Generated',len(records),'experiments; report bytes=',(OUT/'report.html').stat().st_size)

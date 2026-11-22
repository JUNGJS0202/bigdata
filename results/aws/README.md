# AWS 실험 결과


| 결과 폴더 | 실험 | 키트 JVM | 대표 IoTps (Run 1 / 2) | 측정 시간 (Run 1 / 2) | 키트 시간 조건 |
|---|---|---|---|---|---|
| `20261121T035342Z-sf-w6-096m` | SF 9,600만, worker 6 | 12 | **34,027.9** (34,027.9 / 34,643.3) | 2,821 / 2,771초 | 충족 |

## 결과 폴더 안내

| 파일·폴더 | 내용 |
|---|---|
| `summary.md` | **먼저 볼 것.** Run별 워밍업·측정 시간, IoTps, 검증 결과, 지연, 행 크기 |
| `summary.json` | 위 요약의 원자료(비교 스크립트가 읽음) |
| `kit/` | 키트 결과: `TPCx-IoT-result-Records.log`(키트 공식 요약), `kit-console-ts.txt`(전체 출력, 줄마다 시각), `logs/`, `run1-dat/`·`run2-dat/`(인스턴스별 처리량·지연), 사용한 `Benchmark_Parameters.sh` |
| `meta/` | 실행 환경: 실험 조건, 인스턴스·CPU·디스크 사양, 컨테이너별 CPU·메모리, JVM 힙, 커밋 해시, 설정 사본 |
| `status/` | 측정 중 2분마다 기록: RegionServer별 리전 수·HDFS 사용량(`*-cluster.txt`), 컨테이너 CPU·메모리(`*-stats.txt`) |
| `prometheus/` | 측정 구간의 모니터링 지표(Grafana 대시보드와 같은 쿼리, JSON). 목록은 `index.json` |
| `cluster-status-before/after.txt` | 키트 시작 전·끝난 뒤 리전 배치 |
| `smoke-test.txt`, `stop-cluster.txt` | 기동 점검, 정상 종료 기록 |

## 저장소에 올리지 않은 것

용량 때문에 아래는 올리지 않았습니다. 필요하시면 얘기해주세요..

- `containers.log.gz`: 전체 컨테이너 로그(24 MB)
- `experiment.log`: 자동화 스크립트 전체 출력
- `kit/kit-console.txt`: 시각 없는 키트 출력(`kit-console-ts.txt`와 내용 같음)
- 중간에 멈춘 실행(`20261120T144848Z-sf-w6-096m`)


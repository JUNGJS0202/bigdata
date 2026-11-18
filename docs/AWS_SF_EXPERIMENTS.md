# worker 6개 고정: SF를 2배씩 증가시키는 실험

목적은 같은 자원에서 데이터 규모·실행시간이 증가할 때 처리량, 지연, GC, 리전 분할과 compaction이 어떻게 달라지는지 보는 것이다. worker 확장성(weak scaling)과 별도 실험이다. 설정 파일은 `experiments/sf-w6/`에 있다.

## 고정 조건과 변화량

worker=6, worker당 CPU 상한 3·메모리 12g, RS heap 6g, DN heap 1g, driver JVM=8·스레드 10, split=1024 MiB, flush=128 MiB, 리전 관찰 주기 120초. EBS 성능·호스트 CPU 배정도 실험 간 동일하게 유지한다. JVM 16개가 필요하다고 예비 측정에서 판단하면 모든 SF 파일을 동일하게 변경한다.

총 SF는 `RECORDS_PER_WORKER × 6`이다. 6으로 나누어떨어지고 JVM 8개로도 균등 분배되도록 600만 건부터 시작한다. 워밍업도 같은 SF로 늘린다. 따라서 순수 측정 건수만의 효과가 아니라 워밍업 데이터량과 장기 부하 효과를 함께 관찰한다. 매 실험은 데이터 초기화부터 시작하며, 이전 단계에 데이터를 이어 넣지 않는다. 작은 단계에서는 리전 분산·compaction이 안정되지 않을 수 있다. 1800초 미만 결과는 예비 비교용이다.

## 후보와 용량 한계

| 총 SF | worker당 건수 | 값 데이터 기준 계획 공간, 전체 | worker당 |
|---:|---:|---:|---:|
| 600만 | 100만 | 48 GB | 8 GB |
| 1200만 | 200만 | 96 GB | 16 GB |
| 2400만 | 400만 | 192 GB | 32 GB |
| 4800만 | 800만 | 384 GB | 64 GB |
| 9600만 | 1600만 | 768 GB | 128 GB |
| 1억 9200만 | 3200만 | 1536 GB | 256 GB |
| 3억 8400만 | 6400만 | 3072 GB | 512 GB |

계획 공간 = (워밍업 SF + 측정 SF) × 행 크기 × 복제 2 × compaction 여유 2。표는 행 크기를 값 부분인 1000바이트로 가정한 예시다. 키·메타데이터·WAL·파일시스템 여유·worker 편중은 별도이며 실제 점유량 보장이 아니다. GB는 10진, GiB는 2진 단위다. Run 사이 데이터 정리도 로그로 확인한다.

현재 6×200 GiB의 80%를 사용 가능 예산으로 잡으면:

```
SF 최대 추정 ≈ (6 × 200 × 2^30 × 0.8) / (8 × 실측 논리 행 바이트)
행 1000 B: 약 1.29억 건
행 1500 B: 약 8590만 건
행 2000 B: 약 6440만 건
```

이 예산에서 WAL 등을 따로 빼면 상한은 더 낮아진다. 따라서 **4800만까지 먼저 측정하고 9600만은 조건부**, 1억9200만 이상은 증설 검토 단계로 분리했다. 상한은 M7i의 RAM만으로 결정되지 않는다. HBase는 디스크에 저장하므로 CPU·디스크 성능은 시간에, 저장 공간과 예산은 실행 가능한 규모에 영향을 준다.

확장 후보: 1억9200만은 worker당 400 GiB, 3억8400만은 worker당 800 GiB부터 용량 계획을 검토한다. 이는 행 1000 B 예시의 여유 후보일 뿐이며 행 크기·WAL에 따라 더 필요하다. 정확한 비교를 위해 필요한 용량을 먼저 확보한 뒤 시리즈 전체를 같은 조건으로 실행하는 것이 좋다.

## 실행

AWS_SETUP.md의 호스트 준비와 6개 worker 디스크 마운트를 먼저 끝낸다. tmux에서 저장소 루트 기준으로 한 단계씩 실행한다. 아래 실행은 기존 실험 데이터를 초기화하며 확인을 요청한다.

```bash
bash scripts/aws.sh experiment experiments/sf-w6/sf-w6-006m.env
bash scripts/aws.sh experiment experiments/sf-w6/sf-w6-012m.env
bash scripts/aws.sh experiment experiments/sf-w6/sf-w6-024m.env
bash scripts/aws.sh experiment experiments/sf-w6/sf-w6-048m.env
# 아래는 직전 결과와 디스크 공간 확인 후 실행
bash scripts/aws.sh experiment experiments/sf-w6/sf-w6-096m.env
```

각 단계 후 확인:

- Run 1/2 행 수·복제 검증과 오류 로그. 시간 조건 충족은 별도 확인.
- worker별 디스크 여유: `df -h /srv/bigdata/worker-root/workers/*`; 최종값뿐 아니라 실행 중 최고 사용량도 관찰.
- `meta/usertable-du.txt`의 논리 크기/검증된 행 수로 행 크기 추정. flush되지 않은 MemStore 데이터는 du에 없을 수 있어 짧은 실행의 결과만으로 용량을 확정하지 않는다.
- 다음 단계는 데이터를 2배로 늘린다. 여유 공간 20% 확보가 어려우면 중단하고 증설한다. 자동 중단/공간 보장은 구현되어 있지 않다.
- 처리량·지연·GC·flush/compaction 큐·리전 분포 및 driver CPU. 관측된 사용량이 높으면 원인을 기록한다.

증설 후 선택적으로:

```bash
bash scripts/aws.sh experiment experiments/sf-w6/extended/sf-w6-192m.env
bash scripts/aws.sh experiment experiments/sf-w6/extended/sf-w6-384m.env
```

전체 파일을 와일드카드로 무인 연속 실행하지 않는다. 각 단계의 공간·시간 확인 후 다음 단계로 진행한다. 결과 로그·Prometheus 데이터가 쌓이는 observability 볼륨도 별도로 확인한다.

## 결과 비교와 시간 예산

```bash
bash scripts/aws.sh compare-sf /srv/bigdata/observability/runs/*-sf-w6-*/
```

SF 숫자순으로 각 Run의 워밍업/측정 시간, 계산 IoTps, p99, 시간 조건을 보여준다. 기존 `compare`는 worker 증가에 대한 효율을 계산하므로 이 실험에는 사용하지 않는다. 메타데이터와 원본 로그를 함께 확인한다.

워밍업·측정 처리량이 모두 R이라면 전체 부하 시간(Run 두 번)은 약 `4 × SF / R`이며 검증·초기화 시간은 별도다. 예를 들어 5만 건/초에서 9600만은 약 2시간8분, 1억9200만은 4시간16분, 3억8400만은 8시간32분이다. 데이터가 커져 처리량이 떨어지면 더 오래 걸린다. 처리량/시간 증가를 보되, 이 결과를 worker 증가에 따른 확장 효율로 해석하지 않는다.

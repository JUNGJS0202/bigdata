# PR7

## 목적

클러스터 모니터링을 추가합니다(완료 기준 6). 함께 master·worker의 파일 핸들 한도를 올리고, AWS 이전 문서를 정리하고, 실행 가이드를 추가합니다.

## 구성

| 구성 요소 | 버전 | 역할 | SUT |
|---|---|---|---|
| jmx_exporter (Java 에이전트) | 1.7.0 | 각 JVM의 JMX 지표를 HTTP로 노출. ZooKeeper 7071, NameNode 7072, HMaster 7073, DataNode 7074, RegionServer 7075 | O (JVM 안) |
| Prometheus | v3.13.4 | 15초마다 수집·저장 | X |
| Grafana | 12.4.13 | 대시보드 `TPCx-IoT Overview` 자동 등록 | X |
| node-exporter | v1.12.1 | 호스트 지표 | X |
| cAdvisor | v0.60.6 | 컨테이너별 지표 | X |

모니터링 컨테이너는 `docker compose --profile monitoring up -d`로 켤 때만 실행됩니다. 포트는 `127.0.0.1`의 3000(Grafana), 9090(Prometheus)만 엽니다.

## 추가·변경한 파일

| 파일 | 내용 |
|---|---|
| `images/base/Dockerfile` | jmx_exporter jar 다운로드와 SHA-256 검증 |
| `config/hadoop/hadoop-env.sh`, `config/hbase/hbase-env.sh` | NameNode·DataNode·HMaster·RegionServer에만 에이전트 추가 |
| `compose.yaml` | ZooKeeper 에이전트, 모니터링 서비스 4개와 볼륨 2개, master·worker `ulimits.nofile: 65536` |
| `config/jmx/jmx-exporter.yaml` | 에이전트 공통 설정. 리전별 지표(`sub=Regions`) 제외 |
| `config/prometheus/prometheus.yml` | 수집 대상. worker는 컨테이너 이름을 DNS로 찾아 `node` 라벨을 붙임 |
| `config/grafana/` | 데이터 소스·대시보드 자동 등록, 대시보드 JSON |
| `.env.example` | Grafana 관리자 계정 변수 |
| `docs/AWS_MIGRATION.md` | AWS로 옮길 때 바꿀 항목만 남기도록 정리 |
| `docs/RUN_GUIDE.md` | 로컬 실행 가이드 (실행, 점검, 키트 실행, 모니터링, 초기화, 문제 해결) |
| `docs/DISCLOSURE.md` | 에이전트 JVM 옵션, 파일 핸들 한도, 모니터링 구성 공시 |

### 설계 시 주의한 점

- **에이전트는 역할별 변수에만 넣습니다.** `HADOOP_OPTS`, `HBASE_OPTS`에 넣으면 `hdfs dfsadmin`, `hbase shell`, RowCounter 같은 CLI도 같은 포트를 열다 실패합니다.
- **리전별 지표는 수집하지 않습니다.** 리전 수만큼 시계열이 늘어나므로 RegionServer 단위의 `regionCount`로 분포를 봅니다.
- **cAdvisor는 `/var/run` 전체를 마운트합니다.** Docker가 containerd 이미지 저장소를 쓰면 cAdvisor가 containerd 소켓에서 컨테이너 정보를 읽기 때문입니다. Docker 소켓만 마운트했을 때는 컨테이너별 지표가 나오지 않았습니다.

## 검증 결과

2026-11-04, Windows(amd64) Docker Desktop, worker 3개, `--profile monitoring`으로 실행했습니다.

| 항목 | 결과 |
|---|---|
| 에이전트 응답 | HMaster `hadoop_hbase_*` 147줄, RegionServer 271줄 |
| Grafana 리전 수 패널 | worker별 0·1·1 (시스템 테이블 리전 2개) |
| 쓰기 요청 / 초 패널 | 키트 Run 1·2 구간에 worker별 선이 나타남 |
| cAdvisor | 컨테이너 이름 라벨 9개 확인 (`bigdata-hbase-master-1`, `worker-1~3`, `driver-1`, 모니터링 4개) |
| smoke-test | 통과 (HEALTHY, 평균 복제 수 2.0, DataNode 3개) |
| 키트 스모크 실행 | Run 1·2 모두 복제 수·행 수 검사 Success. 행 수 83,195 / 83,193, RowCounter 실행 시 리전 8개 |
| 에이전트 포트 충돌 | 키트 로그에 `Address already in use` 등 없음 |

인스턴스당 처리량은 683~739 ops/s로 PR4(약 1,130 ops/s)보다 낮았습니다. worker 수, 분할 정책, 모니터링이 동시에 바뀌어 원인을 나눌 수 없고, 10초짜리 로컬 실행이라 성능 비교에는 쓰지 않습니다.
AWS 측정에서는 모니터링을 켠 실행과 끈 실행을 비교해 영향을 확인합니다.

## 남은 작업

- Apache 바이너리(Hadoop, HBase, ZooKeeper) 체크섬 검증
- HBase `lib/`의 Hadoop jar 버전 확인
- smoke-test에 컨테이너 재시작 여부 확인 추가 (완료 기준 1)
- ARM64(Mac)에서 모니터링 동작 확인
- 아키텍처 설명 자료, README 갱신, `DISCLOSURE.md` 최종 확인

## feature/wrapup 병합 후 상태

Apache 체크섬 검증과 Hadoop 2.7.7 라이브러리 정렬은 반영했습니다. 상세 기록은 [DEPENDENCY_VALIDATION.md](DEPENDENCY_VALIDATION.md)를 참고합니다. 위 검증 결과는 PR7 당시의 결과입니다.

병합 시 `docs/PR7.md` 이름 충돌은 이 문서를 유지하고 의존성 보정 기록을 별도 파일로 옮겨 해결했습니다. 공시 문서에서는 모니터링을 8절, 배포본 검증을 9절로 유지합니다.

Mac ARM64 병합 검증: 이미지 빌드, HBase 쓰기·읽기, HDFS 복제 2.0, `/hbase` fsck HEALTHY, RowCounter 83,189행(최종 `ROWS=` 1개), Hadoop 실행 버전 2.7.7 확인. Prometheus 12개 대상 UP, HDFS·HBase 주요 지표와 Grafana DB 정상 응답도 확인했습니다. 원본 프로젝트 대신 별도 테스트 프로젝트를 사용했으며 테스트용 Prometheus 설정에서만 worker DNS 이름을 바꿨습니다.

Mac Docker Desktop에서는 `/var/run`이 macOS 디렉터리로 연결되어 Docker·containerd 소켓을 찾지 못했습니다. `compose.yaml`에서 `/run/containerd:/run/containerd:ro`, `/var/run/docker.sock:/docker.sock:ro`, `--docker=unix:///docker.sock`으로 보정했습니다. 보정 후 컨테이너 9개의 메모리 지표와 Grafana `TPCx-IoT Overview` 대시보드 등록을 확인했습니다. 소켓 연결은 사용자 승인 후 검증했으며 읽기 전용 마운트도 런타임 API 제어 권한을 제한하지 않습니다.

검증 로그는 로컬 `logs/merge-validation/`에 보관합니다(커밋 제외). 이번 검증은 기능 통합 확인이며 전체 Kit 재실행이나 AWS 성능 측정은 포함하지 않았습니다.

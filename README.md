# TPCx-IoT on Docker

빅데이터 수업 팀 과제 저장소입니다. TPC의 IoT 게이트웨이 벤치마크인 **TPCx-IoT 2.1.2**를 실행할 HBase 클러스터를 Docker Compose로 설계·구축합니다.

- **main 브랜치**: 로컬에서 리허설할 수 있는 설계·구축 완성본입니다.
- **aws/main 브랜치(현재)**: main에 AWS 측정 설정을 더한 브랜치입니다. EC2 한 대(리눅스)에서 확장성 실험을 합니다. main에 합치지 않습니다.

클러스터는 master 1개(NameNode, HMaster, ZooKeeper), worker N개(DataNode, RegionServer, 기본 3개), driver 1개(TPCx-IoT 키트)로 구성됩니다.
선택적으로 모니터링(Prometheus, Grafana, node-exporter, cAdvisor, jmx_exporter)을 함께 띄울 수 있습니다.
사용 버전은 HBase 1.2.12, Hadoop 2.7.7, ZooKeeper 3.4.14, OpenJDK 8입니다.

## 주요 문서

| 문서 | 내용 |
|---|---|
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | 전체 아키텍처, 설계 결정과 근거, 규격 대응, 검증 결과, 한계. 처음 보는 사람은 여기서 시작 |
| [`docs/RUN_GUIDE.md`](docs/RUN_GUIDE.md) | 로컬 실행 방법: 준비, 실행, 점검, 키트 실행, 모니터링, 종료·초기화 |
| [`docs/DISCLOSURE.md`](docs/DISCLOSURE.md) | 기본값에서 바꾼 설정 목록 (규격 2.4·6.4 공시 대상) |
| `docs/PR1.md` ~ `docs/PR8.md` | PR별 작업 기록과 당시 검증 결과 |

## AWS에서 실행할 때

아래 순서로 보면 됩니다.

| 문서 | 내용 |
|---|---|
| [`docs/AWS_QUICKSTART.md`](docs/AWS_QUICKSTART.md) | **처음 보는 사람은 여기부터.** 환경 구성 → 실험 → 결과 받기 → 정리를 한 장으로 |
| [`docs/AWS_ARCHITECTURE.md`](docs/AWS_ARCHITECTURE.md) | AWS 환경 설명: 구성·자원 배분·설계 이유, 만드는 방법(Terraform·수동), 문제 해결 |
| [`docs/AWS_EXPERIMENTS.md`](docs/AWS_EXPERIMENTS.md) | 실험 설계(SF 시리즈), 배치 실행, 결과 정리 |
| [`infra/aws/README.md`](infra/aws/README.md) | Terraform 사용법(생성·증설·시작·중지·삭제) |
| [`docs/DISCLOSURE.md`](docs/DISCLOSURE.md) | AWS 적용값 공시 (맨 위 AWS 표) |

## 저장소 구조

```
.
├── compose.yaml            # 전체 서비스 정의 (SUT, driver, 모니터링)
├── .env.example            # 환경 변수 예시 (Grafana 관리자 계정)
├── images/
│   ├── base/               # master·worker 공통 이미지: Hadoop·HBase·ZooKeeper 설치, 체크섬, Hadoop JAR 정렬, jmx_exporter
│   └── driver/             # base를 상속한 키트 실행 이미지
├── config/                 # 컨테이너에 읽기 전용으로 마운트하는 설정
│   ├── hadoop/ hbase/ zookeeper/
│   ├── driver/             # 키트 파라미터 수정본, 드라이버 호스트 목록, clush 그룹
│   ├── jmx/ prometheus/ grafana/   # 모니터링 설정과 대시보드
├── scripts/
│   ├── start-node.sh       # master·worker 기동·종료
│   ├── prepare-worker.sh   # worker 이름·데이터 폴더·자동 분할 설정
│   ├── start-driver.sh     # driver 기동 (키트 작업본, SSH, 클라이언트 설정)
│   ├── smoke-test.sh       # 기본 동작 점검
│   ├── cluster-status.sh   # 리전 배치·요청 수 조회
│   ├── stop-cluster.sh     # 정상 종료
│   ├── aws.sh              # (aws) AWS Compose 문맥 래퍼: preflight, up, experiment, compare …
│   ├── aws-preflight.py    # (aws) CPU·메모리·EBS 마운트 사전 점검
│   ├── aws-experiment.sh   # (aws) 실험 파일 기반 실행·결과 보존
│   └── aws-summarize.py    # (aws) 결과 요약·비교, Prometheus 지표 내보내기
├── infra/aws/              # (aws) Terraform(EC2·EBS·보안 그룹·user-data)과 deploy·connect·power 스크립트
├── experiments/            # (aws) 실험 파일: sf-w6/(SF 시리즈), batches/(배치 목록), pilot-*, weak-*
├── docs/                   # 위 문서들
└── kit/                    # TPCx-IoT 키트 (저장소에 포함하지 않음)
```

## 저장소에 포함하지 않는 것

- `kit/`: TPC 라이선스 때문에 각자 TPC에서 받아 `kit/TPCx-IoT_Tools_v2.1.2/`에 압축을 풉니다.
- `.env`: `.env.example`을 복사해 사용합니다.
- `results/`, `logs/`: 실행 결과와 로그

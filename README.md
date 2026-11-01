# TPCx-IoT on Docker

TPCx-IoT 2.1.2 벤치마크를 실행하기 위한 HBase 클러스터를 Docker로 구성하는 프로젝트입니다.
로컬에서 리허설한 뒤, 같은 구성을 AWS EC2 1대로 옮겨 측정하는 것을 목표로 합니다.

## 스택

| 구성 요소 | 버전 |
|---|---|
| OS (컨테이너 베이스) | Ubuntu 22.04 |
| Docker Engine | 27.x |
| HBase | 1.2.12 |
| Hadoop HDFS | 2.7.7 |
| ZooKeeper | 3.4.14 |
| Java | OpenJDK 8 |
| 벤치마크 | TPCx-IoT 2.1.2 |
| 모니터링 | Prometheus + Grafana |

## 저장소 구조

```
.
├── compose.yaml        # 전체 컨테이너 정의
├── .env.example       # 환경별 설정값 예시
├── images/            # 직접 빌드하는 Docker 이미지
│   ├── base/          # SUT 공통 이미지 (Hadoop, HBase, ZooKeeper)
│   └── driver/        # 키트 실행용 이미지
├── config/            # 설정 파일 (컨테이너에 읽기 전용으로 마운트)
│   ├── hadoop/
│   ├── hbase/
│   ├── zookeeper/
│   ├── jmx/           # jmx_exporter 규칙
│   ├── prometheus/
│   ├── grafana/
│   └── driver/        # 키트 파라미터 수정본
├── scripts/           # 키트 설정 적용, 구축 점검 스크립트
├── docs/              # 설계 문서, 구축 기록
└── kit/               # TPCx-IoT 키트 (저장소에 포함되지 않음)
```

## 작업 규칙

- 설정 변경은 `config/` 안의 파일에서만 합니다. 컨테이너 안에서 직접 수정하지 않습니다.
- 키트 파라미터를 바꿀 때는 `config/driver/`에 수정본을 두고 스크립트로 `kit/`에 복사합니다.
  키트의 Java 코드와 스크립트 실행 로직은 수정하지 않습니다 (TPCx-IoT 규격 2.1.3).
- `kit/`와 `.env`는 커밋하지 않습니다.

# PR1

## 목적

드라이버 없이 master 1개와 worker 2개로 HBase 클러스터를 구성합니다.
이번 작업은 컨테이너 간 연결과 기본 저장·조회 기능을 확인하는 단계입니다.

## 컨테이너 구성

| 컨테이너 | 서비스 | 역할 | 메모리 상한 |
|---|---|---|---|
| master | NameNode, HMaster, ZooKeeper | 파일 위치 관리, 리전 배치 관리, 서버 등록·상태 조정 | 3 GiB |
| worker1 | DataNode, RegionServer | HDFS 블록 저장, HBase 읽기·쓰기 처리 | 2 GiB |
| worker2 | DataNode, RegionServer | HDFS 블록 저장, HBase 읽기·쓰기 처리 | 2 GiB |

세 컨테이너는 Compose 네트워크에서 서비스 이름으로 통신합니다.
RegionServer는 ZooKeeper를 통해 클러스터에 참여하고 HDFS에 데이터를 저장합니다.
HDFS 복제 수는 2이며, 두 DataNode에 블록 복제본을 보관합니다.

## 추가한 파일

| 파일 | 내용 |
|---|---|
| `compose.yaml` | 서비스 구성, 네트워크, 볼륨, 메모리 제한, 상태 확인 |
| `images/base/Dockerfile` | Java 8, Hadoop 2.7.7, HBase 1.2.12, ZooKeeper 3.4.14 공통 이미지 |
| `config/hadoop/` | NameNode 주소, 데이터 저장 경로, 복제 수, 메모리·로그 설정 |
| `config/hbase/` | HDFS 저장 위치, ZooKeeper 주소, 서버 이름, 메모리·로그 설정 |
| `config/zookeeper/zoo.cfg` | ZooKeeper 포트와 데이터 저장 경로 |
| `scripts/start-node.sh` | 역할별 서비스 기동, 연결 대기, 종료 처리 |
| `scripts/smoke-test.sh` | 서버 등록, HBase 저장·조회, HDFS 복제 확인 |
| `.dockerignore` | Kit·Git·로그 등을 이미지 빌드 대상에서 제외 |

설정 원본은 읽기 전용으로 마운트합니다. HBase 설정의 `__HOSTNAME__`은
시작 시 각 컨테이너 이름으로 치환합니다. 이 설정으로 Docker의 역방향 DNS 때문에
같은 worker가 서로 다른 이름으로 중복 등록되던 문제를 해결했습니다.

## 실행 방법

Docker 메모리는 약 8 GiB를 권장합니다. 저장소 루트에서 실행합니다.

```sh
docker compose up -d --build  # 이미지 빌드 및 실행
docker compose ps            # 컨테이너 상태 확인
bash scripts/smoke-test.sh    # 기본 기능 검증
docker compose logs -f       # 로그 확인
```

- [HDFS 관리 화면](http://localhost:50070)
- [HBase 관리 화면](http://localhost:16010)

상태 확인은 관리 화면 응답과 ZooKeeper 생존 여부를 검사합니다.
HBase가 실제 요청을 받을 준비가 됐는지는 검증 스크립트에서 별도로 기다립니다.

```sh
docker compose stop          # 중지
docker compose start         # 재실행
docker compose down          # 컨테이너 제거, 데이터 보존
```

데이터는 컨테이너별 Docker 볼륨에 유지됩니다.
`docker compose down -v`는 볼륨까지 삭제하므로 초기화할 때만 사용합니다.
설정 변경은 `docker compose restart`, 이미지·시작 스크립트 변경은
`docker compose up -d --build`로 반영합니다.

## 검증 결과

2026-11-01, Docker Desktop ARM64 환경에서 확인했습니다.

- 이미지 빌드 및 컨테이너 3개 기동 성공.
- DataNode 2개, RegionServer 2개 정상 등록.
- HBase 테이블 생성·저장·조회·flush·scan·삭제 성공.
- HDFS 파일의 실제 복제본 2개 확인. 손상·누락·복제 부족 없음.
- 컨테이너 재생성 후 기존 HBase 값 조회 성공.
- 관리 화면 2개 모두 HTTP 200 응답.

검증용 HBase 테이블은 삭제했으며, HDFS의 `/smoke/data`는 확인용으로 남깁니다.
재시작 후 데이터 유지 검사는 별도로 수행했으며, smoke-test에는 재시작 과정이 포함되지 않습니다.

## 범위

Kit 실행과 성능 측정, 공식 TPC 규격 검증은 포함하지 않습니다.
같은 PC의 두 복제본이므로 PC 자체의 장애에 대비하는 구성은 아닙니다.
ARM64 Hadoop 네이티브 라이브러리 및 중복 SLF4J 바인딩 경고는 남아 있지만,
위 기본 기능 검증은 통과했습니다.

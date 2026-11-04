# 배포본 및 Hadoop 의존성 검증

## 목적

AWS 이전 체크리스트 7번 중 Apache 다운로드 검증과 HBase의 Hadoop 라이브러리 정렬을 수행합니다.
이 문서는 의존성 보정 작업 당시의 기록입니다. 이후 main의 PR7을 병합하여 파일 핸들 한도와 모니터링도 포함됐습니다. AWS 자원 설정은 아직 미확정입니다.

## 수정한 파일

| 파일 | 변경 |
|---|---|
| `images/base/apache.sha512` | Apache 공식 SHA-512 값을 고정 |
| `images/base/install-apache.sh` | 다운로드 → 체크섬 확인 → 압축 해제. 불일치하면 빌드 중단 |
| `images/base/align-hadoop.sh` | HBase의 Hadoop 2.5.1 모듈을 설치된 2.7.7 모듈로 연결하고 실행 버전 검사 |
| `images/base/Dockerfile` | 두 스크립트를 이미지 빌드에 적용 |
| `scripts/start-driver.sh` | driver의 작업별 INFO 카운터를 숨겨 Kit가 최종 행 수 하나만 읽도록 함 |

## 변경 이유

### 1. 다운로드 파일 검증

기존 빌드는 다운로드 성공 여부만 확인하고 바로 압축을 풀었습니다.
Hadoop 2.7.7, HBase 1.2.12, ZooKeeper 3.4.14의 SHA-512를 저장소에 고정하고 압축 해제 전에 검사합니다.
이는 고정한 배포본과의 일치 검사이며, PGP 서명 검증을 추가한 것은 아닙니다.
BuildKit 다운로드 캐시를 사용하되 캐시 파일도 매번 검사합니다. 불일치한 캐시는 자동으로 신뢰하거나 압축 해제하지 않습니다.
기존 HBase 다운로드 URL은 현재 404이므로 공식 경로인 `hbase/hbase-1.2.12/`로 수정했습니다.

공식 체크섬 출처:

- [Hadoop 2.7.7](https://archive.apache.org/dist/hadoop/common/hadoop-2.7.7/hadoop-2.7.7.tar.gz.mds)
- [HBase 1.2.12](https://archive.apache.org/dist/hbase/hbase-1.2.12/hbase-1.2.12-bin.tar.gz.sha512)
- [ZooKeeper 3.4.14](https://archive.apache.org/dist/zookeeper/zookeeper-3.4.14/zookeeper-3.4.14.tar.gz.sha512)

### 2. HBase가 사용하는 Hadoop 버전 정렬

기존 이미지의 `/opt/hbase/lib`에는 Hadoop 2.5.1 JAR 14개가 있었습니다.
HBase 실행기는 이를 Hadoop 2.7.7 클래스패스보다 먼저 추가하며, 실제 `hbase org.apache.hadoop.util.VersionInfo`도 `Hadoop 2.5.1`을 출력했습니다.

실행 모듈 13개를 설치된 Hadoop 2.7.7의 대응 JAR로 심볼릭 링크합니다.
`hadoop-client-2.5.1.jar`는 Maven 메타데이터만 포함한 집합 아티팩트입니다. 실행 클래스가 없는지 검사한 뒤 제거합니다.
HBase 실행기가 뒤에 추가하는 Hadoop 클래스패스는 유지하여 Hadoop 배포본의 나머지 의존성도 사용할 수 있게 합니다.
예상한 기존 파일 또는 교체 파일이 없으면 빌드를 실패시킵니다.

[Apache HBase 가이드](https://hbase.apache.org/book.html#hadoop)는 분산 구성에서 HBase에 포함된 Hadoop JAR를 클러스터 버전과 맞추도록 안내합니다.
공통 이미지를 상속하는 master·worker·driver의 HBase CLI에 적용되며, Kit 자체 binding JAR와 실행 로직은 변경하지 않습니다.

### 3. Hadoop 2.7의 RowCounter 로그 호환성

첫 시험에서 `org.apache.hadoop.mapred.Task`가 작업별 `ROWS=`도 INFO로 출력해 Kit가 여러 숫자를 읽었습니다.
Kit는 `integer expression expected`가 발생해도 성공 메시지를 출력하므로, 이 첫 결과는 검증 성공으로 인정하지 않습니다.
driver의 실행용 Log4j 설정에서 해당 로거만 WARN으로 올립니다. 작업별 WARN·ERROR와 `org.apache.hadoop.mapreduce.Job`의 최종 합계는 유지합니다.
Kit의 카운트·판정 코드와 서버 로그 설정은 바꾸지 않습니다. 재검증에서는 Run별 `ROWS=`가 숫자 한 개인지도 확인합니다.

## 검증 결과

2026-11-03, ARM64 Docker Desktop에서 기존 볼륨과 분리된 `bigdata-dependency-check` 프로젝트로 검증했습니다.

| 항목 | 결과 |
|---|---|
| 잘못된 다운로드 캐시 | SHA-512 불일치 시 압축 해제 전에 중단 |
| HBase 실행 버전 | `Hadoop 2.5.1` → `Hadoop 2.7.7` |
| 실제 클래스 로딩 | Common·HDFS·MapReduce·YARN·인증 클래스 모두 2.7.7 JAR 사용 |
| worker 3개 기본 검사 | 저장·조회·복제 통과 |
| 로그 수정 후 Kit Run 1 / Run 2 | 각각 83,189행. Run별 `ROWS=` 한 개, 숫자 파싱 오류 없음 |
| 복제 검사 | Kit 두 Run 통과. 별도 fsck HEALTHY, 평균 복제 2.0, 누락·손상·미복제 블록 0 |
| Kit 원본 비교 | 설정 덮어쓰기·Kit 생성 workload 등을 제외한 원본 파일 170개 일치 |

짧은 기능 검증이며 IoTps 성능 측정 결과는 아닙니다. 결과 로그는 Git에서 제외되는 `logs/dependency-validation/`에 보관합니다.

2026-11-04 최종 확인:

- 공식 배포본 3개의 SHA-512 일치와 `docker compose build master driver` 성공을 확인했습니다. 느린 다운로드는 호스트에서 범위 요청으로 완료한 후 BuildKit 캐시에 넣었으며, 최종 빌드에서 다시 체크섬을 검사했습니다.
- 최종 이미지의 HBase `lib/` 전체 JAR 해시가 위 Kit 검증에 사용한 시험 이미지와 일치합니다.
- 중지된 검증 프로젝트를 최종 이미지와 기존 검증 볼륨으로 재생성했습니다. 기본 검사 통과, 기존 `usertable` 83,189행 유지, HDFS HEALTHY·평균 복제 2.0·누락 및 손상 0을 확인했습니다.
- 기존 `bigdata-hbase` 프로젝트는 중지 상태를 유지했습니다. 검증용 컨테이너도 확인 후 중지했고 데이터 볼륨은 보존했습니다.
- 종료 시 driver·master는 코드 0, worker는 종료 유예시간 후 코드 137(OOMKilled=false)이었습니다. master를 먼저 중지하면 worker의 종료 중 HDFS 접근이 불가능해지는 점이 있어, 전체 클러스터의 정상 종료 순서는 별도 보완 대상입니다.

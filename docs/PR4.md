# PR4

## 목적

PR3의 driver로 키트 스모크 실행을 해 보고, 데이터 검증이 실제로는 통과하지 못하고 있던 문제 두 가지를 고칩니다.
수정 전에는 행 수를 읽지 못했는데도 키트가 `Data Validation Success`를 출력했습니다.

## 수정한 파일

| 파일 | 변경 | 이유 |
|---|---|---|
| `config/hadoop/log4j.properties` | `log4j.appender.console.target=System.err` 추가 | 아래 1 |
| `config/hbase/log4j.properties` | 같은 줄 추가 | 아래 1 |
| `scripts/start-driver.sh` | driver의 `hbase-site.xml`에 `fs.defaultFS=file:///` 추가 | 아래 2 |

### 1. 로그가 stdout으로 나가 키트가 검증 결과를 읽지 못함

PR1의 log4j 설정에는 출력 대상이 없어 log4j 기본값인 stdout으로 로그가 나갔습니다.
Hadoop 2.7.7과 HBase 1.2.12의 원본 설정은 모두 `System.err`입니다.

- 행 수 검사는 RowCounter의 stderr만 파일로 저장하고 거기서 `ROWS=`를 찾습니다. 로그가 stdout으로 가면 행 수가 빈 값이 됩니다.
- 복제 수 검사는 `hadoop fs -stat %r ... | head -n 1`, 즉 첫 줄만 읽습니다. ARM64처럼 네이티브 라이브러리 경고가 나오는 환경에서는 숫자 대신 경고 문장을 읽게 됩니다.
- 두 경우 모두 키트의 비교 구문이 에러로 끝나면서 Success로 처리됩니다.

### 2. RowCounter가 로컬 모드에서 실패

YARN이 없어서 RowCounter는 driver 안에서 MapReduce 로컬 모드로 실행됩니다.
Hadoop 2.7.7의 `JobResourceUploader`(129~130행)는 의존 jar 경로에서 `file:` 스킴을 떼어 냅니다.
남은 경로가 `fs.defaultFS`(hdfs) 기준으로 다시 해석되면서 아래 에러로 실패했습니다.

```
File does not exist: hdfs://master:9000/opt/hbase-1.2.12/lib/hbase-client-1.2.12.jar
```

driver의 `hbase-site.xml`에만 `fs.defaultFS=file:///`을 넣어 해결했습니다.

- `hbase-site.xml`은 `core-site.xml`보다 나중에 읽히므로 HBase 명령(`hbase shell`, RowCounter, YCSB)에만 적용됩니다.
- 복제 수 검사(`hadoop fs -stat`)는 계속 HDFS를 봅니다.
- HBase 데이터 위치는 `hbase.rootdir`에 `hdfs://`로 명시돼 있어 영향이 없습니다.
- SUT 설정은 바뀌지 않습니다. 기본값에서 바꾼 클라이언트 설정이므로 공시 대상입니다.

## 검증 결과

2026-11-02, Windows(amd64) Docker Desktop에서 `./TPCx-IoT-master.sh Hbase`를 실행했습니다.
레코드 4만 건, 인스턴스 4개로 설정한 스모크 실행입니다.

| 항목 | Run 1 | Run 2 |
|---|---|---|
| 복제 수 검사 | Success | Success |
| 행 수 (목표 40,000 이상) | 83,192 | 83,191 |
| RowCounter | 성공 | 성공 |
| 워밍업 / 측정 시간 | 11초 / 11초 | 10초 / 10초 |
| IoTps | 없음 (30분 미만) | 없음 (30분 미만) |

행 수가 4만이 아닌 이유는 두 가지입니다.

- 인스턴스마다 설정한 작업량(10,000)보다 약 4% 많은 10,397~10,400건을 insert합니다. 키트 동작이며, 이유는 jar 내부라 확인하지 못했습니다.
- `master.sh`의 워밍업 후 테이블 비우기가 주석 처리되어 있어, 워밍업 데이터가 남은 채로 측정 실행이 이어집니다.

Run 2 기준으로 워밍업과 측정 실행의 insert 합계는 83,192건이고, RowCounter 결과는 83,191건입니다.
1건 차이는 같은 키로 덮어써진 것으로 추정합니다.

## 확인된 사항

- **리전 분할이 유지되지 않음**: RowCounter 로그에 `number of splits:1`이 찍혔습니다. 테이블 생성 때 나눈 리전 41개가 매 Run 시작 시 `truncate`로 사라지고 리전 1개로 실행됩니다(PR3 참고).
- ARM64 환경 검증은 아직 하지 않았습니다.

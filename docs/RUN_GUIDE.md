# 실행 가이드 (로컬)

저장소를 처음 받은 뒤 클러스터를 띄우고, 점검하고, 키트를 실행하는 순서입니다.
명령은 저장소 루트에서 실행합니다. Windows에서는 PowerShell이 아니라 **Git Bash**를 사용합니다.

## 1. 준비

| 항목 | 내용 |
|---|---|
| Docker Desktop | 메모리 12 GiB 이상 권장 (컨테이너 메모리 상한 합계: SUT·driver 약 11 GiB + 모니터링 약 1.1 GiB). Windows(WSL2)는 `%UserProfile%\.wslconfig`의 `[wsl2] memory=12GB`로 설정한 뒤 `wsl --shutdown` |
| 저장소 경로 | 한글·공백이 없는 경로 권장 |
| 키트 | TPC에서 받은 키트를 `kit/TPCx-IoT_Tools_v2.1.2/`에 압축 해제 (폴더 이름이 정확히 같아야 함). `kit/`는 커밋하지 않음 |
| `.env` (선택) | `.env.example`을 복사해 Grafana 관리자 비밀번호 지정. 없으면 `admin` / `admin` |

## 2. 클러스터 실행

```bash
docker compose --profile monitoring up -d --build   # SUT + driver + 모니터링
docker compose up -d --build                        # 모니터링 없이 실행할 때
docker compose --profile monitoring ps              # 상태 확인
```

- 첫 실행은 이미지 빌드 때문에 오래 걸립니다.
- master는 DataNode가 복제 수(2)만큼 뜬 뒤 HMaster를 시작합니다. `docker compose logs master | grep "Live DataNodes"`로 확인할 수 있습니다.
- master·worker가 healthy가 되면 driver가 시작됩니다.

## 3. 기본 점검

```bash
bash scripts/smoke-test.sh      # RegionServer 등록, HBase 쓰기·읽기, HDFS 복제 확인
bash scripts/cluster-status.sh  # RegionServer별 리전 배치와 요청 수
```

smoke-test는 RegionServer를 최대 몇 분 기다린 뒤 결과를 한꺼번에 출력합니다. 마지막에 `fsck` 결과 `HEALTHY`, `Average block replication: 2.0`이 나오면 통과입니다.

## 4. 키트 실행

```bash
docker compose exec driver bash
./TPCx-IoT-master.sh Hbase      # 인자 Hbase 필수
exit
```

결과 판정은 `TPCx-IoT-result-Records.log`에서 Run 1, Run 2 각각 아래 줄로 합니다.

| 줄 | 판정 |
|---|---|
| `Data Validation Success === Replication factor is greater than or equal to 2` | 필요 |
| `Data Validation Success === Run result is ok, N records are inserted` | 필요. **N에 숫자가 있어야 함** (빈칸이면 실패) |
| `No Performance Metric (IoTps) as run time ... less than 30 minutes` | 로컬 스모크 실행에서는 정상 |

결과 꺼내기 (`results/`는 커밋되지 않음):

```bash
mkdir -p results
docker compose cp driver:/opt/tpcx-iot/TPCx-IoT-result-Records.log results/
docker compose cp driver:/opt/tpcx-iot/logs results/kit-logs
```

키트 파라미터는 `config/driver/Benchmark_Parameters.sh`에서 바꿉니다. 키트 원본 파일은 수정하지 않습니다.

## 5. 모니터링

| 화면 | 주소 | 용도 |
|---|---|---|
| Grafana | http://localhost:3000 (`admin` / `admin`, 처음 비밀번호 변경은 Skip 가능) | 대시보드 `TPCx-IoT Overview` |
| Prometheus | http://localhost:9090/targets | 수집 대상 12개가 UP인지 확인 |
| HDFS | http://localhost:50070 | NameNode 상태 |
| HBase | http://localhost:16010 | HMaster, 테이블·리전 |

키트를 실행하는 동안 Grafana 시간 범위를 짧게(예: Last 15 minutes) 두면 RegionServer별 쓰기 요청과 리전 수 변화를 볼 수 있습니다.
Docker Desktop에서는 호스트·컨테이너 지표가 PC가 아니라 Docker 내부 VM 기준입니다.
cAdvisor는 Docker 소켓을 `/docker.sock`에, containerd 디렉터리를 `/run/containerd`에 별도로 연결합니다. Mac에서는 `/var/run` 전체 마운트만으로 소켓이 전달되지 않을 수 있습니다. 읽기 전용 마운트도 Docker·containerd API 제어 권한을 제한하지 않으므로 신뢰하는 cAdvisor 이미지에만 제공해야 합니다.

## 6. 설정을 바꾼 뒤 반영

설정은 `config/` 안에서만 바꿉니다. 컨테이너 안에서 직접 수정하지 않습니다.

| 바꾼 것 | 반영 명령 |
|---|---|
| `config/hadoop`, `config/hbase`, `config/zookeeper` | `docker compose restart` |
| `config/driver` (키트 파라미터) | `docker compose restart driver` |
| `config/prometheus` | `docker compose restart prometheus` |
| `images/`, `scripts/` | `docker compose --profile monitoring up -d --build` |
| `compose.yaml`의 worker `scale`·`command` | `docker compose up -d --no-deps worker` |

## 7. 중지와 초기화

```bash
bash scripts/stop-cluster.sh                 # 정상 종료 (데이터 유지). 키트 실행이 끝난 뒤 사용
docker compose --profile monitoring start    # 다시 시작
docker compose --profile monitoring down     # 컨테이너 제거 (데이터 유지). stop-cluster.sh 다음에 실행
docker compose --profile monitoring down -v  # 볼륨까지 삭제 → HDFS·HBase·지표 데이터 초기화
```

`stop-cluster.sh`는 driver → HBase 전체(`hbase master stop`) → HDFS·ZooKeeper → 모니터링 순서로 내립니다.
정상 종료되면 master·worker가 `Exited (0)`으로 표시됩니다.
`docker compose stop`만 쓰면 worker들이 동시에 내려가면서 RegionServer가 종료 유예 시간을 넘겨 `Exited (137)`로 강제 종료될 수 있습니다.
`--profile monitoring`을 빼면 모니터링 컨테이너는 내려가지 않고 남을 수 있습니다.

PR4 이전에 만든 볼륨이 남아 있으면 초기화할 때 예전 worker 볼륨도 지웁니다.

```bash
docker volume rm bigdata-hbase_worker1-data bigdata-hbase_worker2-data
```

## 8. 문제 해결

| 증상 | 원인 | 해결 |
|---|---|---|
| `bash: docker: command not found` | 컨테이너 안에서 `docker` 명령 실행 | `exit`로 나와서 호스트에서 실행 |
| `Select-String: command not found` | Git Bash에서 PowerShell 명령 사용 | `grep` 사용 |
| PowerShell의 `bash`로 실행했더니 `docker`를 못 찾음 | WSL의 bash가 실행됨 | Git Bash 창에서 실행 |
| 컨테이너가 exit 137로 종료 | SIGKILL: 메모리 부족 또는 종료 유예 시간 초과 | `docker inspect <컨테이너> --format '{{.State.OOMKilled}}'`가 true면 메모리 증설 또는 모니터링 끄기. false이고 중지할 때 생겼다면 `bash scripts/stop-cluster.sh`로 종료 |
| smoke-test가 `HBase did not become ready`, `ServerNotRunningYetException` | 예전 볼륨의 NameNode가 safe mode에 머묾 (`hdfs dfsadmin -safemode get`이 ON) | 7절처럼 볼륨 초기화 |
| 키트 실행 시 `Benchmark_Macros_.sh` 관련 에러 | 인자 누락 | `./TPCx-IoT-master.sh Hbase` |
| `records are inserted` 앞의 숫자가 빈칸 | 행 수를 읽지 못함 | `logs/IoTValidate-time-run*.txt`에 `ROWS=`가 있는지와 RowCounter 에러 확인 |
| 띄운 직후 RegionServer 지표(`hadoop_hbase_regioncount`)가 없음 | RegionServer가 HMaster에 등록되기 전에는 지표가 생성되지 않음 | 1~2분 뒤 다시 확인 |
| Grafana 로그인 화면에 구글 로그인만 보임 | 다른 프로그램이 3000번 포트 사용 | `curl -s localhost:3000/api/health`로 확인. 필요하면 `compose.yaml`의 Grafana 포트를 `127.0.0.1:3001:3000`으로 변경 |

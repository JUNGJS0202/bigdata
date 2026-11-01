# PR3

## 목적

TPCx-IoT 키트를 실행할 driver 컨테이너를 추가합니다. 키트 실행과 성능 측정은 포함하지 않습니다.
저장소 줄바꿈을 LF로 고정하는 `.gitattributes`도 함께 추가합니다.

## 추가·변경한 파일

| 파일 | 내용 |
|---|---|
| `.gitattributes` | 텍스트 파일 LF 고정. CRLF면 컨테이너 안 셸 스크립트가 깨짐 |
| `compose.yaml` | driver 서비스 추가. SUT 3개가 healthy가 된 뒤 시작, 메모리 2 GiB |
| `images/driver/Dockerfile` | base 이미지 + python2, ssh, clush, bc, 시스템 정보 수집 도구 |
| `images/driver/ssh_config` | 내부 네트워크에서 호스트 키 확인 없이 접속 |
| `scripts/start-driver.sh` | 설정 반영, 키트 작업본 준비, SSH 준비 후 sshd 실행 |
| `config/driver/Benchmark_Parameters.sh` | 키트 파라미터 수정본 |
| `config/driver/client_driver_host_list.txt` | 드라이버 호스트 목록 (`driver`) |
| `config/driver/clush-groups.cfg` | `clush -a` 대상 노드 (`driver`) |

## 설계

- **base 이미지 상속**: 키트 검증 단계가 `hadoop fs`, `hbase shell`, `RowCounter`를 호출하므로 SUT와 같은 바이너리·설정을 씁니다.
- **키트는 이미지에 넣지 않음**: `./kit/TPCx-IoT_Tools_v2.1.2`를 읽기 전용으로 마운트하고, 시작 시 `/opt/tpcx-iot`로 복사해 씁니다. 키트 Java 코드와 스크립트는 수정하지 않습니다(규격 2.1.3).
- **HBase 접속 설정**: 키트 런처는 `hbase12-binding/conf/`를 클래스패스에 넣으므로 여기에 `hbase-site.xml`을 둡니다. 없으면 ZooKeeper 주소가 localhost가 됩니다.
- **SSH**: `master.sh`가 드라이버 한 대여도 `clush`, `scp`로 자기 자신에게 접속하므로 driver에서 sshd를 실행합니다. ssh 세션은 Docker `ENV`를 물려받지 않아 `/etc/environment`로 `PATH`, `JAVA_HOME`을 전달합니다.
- **python2**: 키트 런처가 Python 2 문법입니다. Ubuntu 22.04에는 `python-is-python2`가 없어 링크를 직접 만듭니다.

## 키트 파라미터 수정본

로컬 스모크용 값입니다. 원본과 다른 값은 공시 대상입니다(규격 2.4, 6.4).

| 항목 | 원본 | 수정본 |
|---|---|---|
| `NUM_CLIENTS` | 3 | 1 |
| `NUM_INSTANCES_PER_CLIENT` | 40 | 4 |
| `DATABASE_RECORDS_COUNT` | 18,000,000,000 | 40,000 |
| `WARMUP_RECORDS_COUNT` | 18,000,000,000 | 40,000 |
| `DATABASE_CLIENT` | timechodb | hbase12 |
| `USER` | timechodb | root |

## 키트에서 확인한 사항

- **행 키 접두사**는 `<호스트 이름><인스턴스 번호>`입니다(`driver1`~`driver4`). 리전 분할 기준도 이를 따라야 합니다.
- **매 Run 시작 시 `truncate`** 가 실행되는데, HBase 1.2.12의 `truncate`는 분할 경계를 유지하지 않습니다. 사전 분할이 첫 Run 전에 사라집니다.
- **복제 수 검사**는 `.regioninfo` 파일의 복제 수 속성을 읽습니다. 결과가 비어도 실패로 기록되지 않으므로 로그에서 값 2를 직접 확인해야 합니다.

## 검증 결과

아직 빌드·실행하지 않았습니다. 스크립트 문법 검사, 설치 패키지 존재 여부, LF 줄바꿈만 확인했습니다.

## 남은 결정 사항

- 리전 분할: 키트 스크립트 수정 vs HBase 자동 분할
- clush 대상: driver만 vs SUT 포함 (SUT에 sshd 필요)
- 키트 로그 보관: `docker compose cp` vs 볼륨

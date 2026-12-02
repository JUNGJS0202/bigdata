# 생성됨: scripts/aws-experiment.sh, 실험 sf-w6-012m-i12. 아래 주석의 값보다 실제 대입값이 우선합니다.
# TPCx-IoT 키트 Benchmark_Parameters.sh 수정본 (원본: kit/TPCx-IoT_Tools_v2.1.2/Benchmark_Parameters.sh)
# driver 시작 시 scripts/start-driver.sh 가 /opt/tpcx-iot/ 에 덮어쓴다. 원본과 다른 값은 모두 공시 대상(규격 2.4, 6.4).
#
# 원본과 다른 값                     원본          이유
#   NUM_CLIENTS                      3        →  1    드라이버 컨테이너 1대
#   NUM_INSTANCES_PER_CLIENT         40       →  8    AWS 예비 측정용. 처리량을 보고 증설
#   DATABASE_RECORDS_COUNT           180억    →  1000만  AWS 예비 측정용 (1800초 보장 아님)
#   WARMUP_RECORDS_COUNT             180억    →  1000만  AWS 예비 측정용 (1800초 보장 아님)
#   DATABASE_CLIENT                  timechodb → hbase12  YCSB 바인딩 이름(bin/bindings.properties)
#   USER                             timechodb → root
NUM_CLIENTS=1
NUM_THREADS_PER_INSTANCE=10 # do not change per benchmark requirements (10)
NUM_INSTANCES_PER_CLIENT=12
DATABASE_RECORDS_COUNT=12000000
WARMUP_RECORDS_COUNT=12000000
DATABASE_CLIENT=hbase12
USER=root
SLEEP_BETWEEN_RUNS=60

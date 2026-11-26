# TPCx-IoT on AWS (HBase · Docker Compose)

TPCx-IoT 2.1.2 벤치마크를 EC2 한 대 위의 HBase 클러스터(Docker Compose)로 측정한 빅데이터 수업 팀 과제입니다.

## 아키텍처

```mermaid
flowchart LR
  subgraph EC2["EC2 m7i.8xlarge · 32 vCPU · 128 GiB · Ubuntu 24.04"]
    direction LR
    subgraph DRV["driver · 8 vCPU (SUT 밖)"]
      K["TPCx-IoT 키트<br/>YCSB JVM 12개 × 스레드 10"]
    end
    subgraph SUT["SUT · 22 vCPU"]
      M["master<br/>NameNode · HMaster · ZooKeeper"]
      W["worker × 6<br/>DataNode + RegionServer<br/>각 3 CPU · 12 GiB"]
    end
    subgraph MON["모니터링 · 2 vCPU"]
      P["Prometheus · Grafana<br/>node-exporter · cAdvisor"]
    end
  end
  K -- "insert / scan" --> W
  K -. "리전 위치 조회" .-> M
  M --- W
  W --- EW[("EBS gp3 200 GiB × 6<br/>worker마다 1개, 복제 2")]
  M --- EM[("EBS 50 GiB")]
  P -. "지표 수집" .-> W
```

HBase 1.2.12 · Hadoop 2.7.7 · ZooKeeper 3.4.14 · OpenJDK 8. 환경은 Terraform(`infra/aws/`)으로 만듭니다.

## 결과: SF(레코드 수) 확장 (worker 6 고정)

| SF | IoTps (Run 1 / Run 2) | 대표 IoTps | 1,200만 대비 | 측정 시간 (Run 1 / 2) | 키트 시간 조건(≥1800초) |
|---:|---|---:|---:|---|---|
| 1,200만 | 39,399 / 36,371 | 36,371 | 1.00 | 305 / 330초 | 미충족 |
| 2,400만 | 37,698 / 36,759 | 36,759 | 1.01 | 637 / 653초 | 미충족 |
| 4,800만 | 36,138 / 37,761 | 36,138 | 0.99 | 1,328 / 1,271초 | 미충족 |
| 9,600만 | 34,028 / 34,643 | **34,028** | 0.94 | 2,821 / 2,771초 | 충족 |

비공식 측정(TPC 감사 없음). IoTps = SF ÷ 측정 시간, 대표값은 두 Run 중 낮은 값(규격 2.3·4.3). 원자료: [`results/aws/`](results/aws/).

## How to run

```bash
bash infra/aws/setup-local.sh                      # 처음 한 번: Terraform·AWS 키·SSH 키
terraform -chdir=infra/aws init && terraform -chdir=infra/aws apply
bash infra/aws/deploy.sh                           # 저장소·키트 업로드, 점검
bash infra/aws/connect.sh                          # EC2 접속 (Grafana localhost:3000)
#   EC2에서: bash scripts/aws.sh batch experiments/batches/sf-3-large.list
bash infra/aws/power.sh stop                       # 쉬는 동안 중지
terraform -chdir=infra/aws destroy                 # 끝나면 삭제
```

TPC 키트는 라이선스 때문에 저장소에 없습니다. TPC에서 받은 zip을 `kit/`에 둡니다.
자세히: [실행 순서](docs/AWS_QUICKSTART.md) · [AWS 환경](docs/AWS_ARCHITECTURE.md) · [실험](docs/AWS_EXPERIMENTS.md) · [클러스터 설계](docs/ARCHITECTURE.md) · [설정 공시](docs/DISCLOSURE.md)

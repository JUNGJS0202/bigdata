#!/usr/bin/env bash
# 인스턴스 시작/중지(Terraform aws_ec2_instance_state). 상태는 power.auto.tfvars에 남아 이후 apply에서도 유지된다.
#   bash infra/aws/power.sh stop     # 클러스터 정상 종료 → 인스턴스 중지 (EBS·결과는 유지, 인스턴스 요금 없음)
#   bash infra/aws/power.sh start    # 인스턴스 시작 (퍼블릭 IP가 바뀜)
#   bash infra/aws/power.sh status
source "$(dirname "$0")/common.sh"
case ${1:-} in
  stop)
    if load_target 2>/dev/null; then
      if remote 'pgrep -f TPCx-IoT-master.sh >/dev/null || tmux ls 2>/dev/null | grep -q .' 2>/dev/null; then
        echo '실행 중인 키트나 tmux 세션이 있습니다. 끝났는지 확인 후 다시 실행하세요(강제: FORCE=1).' >&2
        [[ ${FORCE:-0} == 1 ]] || exit 1
      fi
      echo '클러스터 정상 종료'
      remote 'cd ~/bigdata 2>/dev/null && [ -f .env.aws ] && bash scripts/aws.sh stop' || true
    fi
    echo 'instance_state = "stopped"' > "$TF_DIR/power.auto.tfvars"
    "$TF" -chdir="$TF_DIR" apply -auto-approve -target=aws_ec2_instance_state.this
    "$TF" -chdir="$TF_DIR" apply -auto-approve -refresh-only >/dev/null
    echo '중지됨. EBS(데이터·결과) 요금은 계속 나갑니다.' ;;
  start)
    echo 'instance_state = "running"' > "$TF_DIR/power.auto.tfvars"
    "$TF" -chdir="$TF_DIR" apply -auto-approve -target=aws_ec2_instance_state.this
    "$TF" -chdir="$TF_DIR" apply -auto-approve -refresh-only >/dev/null
    echo "퍼블릭 IP: $(tf_out public_ip)"
    echo '디스크·컨테이너 상태 확인: bash infra/aws/connect.sh "findmnt -t ext4; cd ~/bigdata && bash scripts/aws.sh preflight"' ;;
  status)
    "$TF" -chdir="$TF_DIR" apply -auto-approve -refresh-only >/dev/null
    echo "state=$(grep -o '"[a-z]*"' "$TF_DIR/power.auto.tfvars" 2>/dev/null || echo running) ip=$(tf_out public_ip)" ;;
  *) echo 'Usage: bash infra/aws/power.sh {start|stop|status}' >&2; exit 2 ;;
esac

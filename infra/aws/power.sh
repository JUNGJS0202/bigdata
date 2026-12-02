#!/usr/bin/env bash
# 인스턴스 시작/중지(Terraform aws_ec2_instance_state). 상태는 power.auto.tfvars에 남아 이후 apply에서도 유지된다.
#   bash infra/aws/power.sh stop     # 클러스터 정상 종료 → 인스턴스 중지 (EBS·결과는 유지, 인스턴스 요금 없음)
#   bash infra/aws/power.sh start    # 인스턴스 시작 (퍼블릭 IP가 바뀜)
#   bash infra/aws/power.sh status
source "$(dirname "$0")/common.sh"

# 시작·중지만 적용한다. 계획에 인스턴스 교체·삭제가 섞여 있으면 적용하지 않고 멈춘다
# (-target은 의존하는 aws_instance의 변경까지 함께 적용하므로, 교체가 계획돼 있으면 조용히 새 인스턴스가 생긴다).
power_apply() {
  local out="$TF_DIR/.power-plan.txt"
  tf plan -input=false -no-color -target=aws_ec2_instance_state.this -out=power.tfplan > "$out" 2>&1 \
    || { tail -20 "$out" >&2; exit 1; }
  if grep -Eq 'must be replaced|will be destroyed|forces replacement' "$out"; then
    echo '시작·중지 외에 인스턴스 교체·삭제가 계획에 있어 적용하지 않았습니다. 해당 부분:' >&2
    grep -E '^ *# |forces replacement' "$out" >&2
    echo "전체 계획: $out  — 원인을 확인한 뒤 다시 실행하세요." >&2
    rm -f "$TF_DIR/power.tfplan"
    exit 1
  fi
  tf apply -input=false -auto-approve power.tfplan
  rm -f "$TF_DIR/power.tfplan"
}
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
    power_apply
    tf apply -auto-approve -refresh-only >/dev/null
    echo '중지됨. EBS(데이터·결과) 요금은 계속 나갑니다.' ;;
  start)
    echo 'instance_state = "running"' > "$TF_DIR/power.auto.tfvars"
    power_apply
    tf apply -auto-approve -refresh-only >/dev/null
    echo "퍼블릭 IP: $(tf_out public_ip)"
    echo '디스크·컨테이너 상태 확인: bash infra/aws/connect.sh "findmnt -t ext4; cd ~/bigdata && bash scripts/aws.sh preflight"' ;;
  status)
    tf apply -auto-approve -refresh-only >/dev/null
    echo "state=$(grep -o '"[a-z]*"' "$TF_DIR/power.auto.tfvars" 2>/dev/null || echo running) ip=$(tf_out public_ip)" ;;
  *) echo 'Usage: bash infra/aws/power.sh {start|stop|status}' >&2; exit 2 ;;
esac

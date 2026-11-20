# shellcheck shell=bash
# deploy.sh·power.sh·connect.sh 공통. 저장소 루트에서 실행되도록 맞추고 Terraform 출력을 읽는다.
set -euo pipefail
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'   # Git Bash가 원격 경로(/srv/...)를 Windows 경로로 바꾸지 않게
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
TF_DIR=$REPO_ROOT/infra/aws
TF=${TF:-terraform}
command -v "$TF" >/dev/null || { echo "terraform이 PATH에 없습니다 (infra/aws/README.md 1절)" >&2; exit 1; }

tf_out() { "$TF" -chdir="$TF_DIR" output -raw "$1"; }

load_target() {
  IP=$(tf_out public_ip 2>/dev/null || true)
  KEY=$(tf_out ssh_private_key_path 2>/dev/null || true)
  [[ -n $IP ]] || { echo '퍼블릭 IP가 없습니다. 인스턴스가 중지돼 있으면 infra/aws/power.sh start' >&2; exit 1; }
  [[ -f $KEY ]] || { echo "SSH 개인 키가 없습니다: $KEY" >&2; exit 1; }
  SSH_OPTS=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$TF_DIR/.known_hosts"
            -o ServerAliveInterval=30 -o ConnectTimeout=10)
}

remote() { ssh "${SSH_OPTS[@]}" "ubuntu@$IP" "$@"; }

# shellcheck shell=bash
# deploy.sh·power.sh·connect.sh 공통. 저장소 루트에서 실행되도록 맞추고 Terraform 출력을 읽는다.
set -euo pipefail
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
TF_DIR=$REPO_ROOT/infra/aws
TF=${TF:-terraform}
command -v "$TF" >/dev/null || { echo "terraform이 PATH에 없습니다 (infra/aws/README.md 1절)" >&2; exit 1; }

# terraform.exe(Windows 프로그램)에 /c/... 같은 Git Bash 경로를 넘기지 않도록 폴더로 들어가서 실행한다
tf() { (cd "$TF_DIR" && "$TF" "$@"); }
tf_out() { tf output -raw "$1"; }

# Windows Terraform은 C:\Users\... 형식을 돌려주므로 Git Bash의 ssh가 읽는 /c/Users/... 로 바꾼다
to_posix() { if command -v cygpath >/dev/null; then cygpath -u "$1"; else printf %s "$1"; fi; }

load_target() {
  IP=$(tf_out public_ip 2>/dev/null || true)
  KEY=$(tf_out ssh_private_key_path 2>/dev/null || true)
  [[ -n $KEY ]] && KEY=$(to_posix "$KEY")
  if [[ -z $IP ]]; then
    echo '퍼블릭 IP를 읽지 못했습니다. 아래 명령의 오류를 확인하세요(중지 상태면 infra/aws/power.sh start):' >&2
    echo "  (cd infra/aws && $TF output public_ip)" >&2
    exit 1
  fi
  [[ -f $KEY ]] || { echo "SSH 개인 키가 없습니다: $KEY" >&2; exit 1; }
  SSH_OPTS=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$TF_DIR/.known_hosts"
            -o ServerAliveInterval=30 -o ConnectTimeout=10)
}

remote() { ssh "${SSH_OPTS[@]}" "ubuntu@$IP" "$@"; }

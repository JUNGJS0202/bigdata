#!/usr/bin/env bash
# 로컬 PC 준비(한 번): Terraform 설치, AWS 액세스 키 등록, SSH 키, terraform.tfvars, 키트 확인.
# Windows는 Git Bash, macOS·Linux는 터미널에서 저장소 루트에서 실행:  bash infra/aws/setup-local.sh
# AWS CLI 없이 동작한다(Terraform이 ~/.aws/credentials 를 직접 읽는다).
set -euo pipefail
cd "$(dirname "$0")/../.."
TF_VERSION=1.9.8
PROFILE=${AWS_PROFILE_NAME:-bigdata}
REGION=ap-northeast-2

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
os=$(uname -s)

# ── 1. Terraform ──────────────────────────────────────────────────────
say '[1/5] Terraform'
if command -v terraform >/dev/null; then
  terraform version | head -1
else
  case $os in
    MINGW*|MSYS*|CYGWIN*)
      if command -v winget.exe >/dev/null; then
        winget.exe install --id Hashicorp.Terraform -e --silent --accept-source-agreements --accept-package-agreements
        # 새로 연 창에는 PATH가 잡히지만, 지금 창에서도 쓰도록 추가한다
        links="$(cygpath -u "$LOCALAPPDATA")/Microsoft/WinGet/Links"
        export PATH="$PATH:$links"
      fi
      if ! command -v terraform >/dev/null; then
        mkdir -p ~/bin
        curl -fsSLo /tmp/tf.zip "https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_windows_amd64.zip"
        unzip -o -q /tmp/tf.zip -d ~/bin && rm /tmp/tf.zip
        export PATH="$HOME/bin:$PATH"
      fi ;;
    Darwin)
      if command -v brew >/dev/null; then
        brew tap hashicorp/tap && brew install hashicorp/tap/terraform
      else
        arch=$([[ $(uname -m) == arm64 ]] && echo arm64 || echo amd64)
        mkdir -p ~/bin
        curl -fsSLo /tmp/tf.zip "https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_darwin_${arch}.zip"
        unzip -o -q /tmp/tf.zip -d ~/bin && rm /tmp/tf.zip
        export PATH="$HOME/bin:$PATH"
      fi ;;
    Linux)
      arch=$([[ $(uname -m) == aarch64 ]] && echo arm64 || echo amd64)
      mkdir -p ~/bin
      curl -fsSLo /tmp/tf.zip "https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_linux_${arch}.zip"
      unzip -o -q /tmp/tf.zip -d ~/bin && rm /tmp/tf.zip
      export PATH="$HOME/bin:$PATH" ;;
    *) echo "지원하지 않는 OS: $os" >&2; exit 1 ;;
  esac
  command -v terraform >/dev/null || { echo 'Terraform 설치 확인 실패. 터미널을 새로 열고 다시 실행하세요.' >&2; exit 1; }
  terraform version | head -1
  if [[ :$PATH: == *":$HOME/bin:"* ]] && ! grep -qs 'HOME/bin' ~/.bashrc; then
    echo 'export PATH="$HOME/bin:$PATH"' >> ~/.bashrc     # 새 터미널에서도 ~/bin의 terraform을 찾도록
  fi
fi

# ── 2. AWS 액세스 키 → ~/.aws/credentials [프로필] ────────────────────
say "[2/5] AWS 액세스 키 (프로필: $PROFILE)"
mkdir -p ~/.aws && chmod 700 ~/.aws
if grep -qs "^\[$PROFILE\]" ~/.aws/credentials; then
  echo "이미 등록됨(~/.aws/credentials의 [$PROFILE]). 바꾸려면 그 부분을 지우고 다시 실행하세요."
else
  echo 'IAM 사용자의 액세스 키를 입력하세요(콘솔 → IAM → 사용자 → 보안 자격 증명 → 액세스 키 만들기, 루트 계정 키는 쓰지 않음).'
  read -r -p 'Access key ID: ' key_id
  read -r -s -p 'Secret access key (입력이 보이지 않음): ' secret; echo
  [[ $key_id =~ ^A[A-Z0-9]{15,}$ && ${#secret} -ge 30 ]] || { echo '형식이 맞지 않습니다. 다시 확인하세요.' >&2; exit 1; }
  umask 077
  printf '\n[%s]\naws_access_key_id = %s\naws_secret_access_key = %s\n' "$PROFILE" "$key_id" "$secret" >> ~/.aws/credentials
  grep -qs "^\[profile $PROFILE\]" ~/.aws/config || printf '\n[profile %s]\nregion = %s\n' "$PROFILE" "$REGION" >> ~/.aws/config
  unset secret
  echo '저장: ~/.aws/credentials (권한 600)'
fi
# Terraform이 이 프로필을 쓰도록 셸 설정에 등록
grep -qs "AWS_PROFILE=$PROFILE" ~/.bashrc || echo "export AWS_PROFILE=$PROFILE" >> ~/.bashrc
export AWS_PROFILE=$PROFILE

# ── 3. SSH 키 ─────────────────────────────────────────────────────────
say '[3/5] SSH 키'
if [[ -f ~/.ssh/id_ed25519.pub ]]; then
  echo '있음: ~/.ssh/id_ed25519.pub'
else
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/id_ed25519
  echo '생성: ~/.ssh/id_ed25519(.pub)'
fi

# ── 4. terraform.tfvars ───────────────────────────────────────────────
say '[4/5] infra/aws/terraform.tfvars'
if [[ -f infra/aws/terraform.tfvars ]]; then
  echo '있음:'; grep -v '^\s*#' infra/aws/terraform.tfvars | sed '/^\s*$/d; s/^/  /'
else
  read -r -p '이름(owner, 소문자·숫자·하이픈 2~20자, 예: jungjs): ' owner
  [[ $owner =~ ^[a-z0-9-]{2,20}$ ]] || { echo 'owner 형식이 맞지 않습니다.' >&2; exit 1; }
  sed "s/^owner = .*/owner = \"$owner\"/" infra/aws/terraform.tfvars.example > infra/aws/terraform.tfvars
  echo "생성: owner = \"$owner\""
fi

# ── 5. 키트, 자격 증명 확인 ───────────────────────────────────────────
say '[5/5] 확인'
if ls kit/*-TPCX-IOT-Tool.zip >/dev/null 2>&1 || [[ -f kit/TPCx-IoT_Tools_v2.1.2/TPCx-IoT-master.sh ]]; then
  echo '키트: 있음'
else
  echo '키트: 없음 → TPC에서 받은 zip을 kit/ 에 두세요(deploy.sh 전까지)' >&2
fi
echo 'Terraform 초기화와 자격 증명 확인(provider 다운로드, 1~2분)...'
terraform -chdir=infra/aws init -input=false >/dev/null
if terraform -chdir=infra/aws plan -input=false -lock=false -refresh=false -no-color >/tmp/tfplan.txt 2>&1; then
  echo "자격 증명 OK. 생성 예정: $(grep -o 'Plan: .*' /tmp/tfplan.txt)"
else
  echo 'plan 실패. 마지막 줄:' >&2; tail -15 /tmp/tfplan.txt >&2; exit 1
fi

cat <<'MSG'

준비 완료. 아직 확인하지 못한 것: EC2 vCPU 할당량 32 이상
  (콘솔 → Service Quotas → Amazon EC2 → Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances)

다음 (새 터미널이면 AWS_PROFILE이 자동 적용됨):
  terraform -chdir=infra/aws apply
  bash infra/aws/deploy.sh
MSG

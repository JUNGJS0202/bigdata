#!/usr/bin/env bash
# terraform apply 뒤에 실행: 호스트 준비 완료를 기다린 다음 저장소(현재 브랜치의 커밋)와 키트를 올리고,
# .env.aws를 설치하고, 파일시스템 크기를 맞춘 뒤 preflight까지 한다. 여러 번 실행해도 된다(코드 갱신용).
#   bash infra/aws/deploy.sh            # 기본
#   FORCE=1 bash infra/aws/deploy.sh    # EC2 쪽 저장소에 커밋 안 한 수정이 있어도 덮어씀
#   KIT_ZIP=/path/to/kit.zip bash infra/aws/deploy.sh
source "$(dirname "$0")/common.sh"
load_target
cd "$REPO_ROOT"

echo "[1/6] SSH 대기: ubuntu@$IP"
for ((i = 0; i < 60; i++)); do remote true 2>/dev/null && break; sleep 10; done
remote true

echo "[2/6] 호스트 준비(user-data) 완료 대기 — 첫 부팅이면 수 분 걸립니다"
remote 'sudo cloud-init status --wait >/dev/null 2>&1 || true
        if [ -f /var/lib/bigdata/setup.done ]; then exit 0; fi
        echo "호스트 준비 실패. 로그 끝:" >&2; sudo tail -40 /var/log/bigdata-setup.log >&2; exit 1'

echo "[3/6] 저장소 업로드"
branch=$(git symbolic-ref --short -q HEAD) || { echo '브랜치에 있어야 합니다(detached HEAD 불가)' >&2; exit 1; }
if [[ -n $(git status --porcelain --untracked-files=no) ]]; then
  echo "  주의: 커밋하지 않은 변경은 올라가지 않습니다(커밋된 $branch 의 $(git rev-parse --short HEAD)만 올림)" >&2
fi
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
git bundle create -q "$tmp/repo.bundle" "$branch"
scp -q "${SSH_OPTS[@]}" "$tmp/repo.bundle" "ubuntu@$IP:/tmp/repo.bundle"
remote "set -e
  if [ -d ~/bigdata/.git ]; then
    cd ~/bigdata
    if [ -n \"\$(git status --porcelain --untracked-files=no)\" ] && [ '${FORCE:-0}' != 1 ]; then
      echo 'EC2 쪽 저장소에 커밋 안 한 수정이 있습니다. 확인 후 FORCE=1로 다시 실행하세요:' >&2; git status --short >&2; exit 1
    fi
    git fetch -q /tmp/repo.bundle '$branch'
    git checkout -q --force -B '$branch' FETCH_HEAD
  else
    git clone -q -b '$branch' /tmp/repo.bundle ~/bigdata
  fi
  rm -f /tmp/repo.bundle
  echo \"  EC2: \$(git -C ~/bigdata log --oneline -1)\""

echo "[4/6] 키트"
if remote 'test -f ~/bigdata/kit/TPCx-IoT_Tools_v2.1.2/TPCx-IoT-master.sh'; then
  echo '  이미 있음'
else
  zip=${KIT_ZIP:-$(ls kit/*-TPCX-IOT-Tool.zip 2>/dev/null | head -1 || true)}
  if [[ -n $zip && -f $zip ]]; then
    echo "  업로드: $zip"
    scp -q "${SSH_OPTS[@]}" "$zip" "ubuntu@$IP:/tmp/kit.zip"
    remote 'mkdir -p ~/bigdata/kit && unzip -q -o /tmp/kit.zip -d ~/bigdata/kit && rm /tmp/kit.zip'
  elif [[ -f kit/TPCx-IoT_Tools_v2.1.2/TPCx-IoT-master.sh ]]; then
    echo '  업로드: kit/TPCx-IoT_Tools_v2.1.2 (압축 스트림)'
    tar -C kit -czf - TPCx-IoT_Tools_v2.1.2 | remote 'mkdir -p ~/bigdata/kit && tar -xzf - -C ~/bigdata/kit'
  else
    echo '  키트가 없습니다. TPC에서 받은 zip을 kit/에 두거나 KIT_ZIP=경로 로 지정하세요' >&2; exit 1
  fi
  remote 'test -f ~/bigdata/kit/TPCx-IoT_Tools_v2.1.2/TPCx-IoT-master.sh' || { echo '  압축 해제 후 TPCx-IoT-master.sh가 없습니다' >&2; exit 1; }
fi

echo "[5/6] .env.aws, 파일시스템 크기"
remote 'cd ~/bigdata
  if [ -f .env.aws ]; then echo "  .env.aws 유지(이미 있음)"; else sudo cat /etc/bigdata/env.aws > .env.aws; chmod 600 .env.aws; echo "  .env.aws 설치(자동 계산된 CPU 집합, 무작위 Grafana 비밀번호)"; fi
  # worker_volume_gib 등을 늘리고 apply했다면 여기서 파일시스템을 키운다(이미 같으면 아무 일도 안 함)
  for l in bd-master bd-obs bd-w1 bd-w2 bd-w3 bd-w4 bd-w5 bd-w6; do d=$(sudo blkid -L $l) && sudo resize2fs "$d" >/dev/null 2>&1 || true; done
  df -h --output=target,size,avail /srv/bigdata/master /srv/bigdata/observability /srv/bigdata/worker-root/workers/* | sed "s/^/  /"'

echo "[6/6] preflight"
remote 'cd ~/bigdata && bash scripts/aws.sh preflight'

cat <<MSG

준비 완료. 다음:
  bash infra/aws/connect.sh             # SSH 접속 (Grafana localhost:3000, Prometheus localhost:9090 터널 포함)
  # EC2에서
  tmux new -s sf
  cd ~/bigdata && bash scripts/aws.sh build && bash scripts/aws.sh up -d && bash scripts/aws.sh smoke && bash scripts/aws.sh stop
  bash scripts/aws.sh batch experiments/batches/sf-1-calibrate.list
Grafana 비밀번호: EC2의 ~/bigdata/.env.aws 의 GRAFANA_ADMIN_PASSWORD
MSG

#!/bin/bash
set -euo pipefail

POOL_CHOICE="${1:-solo}"

if ! command -v git >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1 || ! command -v sha256sum >/dev/null 2>&1; then
  apt-get update
  apt-get install -y git curl ca-certificates tar coreutils
fi

cd /root
if [ -d nember/.git ]; then
  git -C nember fetch origin
  git -C nember reset --hard origin/main
else
  rm -rf nember
  git clone https://github.com/bbwin90/nember.git nember
fi

chmod +x /root/nember/start-nemb.sh /root/nember/vast-onstart.sh
bash /root/nember/start-nemb.sh "$POOL_CHOICE"

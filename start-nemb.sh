#!/bin/bash
set -euo pipefail

POOL_CHOICE="${1:-solo}"
case "$POOL_CHOICE" in
  solo)
    POOL="pool.nember.org:6364"
    ;;
  *)
    if [[ "$POOL_CHOICE" =~ ^[A-Za-z0-9.-]+:[0-9]+$ ]]; then
      POOL="$POOL_CHOICE"
    else
      echo "Use: bash start-nemb.sh"
      echo "  or: bash start-nemb.sh solo"
      echo "  or: bash start-nemb.sh host:port"
      exit 1
    fi
    ;;
esac

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WALLET="${NEMB_WALLET:-$(tr -d '[:space:]' < "$SCRIPT_DIR/mining-address.txt")}"
WORKER="${NEMB_WORKER:-$(hostname | tr -cd 'A-Za-z0-9' | cut -c1-16)}"
PASS="${NEMB_POOL_PASS:-}"
if [ -z "$WORKER" ]; then
  WORKER="vast"
fi
if [[ ! "$WALLET" =~ ^N[1-9A-HJ-NP-Za-km-z]{33}$ ]]; then
  echo "mining-address.txt must contain one Nember address."
  exit 1
fi

MINER_VERSION="1.2.9"
MINER_DIRNAME="nember-miner-658f287-linux-x86_64-cuda12.8"
MINER_ARCHIVE="${MINER_DIRNAME}.tar.gz"
MINER_URL="https://github.com/nember-coin/nember-miner/releases/download/v${MINER_VERSION}-mainnet/${MINER_ARCHIVE}"
MINER_SHA256="7d0f3a94502c0c77a061dc2f547d2fdc92148a5f866a81ae2836bfbfc33b5f3d"
MINER_DIR="$SCRIPT_DIR/$MINER_DIRNAME"
LOG_FILE="/root/nemb-miner.log"

if ! command -v curl >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1 || ! command -v sha256sum >/dev/null 2>&1; then
  apt-get update
  apt-get install -y curl ca-certificates tar coreutils
fi

if ! command -v nvidia-smi >/dev/null 2>&1; then
  echo "No NVIDIA driver found. Start this on an NVIDIA GPU instance."
  exit 1
fi

DRIVER="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -n 1 | tr -d '[:space:]')"
DRIVER_MAJOR="${DRIVER%%.*}"
if [ -z "$DRIVER_MAJOR" ] || [ "$DRIVER_MAJOR" -lt 570 ]; then
  echo "nember-miner needs NVIDIA driver 570 or newer. This instance has ${DRIVER:-unknown}."
  exit 1
fi

FREE_MIB="$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits | head -n 1 | tr -d '[:space:]')"
if [ -n "$FREE_MIB" ] && [ "$FREE_MIB" -lt 2750 ]; then
  echo "Nember needs about 2750 MiB of free GPU memory. GPU 0 has ${FREE_MIB} MiB free."
  exit 1
fi

cd "$SCRIPT_DIR"

if [ ! -x "$MINER_DIR/nember-miner" ]; then
  curl -fL --retry 3 -o "$MINER_ARCHIVE" "$MINER_URL"
  echo "${MINER_SHA256}  ${MINER_ARCHIVE}" | sha256sum -c -
  tar -xzf "$MINER_ARCHIVE"
  chmod +x "$MINER_DIR/nember-miner"
fi

if [ ! -x "$MINER_DIR/nember-miner" ]; then
  echo "nember-miner was not found after unpacking."
  exit 1
fi

pkill -f "$SCRIPT_DIR/mine-loop.sh" >/dev/null 2>&1 || true
pkill -f "$MINER_DIR/nember-miner" >/dev/null 2>&1 || true
pkill -f SRBMiner-MULTI >/dev/null 2>&1 || true
pkill -f pearl_miner.py >/dev/null 2>&1 || true
pkill -f start-pearl.sh >/dev/null 2>&1 || true
pkill -f "rigel-.*/rigel" >/dev/null 2>&1 || true
sleep 1

LOGIN="${WALLET}.${WORKER}"
if [ -n "$PASS" ]; then
  LOGIN="${LOGIN}:${PASS}"
fi

cat > "$SCRIPT_DIR/mine-loop.sh" <<EOF
#!/bin/bash
set -u
cd "$SCRIPT_DIR"
export CUDA_DEVICE_ORDER=PCI_BUS_ID
while true; do
  echo "\$(date -u +%FT%TZ) starting Nember ${MINER_VERSION} on ${POOL}"
  if command -v stdbuf >/dev/null 2>&1; then
    stdbuf -oL -eL "$MINER_DIR/nember-miner" -U -P "stratum+tcp://${LOGIN}@${POOL}"
  else
    "$MINER_DIR/nember-miner" -U -P "stratum+tcp://${LOGIN}@${POOL}"
  fi
  code=\$?
  echo "\$(date -u +%FT%TZ) nember-miner exited with \${code}, restarting in 5 seconds"
  sleep 5
done
EOF
chmod +x "$SCRIPT_DIR/mine-loop.sh"

nohup bash "$SCRIPT_DIR/mine-loop.sh" >> "$LOG_FILE" 2>&1 &
echo "Nember started for ${WALLET}.${WORKER}"
echo "Pool: stratum+tcp://${POOL}"
echo "Miner: official nember-miner ${MINER_VERSION}"
echo "Log: ${LOG_FILE}"

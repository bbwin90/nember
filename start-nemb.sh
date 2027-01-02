#!/bin/bash
set -euo pipefail

trap 'echo "start-nemb.sh failed at line ${LINENO}." >&2' ERR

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
LOCAL_PORT="36364"
POOL_HOST="${POOL%:*}"
POOL_PORT="${POOL##*:}"

if ! command -v curl >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1 || ! command -v sha256sum >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  apt-get update
  apt-get install -y curl ca-certificates tar coreutils python3
fi

if ! command -v nvidia-smi >/dev/null 2>&1; then
  echo "No NVIDIA driver found. Start this on an NVIDIA GPU instance."
  exit 1
fi

if ! DRIVER_TEXT="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader)"; then
  echo "nvidia-smi could not read the driver version."
  exit 1
fi
DRIVER="$(printf '%s\n' "$DRIVER_TEXT" | awk 'NR == 1 { gsub(/[[:space:]]/, ""); print }')"
DRIVER_MAJOR="${DRIVER%%.*}"
if [ -z "$DRIVER_MAJOR" ] || [ "$DRIVER_MAJOR" -lt 570 ]; then
  echo "nember-miner needs NVIDIA driver 570 or newer. This instance has ${DRIVER:-unknown}."
  exit 1
fi

if ! FREE_TEXT="$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits)"; then
  echo "nvidia-smi could not read free GPU memory."
  exit 1
fi
FREE_MIB="$(printf '%s\n' "$FREE_TEXT" | awk '
  {
    gsub(/[[:space:]]/, "", $0)
    if ($0 ~ /^[0-9]+$/ && (min == "" || $0 + 0 < min)) min = $0 + 0
  }
  END { if (min != "") print min }
')"
if [ -n "$FREE_MIB" ] && [ "$FREE_MIB" -lt 2750 ]; then
  echo "Nember needs about 2750 MiB of free GPU memory. The lowest free GPU memory is ${FREE_MIB} MiB."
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

if [ ! -f "$SCRIPT_DIR/share_proxy.py" ] || [ ! -f "$SCRIPT_DIR/kawpow_final.py" ]; then
  echo "The share verifier files are missing from $SCRIPT_DIR."
  exit 1
fi

pkill -f "$SCRIPT_DIR/mine-loop.sh" >/dev/null 2>&1 || true
pkill -f "$MINER_DIR/nember-miner" >/dev/null 2>&1 || true
pkill -f "$SCRIPT_DIR/share_proxy.py" >/dev/null 2>&1 || true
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
python3 -u "$SCRIPT_DIR/share_proxy.py" "$LOCAL_PORT" "$POOL_HOST" "$POOL_PORT" &
proxy_pid=\$!
ready=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  if python3 -c "import socket; s=socket.create_connection(('127.0.0.1', int('$LOCAL_PORT')), 1); s.close()"; then
    ready=1
    break
  fi
  sleep 0.2
done
if [ "\$ready" -ne 1 ]; then
  echo "\$(date -u +%FT%TZ) share verifier did not start"
  kill "\$proxy_pid" >/dev/null 2>&1 || true
  exit 1
fi
while true; do
  if ! kill -0 "\$proxy_pid" >/dev/null 2>&1; then
    echo "\$(date -u +%FT%TZ) share verifier exited, starting it again"
    python3 -u "$SCRIPT_DIR/share_proxy.py" "$LOCAL_PORT" "$POOL_HOST" "$POOL_PORT" &
    proxy_pid=\$!
    sleep 1
  fi
  echo "\$(date -u +%FT%TZ) starting Nember ${MINER_VERSION} on ${POOL}"
  if command -v stdbuf >/dev/null 2>&1; then
    stdbuf -oL -eL "$MINER_DIR/nember-miner" -U -P "stratum+tcp://${LOGIN}@127.0.0.1:${LOCAL_PORT}"
  else
    "$MINER_DIR/nember-miner" -U -P "stratum+tcp://${LOGIN}@127.0.0.1:${LOCAL_PORT}"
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
echo "Share verifier: 127.0.0.1:${LOCAL_PORT}"
echo "Log: ${LOG_FILE}"

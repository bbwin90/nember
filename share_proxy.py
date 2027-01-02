#!/usr/bin/env python3
"""Pass Nember stratum through and verify each accepted share."""

from __future__ import annotations

import json
import queue
import socket
import sys
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import kawpow_final

KAWPOW_DIFF1 = 0xFF << 216
PRINT_LOCK = threading.Lock()
BEST_SHARE = 0.0
BEST_PERCENT = 0.0


def say(text: str) -> None:
    stamp = time.strftime("[%Y-%m-%d %H:%M:%S]")
    with PRINT_LOCK:
        sys.stdout.write(f"{stamp} {text}\n")
        sys.stdout.flush()


def fmt_diff(value: float) -> str:
    if value >= 1000:
        return f"{value:,.0f}"
    return f"{value:.4f}".rstrip("0").rstrip(".")


def fmt_percent(share: float, block: float) -> str:
    if block <= 0 or share <= 0:
        return "unknown"
    pct = 100.0 * share / block
    if pct >= 0.01:
        return f"{pct:.4f}%"
    return f"{pct:.6f}%"


def bits_target(bits_hex: str) -> int:
    bits = int(bits_hex, 16)
    exponent = bits >> 24
    mantissa = bits & 0xFFFFFF
    if mantissa == 0 or exponent <= 3:
        return 0
    return mantissa << (8 * (exponent - 3))


def hex_bytes(text: str) -> bytes:
    text = text.strip()
    if text.startswith(("0x", "0X")):
        text = text[2:]
    return bytes.fromhex(text)


class Session:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.target = 0
        self.jobs: dict[str, dict] = {}
        self.pending: dict[object, dict] = {}
        self.shares: queue.Queue = queue.Queue()

    def reset(self) -> None:
        with self.lock:
            self.target = 0
            self.jobs.clear()
            self.pending.clear()

    def on_pool(self, msg: dict) -> None:
        method = msg.get("method")
        if method == "mining.set_target":
            with self.lock:
                self.target = int(str(msg["params"][0]).replace("0x", ""), 16)
            return
        if method == "mining.notify":
            self._remember_job(msg.get("params") or [])
            return
        if "result" in msg and msg.get("id") is not None:
            self._finish_submit(msg)

    def on_miner(self, msg: dict) -> None:
        if msg.get("method") != "mining.submit":
            return
        params = msg.get("params") or []
        with self.lock:
            job_id = str(params[1]) if len(params) > 1 else ""
            job = dict(self.jobs.get(job_id) or {})
            job["target"] = job.get("target") or self.target
            job["params"] = list(params)
            self.pending[msg.get("id")] = job

    def _remember_job(self, params: list) -> None:
        if len(params) < 4:
            return
        job = {
            "id": str(params[0]),
            "header": hex_bytes(str(params[1])),
            "target": int(str(params[3]).replace("0x", ""), 16),
            "params": list(params),
        }
        if len(params) > 6:
            job["bits"] = str(params[6])
        with self.lock:
            self.jobs[job["id"]] = job
            if job["target"]:
                self.target = job["target"]

    def _finish_submit(self, msg: dict) -> None:
        with self.lock:
            job = self.pending.pop(msg.get("id"), None)
        if not job:
            return
        result = msg.get("result")
        accepted = result is True or (isinstance(result, list) and result and result[0] is True)
        if accepted:
            self.shares.put(job)


def measure(job: dict) -> tuple[float, float]:
    params = job.get("params") or []
    if len(params) < 5:
        raise RuntimeError("submit did not include the header and mix hash")
    nonce = int(str(params[2]).replace("0x", ""), 16)
    header = job.get("header") or b""
    submitted = hex_bytes(str(params[3]))
    if len(submitted) == 32:
        header = submitted
    mix = hex_bytes(str(params[4]))
    pool_target = int(job.get("target") or 0)
    digest = kawpow_final.final_hash(header, mix, nonce, kawpow_final.EMBERPOW)
    hash_value = int.from_bytes(digest, "big")
    if pool_target and hash_value > pool_target and len(header) == 32 and len(mix) == 32:
        swapped = kawpow_final.final_hash(mix, header, nonce, kawpow_final.EMBERPOW)
        swapped_value = int.from_bytes(swapped, "big")
        if swapped_value <= pool_target:
            hash_value = swapped_value
    if hash_value <= 0:
        raise RuntimeError("share hash was empty")
    if pool_target and hash_value > pool_target:
        raise RuntimeError("share hash did not match the pool target")
    bits = job.get("bits") or ""
    block_target = bits_target(bits) if bits else 0
    share_diff = KAWPOW_DIFF1 / hash_value
    block_diff = KAWPOW_DIFF1 / block_target if block_target else 0.0
    return share_diff, block_diff


def print_share(share_diff: float, block_diff: float) -> None:
    global BEST_SHARE, BEST_PERCENT
    shown = share_diff * (1 << 32)
    percent = (100.0 * share_diff / block_diff) if block_diff > 0 else 0.0
    line = (
        f"Share difficulty: {fmt_diff(shown)}"
        f"    {fmt_percent(share_diff, block_diff)} of block difficulty"
    )
    if block_diff > 0 and share_diff >= block_diff:
        line += "    BLOCK MAYBE"
    elif block_diff > 0 and share_diff >= block_diff * 0.10:
        line += "    ALMOST"
    say(line)
    if shown > BEST_SHARE:
        BEST_SHARE = shown
        BEST_PERCENT = percent
    say(
        f"Highest share: {fmt_diff(BEST_SHARE)}"
        f"    {BEST_PERCENT:.4f}% of block difficulty"
    )


def hash_worker(session: Session, stop: threading.Event) -> None:
    while not stop.is_set():
        try:
            job = session.shares.get(timeout=0.2)
        except queue.Empty:
            continue
        try:
            share_diff, block_diff = measure(job)
            print_share(share_diff, block_diff)
        except Exception as exc:
            say(f"Share verification failed ({exc})")


def close_socket(sock: socket.socket | None) -> None:
    if sock is None:
        return
    try:
        sock.close()
    except OSError:
        pass


def pump(
    src: socket.socket,
    dst: socket.socket,
    on_line,
    stop: threading.Event,
    closed: threading.Event,
) -> None:
    buf = b""
    src.settimeout(0.5)
    try:
        while not stop.is_set() and not closed.is_set():
            try:
                chunk = src.recv(65536)
            except socket.timeout:
                continue
            except OSError:
                break
            if not chunk:
                break
            try:
                dst.sendall(chunk)
            except OSError:
                break
            buf += chunk
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                if not line.strip():
                    continue
                try:
                    on_line(json.loads(line.decode("utf-8")))
                except Exception:
                    pass
    finally:
        closed.set()


def serve(server: socket.socket, host: str, port: int, session: Session, stop: threading.Event) -> None:
    server.settimeout(0.5)
    try:
        while not stop.is_set():
            miner = None
            pool = None
            try:
                miner, _addr = server.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                pool = socket.create_connection((host, port), timeout=20)
            except OSError as exc:
                say(f"Pool connection failed ({exc})")
                close_socket(miner)
                continue
            session.reset()
            closed = threading.Event()
            threads = [
                threading.Thread(target=pump, args=(miner, pool, session.on_miner, stop, closed), daemon=True),
                threading.Thread(target=pump, args=(pool, miner, session.on_pool, stop, closed), daemon=True),
            ]
            for thread in threads:
                thread.start()
            while not stop.is_set() and not closed.is_set():
                time.sleep(0.2)
            closed.set()
            close_socket(miner)
            close_socket(pool)
            for thread in threads:
                thread.join(timeout=1)
    finally:
        close_socket(server)


def main() -> int:
    if len(sys.argv) != 4:
        print("Use: share_proxy.py listen-port pool-host pool-port")
        return 2
    listen_port = int(sys.argv[1])
    host = sys.argv[2]
    port = int(sys.argv[3])
    session = Session()
    stop = threading.Event()
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("127.0.0.1", listen_port))
    server.listen(1)
    say(f"Share verifier listening on 127.0.0.1:{listen_port} for {host}:{port}")
    worker = threading.Thread(target=hash_worker, args=(session, stop), daemon=True)
    worker.start()
    try:
        serve(server, host, port, session, stop)
    except KeyboardInterrupt:
        stop.set()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

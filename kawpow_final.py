"""KawPow and EmberPow final hash from header, nonce, and mix hash."""

from __future__ import annotations

import struct

KAWPOW = tuple(ord(c) for c in "rAVENCOINKAWPOW")
EMBERPOW = tuple(ord(c) for c in "NEMBER-EMBERPOW")

_MASK = 0xFFFFFFFF
_ROUND_CONSTANTS = (
    0x00000001, 0x00008082, 0x0000808A, 0x80008000, 0x0000808B, 0x80000001,
    0x80008081, 0x00008009, 0x0000008A, 0x00000088, 0x80008009, 0x8000000A,
    0x8000808B, 0x0000008B, 0x00008089, 0x00008003, 0x00008002, 0x00000080,
    0x0000800A, 0x8000000A, 0x80008081, 0x00008080,
)
_RHO = tuple(r % 32 for r in (
    0, 1, 62, 28, 27,
    36, 44, 6, 55, 20,
    3, 10, 43, 25, 39,
    41, 45, 15, 21, 8,
    18, 2, 61, 56, 14,
))


def _rol(value: int, shift: int) -> int:
    shift %= 32
    if not shift:
        return value
    return ((value << shift) | (value >> (32 - shift))) & _MASK


def keccak_f800(state: list[int]) -> list[int]:
    lanes = list(state)
    for rc in _ROUND_CONSTANTS:
        columns = [lanes[x] ^ lanes[x + 5] ^ lanes[x + 10] ^ lanes[x + 15] ^ lanes[x + 20] for x in range(5)]
        delta = [columns[(x - 1) % 5] ^ _rol(columns[(x + 1) % 5], 1) for x in range(5)]
        lanes = [lanes[i] ^ delta[i % 5] for i in range(25)]
        mixed = [0] * 25
        for x in range(5):
            for y in range(5):
                mixed[y + 5 * ((2 * x + 3 * y) % 5)] = _rol(lanes[x + 5 * y], _RHO[x + 5 * y])
        lanes = [
            mixed[i] ^ ((~mixed[(i % 5 + 1) % 5 + 5 * (i // 5)]) & mixed[(i % 5 + 2) % 5 + 5 * (i // 5)]) & _MASK
            for i in range(25)
        ]
        lanes[0] ^= rc
    return lanes


def final_hash(header_hash: bytes, mix_hash: bytes, nonce: int, constant: tuple[int, ...] = KAWPOW) -> bytes:
    if len(header_hash) != 32 or len(mix_hash) != 32:
        raise ValueError("header hash and mix hash must be 32 bytes")
    state = list(struct.unpack("<8I", header_hash))
    state += [nonce & _MASK, nonce >> 32]
    state += list(constant)
    seed_state = keccak_f800(state)[:8]
    state = seed_state + list(struct.unpack("<8I", mix_hash)) + list(constant[:9])
    out = keccak_f800(state)[:8]
    return struct.pack("<8I", *out)

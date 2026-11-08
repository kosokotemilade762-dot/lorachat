#!/usr/bin/env python3
"""Generates protocol/vectors.json, the golden vectors for LoRaChat protocol v1.

This file is a small, independent reference implementation of protocol/PROTOCOL.md.
The C++ (mesh_core) and Dart (app) codecs must both agree with it.

Usage:  python3 tools/gen_vectors.py            # rewrite protocol/vectors.json
        python3 tools/gen_vectors.py --check    # exit 1 if the file is out of date (CI)
"""
import hashlib
import json
import sys
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "protocol" / "vectors.json"

FRAME_OVERHEAD = 13
MAX_FRAME = 200
MAX_PAYLOAD = MAX_FRAME - FRAME_OVERHEAD  # 187
BROADCAST = 0xFFFF
TYPES = {"ANNOUNCE": 1, "ROOM_MSG": 2, "DM": 3, "DM_ACK": 4, "PING": 5}


def det_bytes(label: str, n: int) -> bytes:
    """Deterministic pseudo-random bytes so the vectors never change between runs."""
    out = b""
    counter = 0
    while len(out) < n:
        out += hashlib.sha256(f"{label}:{counter}".encode()).digest()
        counter += 1
    return out[:n]


def crc16(data: bytes) -> int:
    crc = 0xFFFF
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) if crc & 0x8000 else (crc << 1)
            crc &= 0xFFFF
    return crc


def frame_raw(ver, type_, ttl, flags, src, dst, msg_id, payload: bytes, len_override=None, crc_xor=0):
    """Builds frame bytes without validation (so invalid vectors can be made too)."""
    ln = len(payload) if len_override is None else len_override
    head = bytes([(ver << 4) | type_, (ttl << 4) | flags]) + src.to_bytes(2, "big") + \
        dst.to_bytes(2, "big") + msg_id.to_bytes(4, "big") + bytes([ln])
    body = head + payload
    return body + (crc16(body) ^ crc_xor).to_bytes(2, "big")


def frame(type_, ttl, src, dst, msg_id, payload: bytes, flags=0):
    assert len(payload) <= MAX_PAYLOAD and ttl <= 7 and type_ <= 15 and flags <= 15
    return frame_raw(1, type_, ttl, flags, src, dst, msg_id, payload)


def frame_fields(type_, ttl, src, dst, msg_id, payload: bytes, flags=0):
    return {"ver": 1, "type": type_, "ttl": ttl, "flags": flags, "src": src, "dst": dst,
            "msg_id": msg_id, "payload_hex": payload.hex()}


def valid_frame(name, type_, ttl, src, dst, msg_id, payload, flags=0):
    return {"name": name, "hex": frame(type_, ttl, src, dst, msg_id, payload, flags).hex(),
            "fields": frame_fields(type_, ttl, src, dst, msg_id, payload, flags)}


# ---------------------------------------------------------------- payloads

PUBKEY_A = det_bytes("pubkey-alice", 32)
PUBKEY_B = det_bytes("pubkey-bob", 32)


def user_id(pubkey: bytes) -> int:
    return int.from_bytes(hashlib.sha256(pubkey).digest()[:4], "big")


def announce(pubkey: bytes, nickname: str) -> bytes:
    nick = nickname.encode("utf-8")
    assert 32 == len(pubkey) and 1 <= len(nick) <= 16
    return pubkey + nick


def room_msg(room_tag: int, nonce: bytes, ct: bytes) -> bytes:
    assert len(nonce) == 12 and len(ct) >= 16
    return room_tag.to_bytes(2, "big") + nonce + ct


def dm(to_user: int, nonce: bytes, ct: bytes) -> bytes:
    assert len(nonce) == 12 and len(ct) >= 16
    return to_user.to_bytes(4, "big") + nonce + ct


def dm_ack(to_user: int, acked: int, mac: bytes) -> bytes:
    assert len(mac) == 8
    return to_user.to_bytes(4, "big") + acked.to_bytes(4, "big") + mac


def inner(sender: int, sent_at: int, text: str) -> bytes:
    t = text.encode("utf-8")
    assert len(t) <= 140
    return sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + t


def payload_vectors():
    uid_a, uid_b = user_id(PUBKEY_A), user_id(PUBKEY_B)
    nonce = det_bytes("nonce-1", 12)
    ct = det_bytes("ciphertext-1", 40)
    mac = det_bytes("ack-mac-1", 8)
    valid = [
        {"name": "announce ascii nickname", "frame_type": "ANNOUNCE",
         "hex": announce(PUBKEY_A, "alice").hex(),
         "fields": {"public_key_hex": PUBKEY_A.hex(), "nickname": "alice"}},
        {"name": "announce 16-byte utf8 nickname", "frame_type": "ANNOUNCE",
         "hex": announce(PUBKEY_B, "Zoë🎸rocks!!!").hex(),
         "fields": {"public_key_hex": PUBKEY_B.hex(), "nickname": "Zoë🎸rocks!!!"}},
        {"name": "room msg minimal (empty ciphertext body)", "frame_type": "ROOM_MSG",
         "hex": room_msg(0xBEEF, nonce, ct[:16]).hex(),
         "fields": {"room_tag": 0xBEEF, "nonce_hex": nonce.hex(), "ciphertext_hex": ct[:16].hex()}},
        {"name": "room msg", "frame_type": "ROOM_MSG",
         "hex": room_msg(0x0102, nonce, ct).hex(),
         "fields": {"room_tag": 0x0102, "nonce_hex": nonce.hex(), "ciphertext_hex": ct.hex()}},
        {"name": "dm", "frame_type": "DM",
         "hex": dm(uid_b, nonce, ct).hex(),
         "fields": {"to_user": uid_b, "nonce_hex": nonce.hex(), "ciphertext_hex": ct.hex()}},
        {"name": "dm ack", "frame_type": "DM_ACK",
         "hex": dm_ack(uid_a, 0xDEADBEEF, mac).hex(),
         "fields": {"to_user": uid_a, "acked_msg_id": 0xDEADBEEF, "mac_hex": mac.hex()}},
        {"name": "ping request", "frame_type": "PING", "hex": "", "fields": {"reply_to": None}},
        {"name": "ping reply", "frame_type": "PING", "hex": "12345678",
         "fields": {"reply_to": 0x12345678}},
        {"name": "inner plaintext", "frame_type": "INNER",
         "hex": inner(uid_a, 1762560000, "see you at the front stage").hex(),
         "fields": {"sender": uid_a, "sent_at": 1762560000, "text": "see you at the front stage"}},
        {"name": "inner plaintext empty text", "frame_type": "INNER",
         "hex": inner(uid_b, 0, "").hex(), "fields": {"sender": uid_b, "sent_at": 0, "text": ""}},
        {"name": "inner plaintext 140 bytes", "frame_type": "INNER",
         "hex": inner(uid_b, 4294967295, "x" * 140).hex(),
         "fields": {"sender": uid_b, "sent_at": 4294967295, "text": "x" * 140}},
    ]
    invalid = [
        {"name": "announce no nickname", "frame_type": "ANNOUNCE", "hex": PUBKEY_A.hex()},
        {"name": "announce nickname 17 bytes", "frame_type": "ANNOUNCE",
         "hex": (PUBKEY_A + b"a" * 17).hex()},
        {"name": "announce bad utf8", "frame_type": "ANNOUNCE", "hex": (PUBKEY_A + b"\xff\xfe").hex()},
        {"name": "announce short key", "frame_type": "ANNOUNCE", "hex": PUBKEY_A[:20].hex()},
        {"name": "room msg 29 bytes", "frame_type": "ROOM_MSG",
         "hex": room_msg(1, nonce, ct[:16]).hex()[:-2]},
        {"name": "dm 31 bytes", "frame_type": "DM", "hex": dm(1, nonce, ct[:16]).hex()[:-2]},
        {"name": "dm ack 15 bytes", "frame_type": "DM_ACK", "hex": dm_ack(1, 2, mac).hex()[:-2]},
        {"name": "dm ack 17 bytes", "frame_type": "DM_ACK", "hex": dm_ack(1, 2, mac).hex() + "00"},
        {"name": "ping 3 bytes", "frame_type": "PING", "hex": "010203"},
        {"name": "inner 7 bytes", "frame_type": "INNER", "hex": "00000001000000"},
        {"name": "inner text 141 bytes", "frame_type": "INNER",
         "hex": (bytes(8) + b"x" * 141).hex()},
        {"name": "inner bad utf8", "frame_type": "INNER", "hex": (bytes(8) + b"\xc3").hex()},
    ]
    for v in invalid:
        v["error"] = "INVALID"
    return {"valid": valid, "invalid": invalid}


# ---------------------------------------------------------------- frames

def frame_vectors():
    ann = announce(PUBKEY_A, "alice")
    big = det_bytes("max-payload", MAX_PAYLOAD)
    valid = [
        valid_frame("ping request, broadcast, empty payload", TYPES["PING"], 3, 0x1A2B, BROADCAST,
                    0x00000001, b""),
        valid_frame("announce", TYPES["ANNOUNCE"], 3, 0x1A2B, BROADCAST, 0xA1B2C3D4, ann),
        valid_frame("max payload 187 bytes (200-byte frame)", TYPES["ROOM_MSG"], 7, 0xFFFE,
                    BROADCAST, 0xFFFFFFFF, big),
        valid_frame("unicast dm, ttl 0, src 0x0000", TYPES["DM"], 0, 0x0000, 0x0C0D, 0x7F000001,
                    det_bytes("dm-payload", 48)),
        valid_frame("unknown type 9 still decodes", 9, 2, 0x1234, BROADCAST, 0x0BADF00D, b"\x01\x02"),
        valid_frame("reserved flags preserved", TYPES["PING"], 1, 0x1234, 0x5678, 0x00000002, b"",
                    flags=0x5),
    ]
    good = frame(TYPES["PING"], 3, 0x1A2B, BROADCAST, 1, b"\xAA\xBB\xCC\xDD")
    flipped = bytearray(good)
    flipped[11] ^= 0x01
    invalid = [
        {"name": "empty", "hex": "", "error": "TOO_SHORT"},
        {"name": "12 bytes", "hex": good[:12].hex(), "error": "TOO_SHORT"},
        {"name": "201 bytes", "hex": (frame(TYPES["ROOM_MSG"], 3, 1, BROADCAST, 1, big) + b"\x00").hex(),
         "error": "TOO_LONG"},
        {"name": "len says 5, payload is 4",
         "hex": frame_raw(1, 5, 3, 0, 0x1A2B, BROADCAST, 1, b"\xAA\xBB\xCC\xDD", len_override=5).hex(),
         "error": "LENGTH_MISMATCH"},
        {"name": "len 188 in a 200-byte frame",
         "hex": frame_raw(1, 2, 3, 0, 1, BROADCAST, 1, big, len_override=188).hex(),
         "error": "LENGTH_MISMATCH"},
        {"name": "payload bit flipped", "hex": bytes(flipped).hex(), "error": "BAD_CRC"},
        {"name": "crc bytes wrong",
         "hex": frame_raw(1, 5, 3, 0, 0x1A2B, BROADCAST, 1, b"", crc_xor=0x0001).hex(),
         "error": "BAD_CRC"},
        {"name": "version 2", "hex": frame_raw(2, 5, 3, 0, 0x1A2B, BROADCAST, 1, b"").hex(),
         "error": "BAD_VERSION"},
        {"name": "version 0", "hex": frame_raw(0, 5, 3, 0, 0x1A2B, BROADCAST, 1, b"").hex(),
         "error": "BAD_VERSION"},
        {"name": "ttl 8", "hex": frame_raw(1, 5, 8, 0, 0x1A2B, BROADCAST, 1, b"").hex(),
         "error": "BAD_TTL"},
        {"name": "bad crc is reported before bad version",
         "hex": frame_raw(2, 5, 3, 0, 0x1A2B, BROADCAST, 1, b"", crc_xor=0xFFFF).hex(),
         "error": "BAD_CRC"},
        {"name": "bad version is reported before bad ttl",
         "hex": frame_raw(3, 5, 15, 0, 0x1A2B, BROADCAST, 1, b"").hex(),
         "error": "BAD_VERSION"},
    ]
    return {"valid": valid, "invalid": invalid}


# ---------------------------------------------------------------- BLE

def ble_valid(name, raw: bytes, msg: dict):
    return {"name": name, "hex": raw.hex(), "msg": msg}


def ble_vectors():
    ann_frame = frame(TYPES["ANNOUNCE"], 2, 0x1A2B, BROADCAST, 0xA1B2C3D4, announce(PUBKEY_A, "alice"))
    room_frame = frame(TYPES["ROOM_MSG"], 2, 0x0C0D, BROADCAST, 0x01020304,
                       room_msg(0xBEEF, det_bytes("nonce-1", 12), det_bytes("ct", 30)))
    max_frame = frame(TYPES["ROOM_MSG"], 7, 1, BROADCAST, 1, det_bytes("max-payload", MAX_PAYLOAD))
    send_payload = det_bytes("send-payload", 60)
    max_payload = det_bytes("max-payload", MAX_PAYLOAD)

    def i8(v):
        return (v & 0xFF).to_bytes(1, "big")

    valid = [
        ble_valid("SEND room msg", bytes([0x01, 2]) + (0xFFFF).to_bytes(2, "big") + bytes([3]) +
                  (0x11223344).to_bytes(4, "big") + send_payload,
                  {"kind": "SEND", "type": 2, "dst": 0xFFFF, "ttl": 3, "msg_id": 0x11223344,
                   "payload_hex": send_payload.hex()}),
        ble_valid("SEND empty payload (ping)", bytes([0x01, 5, 0x0C, 0x0D, 1]) + bytes(4),
                  {"kind": "SEND", "type": 5, "dst": 0x0C0D, "ttl": 1, "msg_id": 0,
                   "payload_hex": ""}),
        ble_valid("SEND max payload", bytes([0x01, 2, 0xFF, 0xFF, 7, 0, 0, 0, 9]) + max_payload,
                  {"kind": "SEND", "type": 2, "dst": 0xFFFF, "ttl": 7, "msg_id": 9,
                   "payload_hex": max_payload.hex()}),
        ble_valid("GET_INFO", b"\x02", {"kind": "GET_INFO"}),
        ble_valid("GET_PEERS", b"\x03", {"kind": "GET_PEERS"}),
        ble_valid("SET_TTL 1", b"\x04\x01", {"kind": "SET_TTL", "ttl": 1}),
        ble_valid("SET_TTL 7", b"\x04\x07", {"kind": "SET_TTL", "ttl": 7}),
        ble_valid("RECV room msg at -97 dBm", b"\x81" + i8(-97) + room_frame,
                  {"kind": "RECV", "rssi": -97, "frame_hex": room_frame.hex()}),
        ble_valid("RECV max frame at -128 dBm", b"\x81" + i8(-128) + max_frame,
                  {"kind": "RECV", "rssi": -128, "frame_hex": max_frame.hex()}),
        ble_valid("TX_DONE sent", b"\x82" + (0x11223344).to_bytes(4, "big") + b"\x00",
                  {"kind": "TX_DONE", "msg_id": 0x11223344, "status": 0}),
        ble_valid("TX_DONE queue full", b"\x82" + (7).to_bytes(4, "big") + b"\x01",
                  {"kind": "TX_DONE", "msg_id": 7, "status": 1}),
        ble_valid("TX_DONE reserved status 9", b"\x82" + (7).to_bytes(4, "big") + b"\x09",
                  {"kind": "TX_DONE", "msg_id": 7, "status": 9}),
        ble_valid("NODE_INFO with battery", b"\x83" + (0x1A2B).to_bytes(2, "big") + bytes([1, 3, 2]) +
                  (3987).to_bytes(2, "big") + b"0.2.0",
                  {"kind": "NODE_INFO", "node_id": 0x1A2B, "proto_ver": 1, "default_ttl": 3,
                   "queue_depth": 2, "battery_mv": 3987, "fw_version": "0.2.0"}),
        ble_valid("NODE_INFO battery unknown, empty version",
                  b"\x83" + (0xFFFE).to_bytes(2, "big") + bytes([1, 7, 0]) + bytes(2),
                  {"kind": "NODE_INFO", "node_id": 0xFFFE, "proto_ver": 1, "default_ttl": 7,
                   "queue_depth": 0, "battery_mv": 0, "fw_version": ""}),
        ble_valid("NODE_INFO 16-char version", b"\x83" + bytes([0, 1, 1, 3, 0, 0, 0]) +
                  b"1.0.0-rc.1+abcde",
                  {"kind": "NODE_INFO", "node_id": 1, "proto_ver": 1, "default_ttl": 3,
                   "queue_depth": 0, "battery_mv": 0, "fw_version": "1.0.0-rc.1+abcde"}),
        ble_valid("PEER announce", b"\x84" + i8(-71) + (125).to_bytes(2, "big") + ann_frame,
                  {"kind": "PEER", "rssi": -71, "age_s": 125, "frame_hex": ann_frame.hex()}),
    ]

    def bad(name, raw, err):
        return {"name": name, "hex": raw.hex(), "error": err}

    invalid = [
        bad("empty", b"", "EMPTY"),
        bad("kind 0x00", b"\x00", "UNKNOWN_KIND"),
        bad("kind 0x7F", b"\x7f", "UNKNOWN_KIND"),
        bad("kind 0x85", b"\x85\x00", "UNKNOWN_KIND"),
        bad("SEND body 7 bytes", bytes([0x01, 2, 0xFF, 0xFF, 3, 0, 0, 0]), "BAD_LENGTH"),
        bad("SEND payload 188 bytes", bytes([0x01, 2, 0xFF, 0xFF, 3, 0, 0, 0, 1]) + bytes(188),
            "BAD_LENGTH"),
        bad("SEND type 16", bytes([0x01, 16, 0xFF, 0xFF, 3, 0, 0, 0, 1]), "BAD_FIELD"),
        bad("SEND ttl 8", bytes([0x01, 2, 0xFF, 0xFF, 8, 0, 0, 0, 1]), "BAD_FIELD"),
        bad("GET_INFO with body", b"\x02\x00", "BAD_LENGTH"),
        bad("GET_PEERS with body", b"\x03\x00", "BAD_LENGTH"),
        bad("SET_TTL empty", b"\x04", "BAD_LENGTH"),
        bad("SET_TTL two bytes", b"\x04\x03\x03", "BAD_LENGTH"),
        bad("SET_TTL 0", b"\x04\x00", "BAD_FIELD"),
        bad("SET_TTL 8", b"\x04\x08", "BAD_FIELD"),
        bad("RECV frame 12 bytes", b"\x81\xa0" + bytes(12), "BAD_LENGTH"),
        bad("RECV frame 201 bytes", b"\x81\xa0" + bytes(201), "BAD_LENGTH"),
        bad("TX_DONE 4 bytes", b"\x82" + bytes(4), "BAD_LENGTH"),
        bad("TX_DONE 6 bytes", b"\x82" + bytes(6), "BAD_LENGTH"),
        bad("NODE_INFO 6 bytes", b"\x83" + bytes(6), "BAD_LENGTH"),
        bad("NODE_INFO version 17 chars", b"\x83" + bytes(7) + b"a" * 17, "BAD_LENGTH"),
        bad("NODE_INFO version non-printable", b"\x83" + bytes(7) + b"1.0\x7f", "BAD_FIELD"),
        bad("PEER frame 12 bytes", b"\x84\xa0\x00\x01" + bytes(12), "BAD_LENGTH"),
        bad("PEER frame 201 bytes", b"\x84\xa0\x00\x01" + bytes(201), "BAD_LENGTH"),
    ]
    return {"valid": valid, "invalid": invalid}


def build():
    return {
        "_comment": "GENERATED by tools/gen_vectors.py — do not edit by hand. Spec: protocol/PROTOCOL.md",
        "protocol_version": 1,
        "crc16": [
            {"name": "check value", "input_hex": b"123456789".hex(), "crc": 0x29B1},
            {"name": "empty", "input_hex": "", "crc": 0xFFFF},
            {"name": "single zero", "input_hex": "00", "crc": crc16(b"\x00")},
            {"name": "frame header", "input_hex": "15301a2bffff0000000100",
             "crc": crc16(bytes.fromhex("15301a2bffff0000000100"))},
        ],
        "frames": frame_vectors(),
        "ble": ble_vectors(),
        "payloads": payload_vectors(),
    }


def main():
    text = json.dumps(build(), indent=2, ensure_ascii=False) + "\n"
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text(encoding="utf-8") != text:
            print("protocol/vectors.json is out of date: run python3 tools/gen_vectors.py")
            return 1
        print("protocol/vectors.json is up to date")
        return 0
    OUT.write_text(text, encoding="utf-8")
    print(f"wrote {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

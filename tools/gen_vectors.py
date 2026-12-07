#!/usr/bin/env python3
"""Generates protocol/vectors.json, the golden vectors for LoRaChat protocol v1.

This file is a small, independent reference implementation of protocol/PROTOCOL.md.
The C++ (mesh_core) and Dart (app) codecs must both agree with it.

Needs: pip install cryptography argon2-cffi   (crypto vectors only)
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


KIND_REPLY, KIND_REACTION, KIND_LOCATION, KIND_SOS = 0xF8, 0xF9, 0xFA, 0xFB
POS_UNKNOWN = 0x7FFFFFFF


def e7(deg: float) -> int:
    return int(round(deg * 1e7))


def i32(v: int) -> bytes:
    return v.to_bytes(4, "big", signed=True)


def inner_location(sender, sent_at, lat_e7, lon_e7, acc, mode, minutes) -> bytes:
    return (sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + bytes([KIND_LOCATION])
            + i32(lat_e7) + i32(lon_e7) + bytes([acc, mode, minutes]))


def inner_sos(sender, sent_at, lat_e7, lon_e7, acc, state, note: str) -> bytes:
    n = note.encode("utf-8")
    assert len(n) <= 100
    return (sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + bytes([KIND_SOS])
            + i32(lat_e7) + i32(lon_e7) + bytes([acc, state]) + n)


def inner_reply(sender: int, sent_at: int, ref: int, text: str) -> bytes:
    t = text.encode("utf-8")
    assert len(t) <= 140
    return (sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + bytes([KIND_REPLY])
            + ref.to_bytes(4, "big") + t)


def inner_reaction(sender: int, sent_at: int, ref: int, reaction: int) -> bytes:
    assert 0 <= reaction <= 6
    return (sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + bytes([KIND_REACTION])
            + ref.to_bytes(4, "big") + bytes([reaction]))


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
        {"name": "inner reply", "frame_type": "INNER",
         "hex": inner_reply(uid_a, 1762560000, 0xCAFEF00D, "on my way").hex(),
         "fields": {"sender": uid_a, "sent_at": 1762560000, "text": "on my way",
                    "reply_to": 0xCAFEF00D}},
        {"name": "inner reply 140 bytes", "frame_type": "INNER",
         "hex": inner_reply(uid_b, 1, 1, "y" * 140).hex(),
         "fields": {"sender": uid_b, "sent_at": 1, "text": "y" * 140, "reply_to": 1}},
        {"name": "inner reaction heart", "frame_type": "INNER",
         "hex": inner_reaction(uid_a, 1762560000, 0xCAFEF00D, 1).hex(),
         "fields": {"sender": uid_a, "sent_at": 1762560000, "text": "",
                    "reacts_to": 0xCAFEF00D, "reaction": 1}},
        {"name": "inner reaction removed", "frame_type": "INNER",
         "hex": inner_reaction(uid_b, 0, 0x00000001, 0).hex(),
         "fields": {"sender": uid_b, "sent_at": 0, "text": "", "reacts_to": 1, "reaction": 0}},
        {"name": "inner location pin", "frame_type": "INNER",
         "hex": inner_location(uid_a, 1762560000, e7(51.5007292), e7(-0.1246254), 8, 0, 0).hex(),
         "fields": {"sender": uid_a, "sent_at": 1762560000, "text": "",
                    "location": {"lat_e7": e7(51.5007292), "lon_e7": e7(-0.1246254),
                                 "accuracy": 8, "mode": 0, "minutes_left": 0}}},
        {"name": "inner location live", "frame_type": "INNER",
         "hex": inner_location(uid_b, 1762560120, e7(-33.8567844), e7(151.2152967), 255, 1, 60).hex(),
         "fields": {"sender": uid_b, "sent_at": 1762560120, "text": "",
                    "location": {"lat_e7": e7(-33.8567844), "lon_e7": e7(151.2152967),
                                 "accuracy": 255, "mode": 1, "minutes_left": 60}}},
        {"name": "inner location live end, extremes", "frame_type": "INNER",
         "hex": inner_location(uid_b, 0, -900000000, 1800000000, 0, 2, 0).hex(),
         "fields": {"sender": uid_b, "sent_at": 0, "text": "",
                    "location": {"lat_e7": -900000000, "lon_e7": 1800000000,
                                 "accuracy": 0, "mode": 2, "minutes_left": 0}}},
        {"name": "inner sos with note", "frame_type": "INNER",
         "hex": inner_sos(uid_a, 1762560000, e7(40.7484405), e7(-73.9856644), 12, 1,
                          "twisted ankle by gate C").hex(),
         "fields": {"sender": uid_a, "sent_at": 1762560000, "text": "twisted ankle by gate C",
                    "sos": {"lat_e7": e7(40.7484405), "lon_e7": e7(-73.9856644),
                            "accuracy": 12, "state": 1}}},
        {"name": "inner sos position unknown", "frame_type": "INNER",
         "hex": inner_sos(uid_b, 1, POS_UNKNOWN, POS_UNKNOWN, 0, 1, "").hex(),
         "fields": {"sender": uid_b, "sent_at": 1, "text": "",
                    "sos": {"lat_e7": None, "lon_e7": None, "accuracy": 0, "state": 1}}},
        {"name": "inner sos cancelled 100-byte note", "frame_type": "INNER",
         "hex": inner_sos(uid_b, 2, 0, 0, 3, 0, "z" * 100).hex(),
         "fields": {"sender": uid_b, "sent_at": 2, "text": "z" * 100,
                    "sos": {"lat_e7": 0, "lon_e7": 0, "accuracy": 3, "state": 0}}},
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
        {"name": "inner reply missing ref", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_REPLY]) + b"\x00\x00\x01").hex()},
        {"name": "inner reply text 141 bytes", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_REPLY]) + bytes(4) + b"x" * 141).hex()},
        {"name": "inner reaction 7", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_REACTION]) + bytes(4) + b"\x07").hex()},
        {"name": "inner reaction 15 bytes", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_REACTION]) + bytes(4) + b"\x01\x00").hex()},
        {"name": "inner reserved kind 0xfc", "frame_type": "INNER",
         "hex": (bytes(8) + b"\xfc" + bytes(5)).hex()},
        {"name": "inner location 19 bytes", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_LOCATION]) + bytes(10)).hex()},
        {"name": "inner location 21 bytes", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_LOCATION]) + bytes(12)).hex()},
        {"name": "inner location lat out of range", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_LOCATION]) + i32(900000001) + i32(0) + bytes([0, 0, 0])).hex()},
        {"name": "inner location lon out of range", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_LOCATION]) + i32(0) + i32(-1800000001) + bytes([0, 0, 0])).hex()},
        {"name": "inner location mode 3", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_LOCATION]) + bytes(8) + bytes([0, 3, 0])).hex()},
        {"name": "inner location live 0 minutes", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_LOCATION]) + bytes(8) + bytes([0, 1, 0])).hex()},
        {"name": "inner location pin with minutes", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_LOCATION]) + bytes(8) + bytes([0, 0, 5])).hex()},
        {"name": "inner sos 18 bytes", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_SOS]) + bytes(9)).hex()},
        {"name": "inner sos state 2", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_SOS]) + bytes(8) + bytes([0, 2])).hex()},
        {"name": "inner sos note 101 bytes", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_SOS]) + bytes(8) + bytes([0, 1]) + b"z" * 101).hex()},
        {"name": "inner sos bad utf8 note", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_SOS]) + bytes(8) + bytes([0, 1]) + b"\xc3").hex()},
        {"name": "inner sos half-unknown position", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_SOS]) + i32(POS_UNKNOWN) + i32(0) + bytes([0, 1])).hex()},
        {"name": "inner sos lat out of range", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_SOS]) + i32(-900000001) + i32(0) + bytes([0, 1])).hex()},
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


def set_name(title, owner, name):
    nb = name.encode("utf-8")
    assert len(nb) <= 20, (name, len(nb))
    return ble_valid(title, b"\x05" + owner.to_bytes(4, "big") + nb,
                     {"kind": "SET_NAME", "owner": owner, "name": name})


def node_name(title, status, owner, name):
    nb = name.encode("utf-8")
    assert len(nb) <= 20, (name, len(nb))
    return ble_valid(title, b"\x85" + bytes([status]) + owner.to_bytes(4, "big") + nb,
                     {"kind": "NODE_NAME", "status": status, "owner": owner, "name": name})


def set_passkey(title, owner, passkey):
    return ble_valid(title, b"\x07" + owner.to_bytes(4, "big") + passkey.to_bytes(4, "big"),
                     {"kind": "SET_PASSKEY", "owner": owner, "passkey": passkey})


def node_security(title, status, on, stored):
    return ble_valid(title, bytes([0x87, status, on, stored]),
                     {"kind": "NODE_SECURITY", "status": status, "passkey_on": on,
                      "stored": stored})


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
        # Board name (PROTOCOL.md §4.4)
        set_name("SET_NAME", 0x1A2B3C4D, "Temi's board"),
        set_name("SET_NAME empty (clear)", 0xFFFFFFFF, ""),
        set_name("SET_NAME 20 bytes UTF-8", 0x00000001, "Zoë 🎶 board 1234"),
        node_name("NODE_NAME ok", 0, 0x1A2B3C4D, "Temi's board"),
        node_name("NODE_NAME unnamed", 0, 0, ""),
        node_name("NODE_NAME not owner", 1, 0x1A2B3C4D, "Temi's board"),
        node_name("NODE_NAME reserved status 7", 7, 0x00000002, "x"),
        # Store-and-forward (§4.5) and passkey (§4.6)
        ble_valid("GET_STORED", b"\x06", {"kind": "GET_STORED"}),
        ble_valid("STORED room msg heard 600 s ago", b"\x86" + i8(-88) + (600).to_bytes(2, "big") + room_frame,
                  {"kind": "STORED", "rssi": -88, "age_s": 600, "frame_hex": room_frame.hex()}),
        ble_valid("STORED age saturated", b"\x86" + i8(-120) + (65535).to_bytes(2, "big") + max_frame,
                  {"kind": "STORED", "rssi": -120, "age_s": 65535, "frame_hex": max_frame.hex()}),
        set_passkey("SET_PASSKEY 123456", 0x1A2B3C4D, 123456),
        set_passkey("SET_PASSKEY 000000", 0x00000001, 0),
        set_passkey("SET_PASSKEY off", 0xFFFFFFFF, 0xFFFFFFFF),
        node_security("NODE_SECURITY locked, 3 stored", 0, 1, 3),
        node_security("NODE_SECURITY open, none stored", 0, 0, 0),
        node_security("NODE_SECURITY not owner", 1, 0, 255),
    ]

    def bad(name, raw, err):
        return {"name": name, "hex": raw.hex(), "error": err}

    invalid = [
        bad("empty", b"", "EMPTY"),
        bad("kind 0x00", b"\x00", "UNKNOWN_KIND"),
        bad("kind 0x7F", b"\x7f", "UNKNOWN_KIND"),
        bad("kind 0x08", b"\x08", "UNKNOWN_KIND"),
        bad("kind 0x88", b"\x88\x00", "UNKNOWN_KIND"),
        bad("GET_STORED with body", b"\x06\x00", "BAD_LENGTH"),
        bad("STORED frame 12 bytes", b"\x86\xa0\x00\x01" + bytes(12), "BAD_LENGTH"),
        bad("STORED frame 201 bytes", b"\x86\xa0\x00\x01" + bytes(201), "BAD_LENGTH"),
        bad("SET_PASSKEY 7 bytes", b"\x07" + bytes(7), "BAD_LENGTH"),
        bad("SET_PASSKEY 9 bytes", b"\x07" + bytes(9), "BAD_LENGTH"),
        bad("SET_PASSKEY owner 0", b"\x07" + bytes(4) + (1234).to_bytes(4, "big"), "BAD_FIELD"),
        bad("SET_PASSKEY 1000000", b"\x07" + (1).to_bytes(4, "big") + (1000000).to_bytes(4, "big"),
            "BAD_FIELD"),
        bad("NODE_SECURITY 2 bytes", b"\x87\x00\x01", "BAD_LENGTH"),
        bad("NODE_SECURITY passkey_on 2", b"\x87\x00\x02\x00", "BAD_FIELD"),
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
        bad("SET_NAME 3 bytes", b"\x05" + bytes([0, 0, 1]), "BAD_LENGTH"),
        bad("SET_NAME name 21 bytes", b"\x05" + (1).to_bytes(4, "big") + b"a" * 21, "BAD_LENGTH"),
        bad("SET_NAME owner 0", b"\x05" + bytes(4) + b"Temi", "BAD_FIELD"),
        bad("SET_NAME control char", b"\x05" + (1).to_bytes(4, "big") + b"Te\nmi", "BAD_FIELD"),
        bad("SET_NAME DEL char", b"\x05" + (1).to_bytes(4, "big") + b"Temi\x7f", "BAD_FIELD"),
        bad("NODE_NAME 4 bytes", b"\x85" + bytes(4), "BAD_LENGTH"),
        bad("NODE_NAME name 21 bytes", b"\x85\x00" + (1).to_bytes(4, "big") + b"a" * 21,
            "BAD_LENGTH"),
        bad("NODE_NAME control char", b"\x85\x00" + (1).to_bytes(4, "big") + b"\x00", "BAD_FIELD"),
        bad("PEER frame 12 bytes", b"\x84\xa0\x00\x01" + bytes(12), "BAD_LENGTH"),
        bad("PEER frame 201 bytes", b"\x84\xa0\x00\x01" + bytes(201), "BAD_LENGTH"),
    ]
    return {"valid": valid, "invalid": invalid}


# ---------------------------------------------------------------- crypto (PROTOCOL.md §5)
# Uses OpenSSL (python `cryptography`) and reference Argon2 (`argon2-cffi`), independent
# of the Dart implementation.  pip install cryptography argon2-cffi

ROOM_NAME_RE = r"^#[a-z0-9][a-z0-9_-]{0,23}$"
ARGON2 = {"memory_kib": 19456, "iterations": 2, "parallelism": 1, "length": 32}


def normalize_room(name: str):
    import re
    n = name.strip().lower()
    if not n.startswith("#"):
        n = "#" + n
    return n if re.match(ROOM_NAME_RE, n) else None


def room_key(name: str, password: str) -> bytes:
    from argon2.low_level import Type, hash_secret_raw
    salt = hashlib.sha256(b"lorachat-room-v1:" + name.encode()).digest()
    return hash_secret_raw(password.encode("utf-8"), salt, time_cost=ARGON2["iterations"],
                           memory_cost=ARGON2["memory_kib"], parallelism=ARGON2["parallelism"],
                           hash_len=ARGON2["length"], type=Type.ID, version=19)


def room_tag(key: bytes) -> int:
    return int.from_bytes(hashlib.sha256(key).digest()[:2], "big")


def x25519_pub(priv: bytes) -> bytes:
    from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
    from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
    k = X25519PrivateKey.from_private_bytes(priv)
    return k.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)


def x25519_shared(priv: bytes, pub: bytes) -> bytes:
    from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
    return X25519PrivateKey.from_private_bytes(priv).exchange(X25519PublicKey.from_public_bytes(pub))


def dm_key(shared: bytes, uid_a: int, uid_b: int) -> bytes:
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    lo, hi = sorted((uid_a, uid_b))
    info = lo.to_bytes(4, "big") + hi.to_bytes(4, "big")
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=b"lorachat-dm-v1", info=info).derive(shared)


def aead_seal(key: bytes, nonce: bytes, plaintext: bytes, ad: bytes) -> bytes:
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    return ChaCha20Poly1305(key).encrypt(nonce, plaintext, ad)


def ack_mac(key: bytes, acked: int) -> bytes:
    import hmac
    return hmac.new(key, b"ack" + acked.to_bytes(4, "big"), hashlib.sha256).digest()[:8]


def associated_data(frame_bytes: bytes) -> bytes:
    return frame_bytes[0:1] + frame_bytes[2:11]


def sealed_frame(type_, ttl, src, dst, msg_id, key, nonce, inner_pt, prefix: bytes):
    """Builds header first (len known), then encrypts with AD from that header."""
    payload_len = len(prefix) + 12 + len(inner_pt) + 16
    shell = frame(type_, ttl, src, dst, msg_id, bytes(payload_len))
    ct = aead_seal(key, nonce, inner_pt, associated_data(shell))
    return frame(type_, ttl, src, dst, msg_id, prefix + nonce + ct), ct


def crypto_vectors():
    rooms = []
    for raw_name, password in [("#mesh", ""), ("Crew", "backstage"),
                               ("  #Stage-Left_2 ", "pässwörd 🎸")]:
        name = normalize_room(raw_name)
        key = room_key(name, password)
        rooms.append({"name_input": raw_name, "name": name, "password": password,
                      "salt_hex": hashlib.sha256(b"lorachat-room-v1:" + name.encode()).hexdigest(),
                      "key_hex": key.hex(), "room_tag": room_tag(key)})
    invalid_names = ["", "#", "#-abc", "#_abc", "#has space", "#" + "a" * 25, "#ümlaut", "##x"]

    alice_priv, bob_priv = det_bytes("x25519-alice", 32), det_bytes("x25519-bob", 32)
    alice_pub, bob_pub = x25519_pub(alice_priv), x25519_pub(bob_priv)
    uid_a, uid_b = user_id(alice_pub), user_id(bob_pub)
    shared = x25519_shared(alice_priv, bob_pub)
    assert shared == x25519_shared(bob_priv, alice_pub)
    k_ab = dm_key(shared, uid_a, uid_b)
    identities = [
        {"name": n, "private_hex": pr.hex(), "public_hex": pu.hex(), "user_id": user_id(pu),
         "fingerprint_hex": hashlib.sha256(pu).hexdigest()}
        for n, pr, pu in [("alice", alice_priv, alice_pub), ("bob", bob_priv, bob_pub)]
    ]

    crew = room_key("#crew", "backstage")
    room_nonce = det_bytes("room-nonce", 12)
    room_inner = inner(uid_a, 1762560000, "meet at the left bar")
    room_frame, room_ct = sealed_frame(TYPES["ROOM_MSG"], 2, 0x2E11, BROADCAST, 0x0A0B0C0D, crew,
                                       room_nonce, room_inner, room_tag(crew).to_bytes(2, "big"))

    dm_nonce = det_bytes("dm-nonce", 12)
    dm_inner = inner(uid_a, 1762560100, "where are you? 🎤")
    dm_frame, dm_ct = sealed_frame(TYPES["DM"], 3, 0x2E11, 0x5A0C, 0x11223344, k_ab, dm_nonce,
                                   dm_inner, uid_b.to_bytes(4, "big"))

    return {
        "argon2id": ARGON2,
        "room_name_regex": ROOM_NAME_RE,
        "rooms": rooms,
        "invalid_room_names": invalid_names,
        "identities": identities,
        "dm": {"shared_hex": shared.hex(), "dm_key_hex": k_ab.hex()},
        "room_message": {"room": "#crew", "password": "backstage", "nonce_hex": room_nonce.hex(),
                         "inner_hex": room_inner.hex(), "ciphertext_hex": room_ct.hex(),
                         "frame_hex": room_frame.hex()},
        "dm_message": {"from": "alice", "to": "bob", "nonce_hex": dm_nonce.hex(),
                       "inner_hex": dm_inner.hex(), "ciphertext_hex": dm_ct.hex(),
                       "frame_hex": dm_frame.hex()},
        "dm_ack": {"acked_msg_id": 0x11223344, "mac_hex": ack_mac(k_ab, 0x11223344).hex()},
    }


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
        "crypto": crypto_vectors(),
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

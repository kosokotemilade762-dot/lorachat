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
TYPES = {"ANNOUNCE": 1, "ROOM_MSG": 2, "DM": 3, "DM_ACK": 4, "PING": 5,
         "IMG_OFFER": 6, "IMG_CHUNK": 7, "IMG_REQ": 8, "ROOM_ACK": 9, "BRIDGED": 10, "LOC_LIST": 11}

# Images (PROTOCOL.md §3.8)
IMG_MAX_BYTES = 3072
IMG_CHUNK0 = 123      # bytes of the image inside the offer
IMG_CHUNK = 168       # bytes per IMG_CHUNK frame
IMG_MAX_IDX = 18
MIME_WEBP = 1
MIME_PROFILE = 2  # a profile picture (§3.6.3)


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


def ed25519_seed(x_priv: bytes) -> bytes:
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    return HKDF(hashes.SHA256(), 32, salt=b"lorachat-sign-v1", info=b"").derive(x_priv)


def ed25519_pub(seed: bytes) -> bytes:
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
    return Ed25519PrivateKey.from_private_bytes(seed).public_key().public_bytes(
        Encoding.Raw, PublicFormat.Raw)


def ed25519_sign(seed: bytes, message: bytes) -> bytes:
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    return Ed25519PrivateKey.from_private_bytes(seed).sign(message)


def signed_announce(x_pub: bytes, seed: bytes, at: int, node: int, nickname: str) -> bytes:
    """PROTOCOL.md §3.1, signed form."""
    nick, ed = nickname.encode("utf-8"), ed25519_pub(seed)
    assert 1 <= len(nick) <= 16
    tail = at.to_bytes(4, "big") + node.to_bytes(2, "big")
    sig = ed25519_sign(seed, b"lorachat-announce-v1" + x_pub + ed + tail + nick)
    return x_pub + ed + tail + sig + nick


def signed_inner(seed: bytes, room_key_: bytes, plain: bytes) -> bytes:
    """PROTOCOL.md §3.6.4: an inner plaintext with its signature put in."""
    sig = ed25519_sign(seed, b"lorachat-sos-v1" + hashlib.sha256(room_key_).digest() + plain)
    return plain[:8] + bytes([0xFE]) + sig + plain[8:]


def room_msg(room_tag: int, nonce: bytes, ct: bytes) -> bytes:
    assert len(nonce) == 12 and len(ct) >= 16
    return room_tag.to_bytes(2, "big") + nonce + ct


def dm(to_user: int, nonce: bytes, ct: bytes) -> bytes:
    assert len(nonce) == 12 and len(ct) >= 16
    return to_user.to_bytes(4, "big") + nonce + ct


def dm_ack(to_user: int, acked: int, mac: bytes) -> bytes:
    assert len(mac) == 8
    return to_user.to_bytes(4, "big") + acked.to_bytes(4, "big") + mac


def room_ack(room_tag: int, acked_src: int, acked: int, mac: bytes) -> bytes:
    assert len(mac) == 8
    return (room_tag.to_bytes(2, "big") + acked_src.to_bytes(2, "big") + acked.to_bytes(4, "big")
            + mac)


def bridged(type_: int, src: int, dst: int, payload: bytes, from_board: bool) -> bytes:
    assert len(payload) <= MAX_PAYLOAD - 5
    return bytes([(0x80 if from_board else 0) | type_]) + src.to_bytes(2, "big") + \
        dst.to_bytes(2, "big") + payload


LIST_STEP = 180  # 1e-7 degrees


def loc_list_plain(writer: int, sent_at: int, lat: int, lon: int, people) -> bytes:
    """people: (user_id, lat, lon, age in seconds)."""
    def steps(d):
        n = (abs(d) + LIST_STEP // 2) // LIST_STEP
        assert n <= 2047
        return (n if d >= 0 else -n) & 0xFFF
    out = writer.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + i32(lat) + i32(lon)
    for user, plat, plon, age in people:
        out += user.to_bytes(4, "big")
        out += ((steps(plat - lat) << 12) | steps(plon - lon)).to_bytes(3, "big")
        out += bytes([min(age // 5, 255)])
    return out


def loc_list_vectors(key: bytes):
    """Location lists (PROTOCOL.md section 3.11)."""
    lat, lon = e7(33.8003), e7(-117.8827)
    near = [(0x01020304, lat, lon, 0), (0xCAFEBABE, lat + 89, lon - 90, 14),
            (0xFFFFFFFF, lat + 2047 * 180, lon - 2047 * 180, 5000)]
    full = [(0x1000 + i, lat + i * 180, lon - i * 180, i * 5) for i in range(16)]
    valid = []
    for name, people in (("three people, rounding and limits", near), ("sixteen people", full)):
        plain = loc_list_plain(0x01020304, 1767225600, lat, lon, people)
        nonce = det_bytes("list-nonce:" + name, 12)
        body = room_tag(key).to_bytes(2, "big") + nonce
        head = frame(TYPES["LOC_LIST"], 0, 0x2E11, BROADCAST, 0x0B0C0D0E,
                     body + bytes(len(plain) + 16))
        raw = frame(TYPES["LOC_LIST"], 0, 0x2E11, BROADCAST, 0x0B0C0D0E,
                    body + aead_seal(key, nonce, plain, associated_data(head)))
        valid.append({"name": name, "writer": 0x01020304, "sent_at": 1767225600,
                      "lat_e7": lat, "lon_e7": lon,
                      "people": [{"user_id": u, "lat_e7": a, "lon_e7": o, "age_s": s}
                                 for u, a, o, s in people],
                      "plain_hex": plain.hex(), "frame_hex": raw.hex()})
    head, one = bytes.fromhex(valid[0]["plain_hex"])[:16], bytes.fromhex("0102030400000000")
    invalid = [
        {"name": "nobody", "hex": head.hex()},
        {"name": "half a person", "hex": (head + one[:7]).hex()},
        {"name": "seventeen people", "hex": (head + b"".join(
            i.to_bytes(4, "big") + bytes(4) for i in range(17))).hex()},
        {"name": "the same person twice", "hex": (head + one + one).hex()},
        {"name": "offset -2048", "hex": (head + bytes.fromhex("0102030480000000")).hex()},
        {"name": "start point unknown", "hex": (head[:8] + i32(POS_UNKNOWN) * 2 + one).hex()},
        {"name": "start point out of range",
         "hex": (head[:8] + i32(900000001) + i32(0) + one).hex()},
        {"name": "person out of range",
         "hex": (head[:8] + i32(900000000) + i32(0) + bytes.fromhex("0102030400100000")).hex()},
    ]
    return {"room_key_hex": key.hex(), "valid": valid, "invalid": invalid}


def bridged_vectors():
    """Envelopes between the two networks (PROTOCOL.md section 3.10)."""
    inner_dm = dm(user_id(PUBKEY_B), det_bytes("nonce-1", 12), det_bytes("ciphertext-1", 40))
    cases = [
        ("DM from a phone", TYPES["DM"], 0x0C0D, 0x1234, inner_dm, False),
        ("room message from a board", TYPES["ROOM_MSG"], 0x2E11, BROADCAST,
         room_msg(0xBEEF, det_bytes("nonce-1", 12), det_bytes("ciphertext-1", 40)), True),
        ("the longest payload", TYPES["ROOM_MSG"], 0x0C0D, BROADCAST, det_bytes("bridge", 182), False),
    ]
    return {
        "valid": [{"name": n, "type": t, "src": s, "dst": d, "from_board": b, "msg_id": 0x0A0B0C0D,
                   "payload_hex": p.hex(), "hex": bridged(t, s, d, p, b).hex(),
                   "inner_ad_hex": associated_data(frame(t, 0, s, d, 0x0A0B0C0D, p)).hex(),
                   "frame_hex": frame(TYPES["BRIDGED"], 3, 0x5A0C, BROADCAST, 0x0A0B0C0D,
                                      bridged(t, s, d, p, b)).hex()}
                  for n, t, s, d, p, b in cases],
        "invalid": [
            {"name": "4 bytes", "hex": "030c0d12"},
            {"name": "a reserved bit", "hex": "130c0d1234"},
            {"name": "an envelope in an envelope", "hex": "0a0c0dffff"},
            {"name": "a picture", "hex": "070c0d1234"},
            {"name": "a room ack", "hex": "090c0dffff"},
        ],
        "too_long_payload_hex": det_bytes("bridge", 183).hex(),
    }


def img_chunk_count(size: int) -> int:
    return 1 + (max(0, size - IMG_CHUNK0) + IMG_CHUNK - 1) // IMG_CHUNK


def img_split(image: bytes) -> list:
    """Chunk 0 (for the offer), then 168-byte pieces."""
    parts = [image[:IMG_CHUNK0]]
    rest = image[IMG_CHUNK0:]
    while rest:
        parts.append(rest[:IMG_CHUNK])
        rest = rest[IMG_CHUNK:]
    assert len(parts) == img_chunk_count(len(image))
    return parts


def hash8(image: bytes) -> bytes:
    return hashlib.sha256(image).digest()[:8]


def img_offer_inner(sender, sent_at, img_id, key_salt, image: bytes, w, h, mime=MIME_WEBP) -> bytes:
    assert 1 <= len(image) <= IMG_MAX_BYTES and len(key_salt) == 8
    return (sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + img_id.to_bytes(2, "big")
            + key_salt + len(image).to_bytes(2, "big") + bytes([img_chunk_count(len(image))])
            + hash8(image) + bytes([mime, w, h]) + image[:IMG_CHUNK0])


def img_offer(to_user: int, nonce: bytes, ct: bytes) -> bytes:
    assert len(nonce) == 12 and len(ct) >= 16 + 33
    return to_user.to_bytes(4, "big") + nonce + ct


def img_chunk(img_id: int, idx: int, ct: bytes) -> bytes:
    assert 1 <= idx <= IMG_MAX_IDX and len(ct) >= 17
    return img_id.to_bytes(2, "big") + bytes([idx]) + ct


def img_req(to_user: int, img_id: int, bitmap: bytes, mac: bytes) -> bytes:
    assert 1 <= len(bitmap) <= 3 and len(mac) == 8
    return to_user.to_bytes(4, "big") + img_id.to_bytes(2, "big") + bitmap + mac


def bitmap_of(missing, chunks: int) -> bytes:
    out = bytearray((chunks + 7) // 8)
    for i in missing:
        assert 1 <= i < chunks
        out[i // 8] |= 0x80 >> (i % 8)
    return bytes(out)


def inner(sender: int, sent_at: int, text: str) -> bytes:
    t = text.encode("utf-8")
    assert len(t) <= 140
    return sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + t


KIND_REPLY, KIND_REACTION, KIND_LOCATION, KIND_SOS, KIND_URGENT = 0xF8, 0xF9, 0xFA, 0xFB, 0xFC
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


KIND_EXT = 0xFD
POLL_Q_MAX, POLL_C_MAX, BIO_MAX = 60, 20, 80


def inner_ext(sender, sent_at, sub: int, body: bytes) -> bytes:
    return (sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + bytes([KIND_EXT, sub]) + body)


def inner_rich(sender, sent_at, effect, timer, text: str, ref=None) -> bytes:
    t = text.encode("utf-8")
    assert 1 <= len(t) <= 140 and (effect or timer) and timer <= 5
    style = bytes([(effect << 4) | timer])
    if ref is None:
        return inner_ext(sender, sent_at, 1, style + t)
    return inner_ext(sender, sent_at, 2, style + ref.to_bytes(4, "big") + t)


def poll_body(question: str, choices) -> bytes:
    out = bytes([len(choices)])
    for s, m in [(question, POLL_Q_MAX)] + [(c, POLL_C_MAX) for c in choices]:
        b = s.encode("utf-8")
        assert 1 <= len(b) <= m
        out += bytes([len(b)]) + b
    return out


def group_sos_body(sos_id, lat, lon, acc, state, type_, note: str) -> bytes:
    n = note.encode("utf-8")
    assert len(n) <= 100
    return sos_id.to_bytes(4, "big") + i32(lat) + i32(lon) + bytes([acc, state, type_]) + n


def place_body(pid, by, at, lat, lon, type_, state, meet_at, name: str) -> bytes:
    """PROTOCOL.md §3.6.5."""
    n = name.encode("utf-8")
    assert len(n) <= 24
    u32 = lambda v: v.to_bytes(4, "big")
    return u32(pid) + u32(by) + u32(at) + i32(lat) + i32(lon) + bytes([type_, state]) + u32(meet_at) + n


def version_hash(pid, at, by) -> int:
    h = 0x811C9DC5
    for b in pid.to_bytes(4, "big") + at.to_bytes(4, "big") + by.to_bytes(4, "big"):
        h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF
    return (h & 0xFFFFFF) ^ (h >> 24)


def msg_code(msg_id: int) -> bytes:
    return (msg_id & 0xFFFFFF).to_bytes(3, "big")


def hist_req_body(oldest_s: int, msg_ids) -> bytes:
    return oldest_s.to_bytes(2, "big") + b"".join(map(msg_code, msg_ids))


def hist_msg_body(from_user: int, msg_id: int, sent_at: int, text: str) -> bytes:
    return from_user.to_bytes(4, "big") + msg_id.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + text.encode()


def photo_info_body(offer: int, salt: bytes, size: int, hash16: bytes, w: int, h: int) -> bytes:
    return offer.to_bytes(4, "big") + salt + size.to_bytes(3, "big") + hash16 + w.to_bytes(2, "big") + h.to_bytes(2, "big")


def ext_vectors(a: int, b: int):
    """Valid EXTENDED bodies (PROTOCOL.md §3.6.3)."""
    def v(name, sender, sent_at, raw, **fields):
        assert len(raw) <= 155 or fields.get("ext") == "poll", (name, len(raw))
        assert len(raw) <= 157, (name, len(raw))
        return {"name": name, "frame_type": "INNER_EXT", "hex": raw.hex(),
                "fields": {"sender": sender, "sent_at": sent_at, **fields}}
    code = det_bytes("profile-code", 8)
    q, cs = "Who opens?", ["Ada", "Kofi", "Mia"]
    big_q, big_cs = "q" * 60, [c * 20 for c in "abcd"]
    lat, lon = e7(40.7484405), e7(-73.9856644)
    return [
        v("rich text slam", a, 1766440000, inner_rich(a, 1766440000, 1, 0, "SOLD OUT"),
          ext="rich", effect=1, timer=0, text="SOLD OUT", reply_to=None),
        v("rich text 1 h timer", b, 1, inner_rich(b, 1, 0, 2, "gone soon"),
          ext="rich", effect=0, timer=2, text="gone soon", reply_to=None),
        v("rich text urgent with timer", b, 2, inner_rich(b, 2, 15, 1, "gate C now"),
          ext="rich", effect=15, timer=1, text="gate C now", reply_to=None),
        v("rich reply 140 bytes (largest DM)", a, 3, inner_rich(a, 3, 7, 5, "y" * 140, ref=0xCAFEF00D),
          ext="rich", effect=7, timer=5, text="y" * 140, reply_to=0xCAFEF00D),
        v("pin on", a, 4, inner_ext(a, 4, 3, bytes.fromhex("CAFEF00D01")), ext="pin", ref=0xCAFEF00D, on=True),
        v("pin off", b, 5, inner_ext(b, 5, 3, bytes.fromhex("0000000100")), ext="pin", ref=1, on=False),
        v("timer set 7 days", a, 6, inner_ext(a, 6, 4, b"\x05"), ext="timer", timer=5),
        v("timer off", b, 7, inner_ext(b, 7, 4, b"\x00"), ext="timer", timer=0),
        v("poll 3 choices", a, 8, inner_ext(a, 8, 5, poll_body(q, cs)), ext="poll", question=q, choices=cs),
        v("poll largest", b, 9, inner_ext(b, 9, 5, poll_body(big_q, big_cs)), ext="poll",
          question=big_q, choices=big_cs),
        v("vote", b, 10, inner_ext(b, 10, 6, bytes.fromhex("CAFEF00D02")), ext="vote", poll=0xCAFEF00D, choice=2),
        v("poll close", a, 11, inner_ext(a, 11, 7, bytes.fromhex("CAFEF00D") + bytes([3, 0, 7, 0])),
          ext="close", poll=0xCAFEF00D, counts=[3, 0, 7, 0]),
        v("group sos with note", a, 12,
          inner_ext(a, 12, 8, group_sos_body(0x12345678, lat, lon, 12, 1, 1, "twisted ankle by gate C")),
          ext="group_sos", sos_id=0x12345678, lat_e7=lat, lon_e7=lon, accuracy=12, state=1, type=1,
          note="twisted ankle by gate C"),
        v("group sos cancelled, position unknown", b, 13,
          inner_ext(b, 13, 8, group_sos_body(1, POS_UNKNOWN, POS_UNKNOWN, 0, 0, 0, "")),
          ext="group_sos", sos_id=1, lat_e7=None, lon_e7=None, accuracy=0, state=0, type=0, note=""),
        v("sos seen", b, 14, inner_ext(b, 14, 9, a.to_bytes(4, "big") + bytes.fromhex("12345678")),
          ext="seen", to_user=a, sos_id=0x12345678),
        v("profile request", b, 15, inner_ext(b, 15, 10, code + bytes([0, 0, 0])),
          ext="profile_req", code_hex=code.hex(), have_version=0, want_pic=False),
        v("profile request, picture", b, 16, inner_ext(b, 16, 10, code + bytes([1, 2, 1])),
          ext="profile_req", code_hex=code.hex(), have_version=258, want_pic=True),
        v("profile", a, 17,
          inner_ext(a, 17, 11, bytes([0, 4, 2, 5, 1, 3, 9]) + "Front row or nothing ✌".encode()),
          ext="profile", version=4, avatar=0x02050103, pic=9, bio="Front row or nothing ✌"),
        v("profile empty bio, no picture", b, 18, inner_ext(b, 18, 11, bytes([255, 255, 0, 0, 0, 0, 0])),
          ext="profile", version=65535, avatar=0, pic=0, bio=""),
        v("find request", b, 19, inner_ext(b, 19, 12, a.to_bytes(4, "big")), ext="find", to_user=a),
        v("place bathroom", a, 1767000000,
          inner_ext(a, 1767000000, 13, place_body(0xCAFEF00D, a, 1767000000, lat, lon, 1, 1, 0, "")),
          ext="place", id=0xCAFEF00D, by=a, at=1767000000, lat_e7=lat, lon_e7=lon, type=1, here=True,
          meet_at=0, label=""),
        v("place meet-up, a copy from somebody else", b, 1767000900,
          inner_ext(b, 1767000900, 13, place_body(1, a, 1767000000, -lat, -lon, 5, 1, 1767003600, "By the big tree 🌳")),
          ext="place", id=1, by=a, at=1767000000, lat_e7=-lat, lon_e7=-lon, type=5, here=True,
          meet_at=1767003600, label="By the big tree 🌳"),
        v("place removed, longest name, unknown type", b, 1767000901,
          inner_ext(b, 1767000901, 13, place_body(0xFFFFFFFF, b, 1767000901, 0, 0, 255, 0, 0, "n" * 24)),
          ext="place", id=0xFFFFFFFF, by=b, at=1767000901, lat_e7=0, lon_e7=0, type=255, here=False,
          meet_at=0, label="n" * 24),
        v("places request, nothing yet", a, 20, inner_ext(a, 20, 14, b""), ext="places_req", versions=[]),
        v("places request", a, 21,
          inner_ext(a, 21, 14, b"".join(version_hash(*x).to_bytes(3, "big") for x in
                                        [(0xCAFEF00D, 1767000000, a), (0xFFFFFFFF, 1767000901, b)])),
          ext="places_req", versions=[[0xCAFEF00D, 1767000000, a], [0xFFFFFFFF, 1767000901, b]]),
        v("places request, longest", b, 22,
          inner_ext(b, 22, 14, b"".join(version_hash(i, 1767000000 + i, a).to_bytes(3, "big") for i in range(1, 46))),
          ext="places_req", versions=[[i, 1767000000 + i, a] for i in range(1, 46)]),
        v("history request, nothing yet", a, 23, inner_ext(a, 23, 15, hist_req_body(0, [])),
          ext="hist_req", oldest_s=0, msg_ids=[]),
        v("history request, longest", b, 24, inner_ext(b, 24, 15, hist_req_body(21600, range(0xCAFE0000, 0xCAFE0014))),
          ext="hist_req", oldest_s=21600, msg_ids=list(range(0xCAFE0000, 0xCAFE0014))),
        v("history message", a, 1767003600,
          inner_ext(a, 1767003600, 16, hist_msg_body(b, 0x01020304, 1767000000, "gate C at 9 🎤")),
          ext="hist_msg", from_user=b, msg_id=0x01020304, orig_sent_at=1767000000, body="gate C at 9 🎤"),
        v("history message, longest", b, 25, inner_ext(b, 25, 16, hist_msg_body(a, 0xFFFFFFFF, 7, "y" * 127 + "…")),
          ext="hist_msg", from_user=a, msg_id=0xFFFFFFFF, orig_sent_at=7, body="y" * 127 + "…"),
        v("photo info", a, 26, inner_ext(a, 26, 17, photo_info_body(0x55667788, bytes(range(8)), 307200, bytes(range(16)), 1024, 768)),
          ext="photo_info", offer_msg_id=0x55667788, key_salt_hex=bytes(range(8)).hex(), size=307200,
          hash_hex=bytes(range(16)).hex(), width=1024, height=768),
    ]


def ext_invalid():
    def v(name, sub, body: bytes):
        return {"name": "ext " + name, "frame_type": "INNER", "hex": inner_ext(1, 2, sub, body).hex()}
    pos = i32(0) + i32(0)
    who = bytes(4) + bytes(4) + bytes([0, 0, 0, 9])  # place_id, by, at
    return [
        {"name": "ext without sub", "frame_type": "INNER", "hex": (bytes(8) + bytes([KIND_EXT])).hex()},
        v("sub 0", 0, b"\x00"), v("sub 18", 18, b"\x00"), v("find 3 bytes", 12, bytes(3)),
        v("rich style 0", 1, b"\x00hi"), v("rich timer 6", 1, b"\x16hi"), v("rich no text", 1, b"\x10"),
        v("rich text 141 bytes", 1, b"\x10" + b"x" * 141), v("rich bad utf8", 1, b"\x10\xc3"),
        v("rich reply short ref", 2, b"\x10\x00\x00\x01"), v("rich reply no text", 2, b"\x10" + bytes(4)),
        v("pin on 2", 3, bytes(4) + b"\x02"), v("pin 4 bytes", 3, bytes(4)),
        v("timer 6", 4, b"\x06"), v("timer 2 bytes", 4, b"\x01\x01"),
        v("poll 1 choice", 5, b"\x01\x01q\x01a"), v("poll 5 choices", 5, b"\x05\x01q" + b"\x01a" * 5),
        v("poll empty question", 5, b"\x02\x00\x01a\x01b"),
        v("poll question 61 bytes", 5, b"\x02\x3d" + b"q" * 61 + b"\x01a\x01b"),
        v("poll choice 21 bytes", 5, b"\x02\x01q\x15" + b"a" * 21 + b"\x01b"),
        v("poll cut short", 5, b"\x02\x01q\x01a\x05b"), v("poll extra byte", 5, b"\x02\x01q\x01a\x01b\x00"),
        v("poll bad utf8", 5, b"\x02\x01\xc3\x01a\x01b"),
        v("vote choice 4", 6, bytes(4) + b"\x04"), v("vote 6 bytes", 6, bytes(6)),
        v("close 7 bytes", 7, bytes(7)),
        v("group sos 14 bytes", 8, bytes(14)), v("group sos state 2", 8, bytes(4) + pos + bytes([0, 2, 0])),
        v("group sos note 101 bytes", 8, bytes(4) + pos + bytes([0, 1, 0]) + b"n" * 101),
        v("group sos half-unknown", 8, bytes(4) + i32(POS_UNKNOWN) + i32(0) + bytes([0, 1, 0])),
        v("group sos lat out of range", 8, bytes(4) + i32(900000001) + i32(0) + bytes([0, 1, 0])),
        v("seen 7 bytes", 9, bytes(7)),
        v("profile req want 2", 10, bytes(10) + b"\x02"), v("profile req 10 bytes", 10, bytes(10)),
        v("profile version 0", 11, bytes(7)), v("profile 6 bytes", 11, b"\x00\x01" + bytes(4)),
        v("profile bio 81 bytes", 11, b"\x00\x01" + bytes(5) + b"b" * 81),
        v("profile bad utf8", 11, b"\x00\x01" + bytes(5) + b"\xc3"),
        v("place 25 bytes", 13, who + pos + bytes([1, 1]) + bytes(3)),
        v("place state 2", 13, who + pos + bytes([1, 2]) + bytes(4)),
        v("place without a time", 13, bytes(12) + pos + bytes([1, 1]) + bytes(4)),
        v("place name 25 bytes", 13, who + pos + bytes([1, 1]) + bytes(4) + b"n" * 25),
        v("place bad utf8", 13, who + pos + bytes([1, 1]) + bytes(4) + b"\xc3"),
        v("place lat out of range", 13, who + i32(900000001) + i32(0) + bytes([1, 1]) + bytes(4)),
        v("places request 4 bytes", 14, bytes(4)), v("places request 46 versions", 14, bytes(138)),
        v("history request 1 byte", 15, bytes(1)), v("history request 4 bytes", 15, bytes(4)),
        v("history request 21 codes", 15, bytes(65)), v("history request over 6 h", 15, (21601).to_bytes(2, "big")),
        v("history message no text", 16, bytes(12)), v("history message 131 bytes", 16, bytes(12) + b"x" * 131),
        v("history message bad utf8", 16, bytes(12) + b"\xc3"),
        v("photo info 34 bytes", 17, photo_info_body(1, bytes(8), 9, bytes(16), 1, 1)[:-1]),
        v("photo info size 0", 17, photo_info_body(1, bytes(8), 0, bytes(16), 1, 1)),
        v("photo info over 300 KB", 17, photo_info_body(1, bytes(8), 307201, bytes(16), 1, 1)),
        v("photo info width 0", 17, photo_info_body(1, bytes(8), 9, bytes(16), 0, 1)),
        v("photo info height 1025", 17, photo_info_body(1, bytes(8), 9, bytes(16), 1, 1025)),
    ]


def inner_reply(sender: int, sent_at: int, ref: int, text: str) -> bytes:
    t = text.encode("utf-8")
    assert len(t) <= 140
    return (sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + bytes([KIND_REPLY])
            + ref.to_bytes(4, "big") + t)


def inner_reaction(sender: int, sent_at: int, ref: int, reaction: int) -> bytes:
    assert 0 <= reaction <= 6
    return (sender.to_bytes(4, "big") + sent_at.to_bytes(4, "big") + bytes([KIND_REACTION])
            + ref.to_bytes(4, "big") + bytes([reaction]))


def img_inner_vector(name, sender, sent_at, img_id, key_salt, image, w, h, mime=MIME_WEBP):
    return {"name": name, "frame_type": "IMG_INNER",
            "hex": img_offer_inner(sender, sent_at, img_id, key_salt, image, w, h, mime).hex(),
            "fields": {"sender": sender, "sent_at": sent_at, "img_id": img_id,
                       "key_salt_hex": key_salt.hex(), "size": len(image),
                       "chunks": img_chunk_count(len(image)), "hash8_hex": hash8(image).hex(),
                       "mime": mime, "width": w, "height": h,
                       "chunk0_hex": image[:IMG_CHUNK0].hex()}}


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
        {"name": "room ack", "frame_type": "ROOM_ACK",
         "hex": room_ack(0xBEEF, 0x2E11, 0x0A0B0C0D, mac).hex(),
         "fields": {"room_tag": 0xBEEF, "acked_src": 0x2E11, "acked_msg_id": 0x0A0B0C0D,
                    "mac_hex": mac.hex()}},
        {"name": "inner sent_at 0 (unknown)", "frame_type": "INNER",
         "hex": inner(uid_a, 0, "hi").hex(),
         "fields": {"sender": uid_a, "sent_at": 0, "text": "hi"}},
        {"name": "inner sent_at max (2106)", "frame_type": "INNER",
         "hex": inner(uid_b, 0xFFFFFFFF, "late").hex(),
         "fields": {"sender": uid_b, "sent_at": 0xFFFFFFFF, "text": "late"}},
        {"name": "inner sent_at 2026-12-16 21:41:00 UTC", "frame_type": "INNER",
         "hex": inner(uid_a, 1797457260, "delayed?").hex(),
         "fields": {"sender": uid_a, "sent_at": 1797457260, "text": "delayed?"}},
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
        {"name": "inner urgent", "frame_type": "INNER",
         "hex": (uid_a.to_bytes(4, "big") + (1797457260).to_bytes(4, "big") + bytes([KIND_URGENT])
                 + "call me now".encode()).hex(),
         "fields": {"sender": uid_a, "sent_at": 1797457260, "text": "call me now", "urgent": True}},
        {"name": "inner urgent 140 bytes", "frame_type": "INNER",
         "hex": (uid_b.to_bytes(4, "big") + bytes(4) + bytes([KIND_URGENT]) + b"u" * 140).hex(),
         "fields": {"sender": uid_b, "sent_at": 0, "text": "u" * 140, "urgent": True}},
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
        {"name": "inner location live until stopped", "frame_type": "INNER",
         "hex": inner_location(uid_a, 1762560240, e7(51.5007292), e7(-0.1246254), 12, 1, 255).hex(),
         "fields": {"sender": uid_a, "sent_at": 1762560240, "text": "",
                    "location": {"lat_e7": e7(51.5007292), "lon_e7": e7(-0.1246254),
                                 "accuracy": 12, "mode": 1, "minutes_left": 255,
                                 "until_stopped": True}}},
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
        {"name": "img offer", "frame_type": "IMG_OFFER",
         "hex": img_offer(uid_b, nonce, det_bytes("offer-ct", 49)).hex(),
         "fields": {"to_user": uid_b, "nonce_hex": nonce.hex(),
                    "ciphertext_hex": det_bytes("offer-ct", 49).hex()}},
        {"name": "img offer max (187 bytes)", "frame_type": "IMG_OFFER",
         "hex": img_offer(uid_a, nonce, det_bytes("offer-ct", 171)).hex(),
         "fields": {"to_user": uid_a, "nonce_hex": nonce.hex(),
                    "ciphertext_hex": det_bytes("offer-ct", 171).hex()}},
        {"name": "img chunk 1, one data byte", "frame_type": "IMG_CHUNK",
         "hex": img_chunk(0xA55A, 1, det_bytes("chunk-ct", 17)).hex(),
         "fields": {"img_id": 0xA55A, "idx": 1, "ciphertext_hex": det_bytes("chunk-ct", 17).hex()}},
        {"name": "img chunk 18, full", "frame_type": "IMG_CHUNK",
         "hex": img_chunk(0x0001, 18, det_bytes("chunk-ct", 184)).hex(),
         "fields": {"img_id": 1, "idx": 18, "ciphertext_hex": det_bytes("chunk-ct", 184).hex()}},
        {"name": "img req one bitmap byte", "frame_type": "IMG_REQ",
         "hex": img_req(uid_a, 0xA55A, bitmap_of([1, 2, 5], 6), mac).hex(),
         "fields": {"to_user": uid_a, "img_id": 0xA55A, "bitmap_hex": bitmap_of([1, 2, 5], 6).hex(),
                    "mac_hex": mac.hex()}},
        {"name": "img req done (all zero), 3 bitmap bytes", "frame_type": "IMG_REQ",
         "hex": img_req(uid_b, 0xFFFF, bytes(3), mac).hex(),
         "fields": {"to_user": uid_b, "img_id": 0xFFFF, "bitmap_hex": "000000", "mac_hex": mac.hex()}},
        img_inner_vector("img offer inner, 300-byte image (3 chunks)", uid_a, 1762560000, 0x1234,
                         det_bytes("key-salt", 8), det_bytes("image-300", 300), 64, 48),
        img_inner_vector("img offer inner, 1-byte image (1 chunk)", uid_b, 0, 0x0000,
                         bytes(8), b"\x52", 1, 1),
        img_inner_vector("img offer inner, 123-byte image (1 chunk)", uid_b, 1, 0xFFFF,
                         det_bytes("key-salt-2", 8), det_bytes("image-123", 123), 255, 255),
        img_inner_vector("img offer inner, 3072-byte image (19 chunks)", uid_a, 2, 0x0102,
                         det_bytes("key-salt-3", 8), det_bytes("image-3072", 3072), 64, 64),
        img_inner_vector("img offer inner, profile picture (mime 2)", uid_b, 3, 0x0304,
                         det_bytes("key-salt-4", 8), det_bytes("image-300", 300), 64, 64, mime=MIME_PROFILE),
    ] + ext_vectors(uid_a, uid_b)
    good_inner = img_offer_inner(uid_a, 1, 7, bytes(8), det_bytes("image-300", 300), 64, 64)

    def inner_with(**changes):
        b = bytearray(good_inner)
        for off, val in changes.values():
            b[off:off + len(val)] = val
        return bytes(b)

    invalid = [
        {"name": "img offer 64 bytes", "frame_type": "IMG_OFFER",
         "hex": img_offer(1, nonce, det_bytes("offer-ct", 49)).hex()[:-2]},
        {"name": "img chunk 19 bytes", "frame_type": "IMG_CHUNK",
         "hex": img_chunk(1, 1, det_bytes("chunk-ct", 17)).hex()[:-2]},
        {"name": "img chunk idx 0", "frame_type": "IMG_CHUNK",
         "hex": ("0001" + "00" + det_bytes("chunk-ct", 17).hex())},
        {"name": "img chunk idx 19", "frame_type": "IMG_CHUNK",
         "hex": ("0001" + "13" + det_bytes("chunk-ct", 17).hex())},
        {"name": "img req 14 bytes", "frame_type": "IMG_REQ", "hex": bytes(14).hex()},
        {"name": "img req 18 bytes", "frame_type": "IMG_REQ", "hex": bytes(18).hex()},
        {"name": "img inner 32 bytes (no chunk 0)", "frame_type": "IMG_INNER",
         "hex": good_inner[:32].hex()},
        {"name": "img inner size 0", "frame_type": "IMG_INNER",
         "hex": inner_with(s=(18, b"\x00\x00")).hex()},
        {"name": "img inner size 3073", "frame_type": "IMG_INNER",
         "hex": inner_with(s=(18, (3073).to_bytes(2, "big")), c=(20, bytes([19]))).hex()},
        {"name": "img inner wrong chunk count", "frame_type": "IMG_INNER",
         "hex": inner_with(c=(20, b"\x04")).hex()},
        {"name": "img inner chunk 0 too short", "frame_type": "IMG_INNER",
         "hex": good_inner[:-1].hex()},
        {"name": "img inner chunk 0 too long", "frame_type": "IMG_INNER",
         "hex": (good_inner + b"\x00").hex()},
        {"name": "img inner mime 3", "frame_type": "IMG_INNER",
         "hex": inner_with(m=(29, b"\x03")).hex()},
        {"name": "img inner width 0", "frame_type": "IMG_INNER",
         "hex": inner_with(w=(30, b"\x00")).hex()},
        {"name": "img inner height 0", "frame_type": "IMG_INNER",
         "hex": inner_with(h=(31, b"\x00")).hex()},
        {"name": "announce no nickname", "frame_type": "ANNOUNCE", "hex": PUBKEY_A.hex()},
        {"name": "announce signed, no nickname", "frame_type": "ANNOUNCE",
         "hex": (PUBKEY_A + det_bytes("signed-announce", 102)).hex()},
        {"name": "announce signed, nickname 17 bytes", "frame_type": "ANNOUNCE",
         "hex": (PUBKEY_A + det_bytes("signed-announce", 102) + b"a" * 17).hex()},
        {"name": "inner signed, no body", "frame_type": "INNER",
         "hex": (inner(uid_a, 1762560000, "") + b"\xfe" + det_bytes("sig", 64)).hex()},
        {"name": "inner signed twice", "frame_type": "INNER",
         "hex": (inner(uid_a, 1762560000, "") + (b"\xfe" + det_bytes("sig", 64)) * 2 + b"hi").hex()},
        {"name": "announce nickname 17 bytes", "frame_type": "ANNOUNCE",
         "hex": (PUBKEY_A + b"a" * 17).hex()},
        {"name": "announce bad utf8", "frame_type": "ANNOUNCE", "hex": (PUBKEY_A + b"\xff\xfe").hex()},
        {"name": "announce short key", "frame_type": "ANNOUNCE", "hex": PUBKEY_A[:20].hex()},
        {"name": "room msg 29 bytes", "frame_type": "ROOM_MSG",
         "hex": room_msg(1, nonce, ct[:16]).hex()[:-2]},
        {"name": "dm 31 bytes", "frame_type": "DM", "hex": dm(1, nonce, ct[:16]).hex()[:-2]},
        {"name": "dm ack 15 bytes", "frame_type": "DM_ACK", "hex": dm_ack(1, 2, mac).hex()[:-2]},
        {"name": "dm ack 17 bytes", "frame_type": "DM_ACK", "hex": dm_ack(1, 2, mac).hex() + "00"},
        {"name": "room ack 15 bytes", "frame_type": "ROOM_ACK",
         "hex": room_ack(1, 2, 3, mac).hex()[:-2]},
        {"name": "room ack 17 bytes", "frame_type": "ROOM_ACK",
         "hex": room_ack(1, 2, 3, mac).hex() + "00"},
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
        {"name": "inner reserved kind 0xfe", "frame_type": "INNER",
         "hex": (bytes(8) + b"\xfe" + bytes(5)).hex()},
        {"name": "inner urgent empty text", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_URGENT])).hex()},
        {"name": "inner urgent text 141 bytes", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_URGENT]) + b"x" * 141).hex()},
        {"name": "inner urgent bad utf8", "frame_type": "INNER",
         "hex": (bytes(8) + bytes([KIND_URGENT]) + b"\xc3").hex()},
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
    ] + ext_invalid()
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
        valid_frame("unknown type 10 still decodes", 10, 2, 0x1234, BROADCAST, 0x0BADF00D, b"\x01\x02"),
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
        ble_valid("TX_DONE rate limited", b"\x82" + (7).to_bytes(4, "big") + b"\x04",
                  {"kind": "TX_DONE", "msg_id": 7, "status": 4}),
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
        ble_valid("SET_RADIO 2.4 kbps", b"\x05\x00", {"kind": "SET_RADIO", "air_rate": 0}),
        ble_valid("SET_RADIO 19.2 kbps", b"\x05\x03", {"kind": "SET_RADIO", "air_rate": 3}),
        ble_valid("GET_STATUS", b"\x06", {"kind": "GET_STATUS"}),
        ble_valid("SET_POWER 22 dBm", b"\x07\x16", {"kind": "SET_POWER", "tx_power": 22}),
        ble_valid("SET_POWER 5 dBm", b"\x07\x05", {"kind": "SET_POWER", "tx_power": 5}),
        ble_valid("SET_NAME", b"\x08" + "Temi's board".encode(), {"kind": "SET_NAME", "name": "Temi's board"}),
        ble_valid("SET_NAME 20 bytes with emoji", b"\x08" + "Zoë 🎶 board 1234".encode(),
                  {"kind": "SET_NAME", "name": "Zoë 🎶 board 1234"}),
        ble_valid("SET_NAME cleared", b"\x08", {"kind": "SET_NAME", "name": ""}),
        ble_valid("NODE_NAME", b"\x87" + b"Kofi", {"kind": "NODE_NAME", "name": "Kofi"}),
        ble_valid("NODE_NAME none", b"\x87", {"kind": "NODE_NAME", "name": ""}),
        ble_valid("STATUS with tx stats (fw 0.6)",
                  b"\x85" + bytes([3, 0, 2, 2, 200]) + (318).to_bytes(2, "big") + i8(14)
                  + (123456).to_bytes(4, "big") + (3725).to_bytes(4, "big"),
                  {"kind": "STATUS", "queue_depth": 3, "img_queued": 0, "radio": 2, "air_rate": 2,
                   "max_frame": 200, "airtime_ms": 318, "tx_power": 14, "tx_count": 123456,
                   "air_s": 3725}),
        ble_valid("STATUS with tx stats, extremes",
                  b"\x85" + bytes([0, 0, 1, 0, 200]) + (696).to_bytes(2, "big") + i8(-9)
                  + (0xFFFFFFFF).to_bytes(4, "big") + (0).to_bytes(4, "big"),
                  {"kind": "STATUS", "queue_depth": 0, "img_queued": 0, "radio": 1, "air_rate": 0,
                   "max_frame": 200, "airtime_ms": 696, "tx_power": -9, "tx_count": 4294967295,
                   "air_s": 0}),
        ble_valid("STATUS e220 9.6 kbps", b"\x85" + bytes([5, 2, 1, 2, 200]) + (197).to_bytes(2, "big"),
                  {"kind": "STATUS", "queue_depth": 5, "img_queued": 2, "radio": 1, "air_rate": 2,
                   "max_frame": 200, "airtime_ms": 197}),
        ble_valid("STATUS unknown radio and rate", b"\x85" + bytes([0, 0, 9, 0xFF, 200]) + (65535).to_bytes(2, "big"),
                  {"kind": "STATUS", "queue_depth": 0, "img_queued": 0, "radio": 9, "air_rate": 255,
                   "max_frame": 200, "airtime_ms": 65535}),
        ble_valid("PEER announce", b"\x84" + i8(-71) + (125).to_bytes(2, "big") + ann_frame,
                  {"kind": "PEER", "rssi": -71, "age_s": 125, "frame_hex": ann_frame.hex()}),
        ble_valid("STORED frame from the board inbox", b"\x86" + i8(-98) + (612).to_bytes(2, "big") + ann_frame,
                  {"kind": "STORED", "rssi": -98, "age_s": 612, "frame_hex": ann_frame.hex()}),
        ble_valid("STORED age saturated", b"\x86" + i8(-120) + (65535).to_bytes(2, "big") + ann_frame,
                  {"kind": "STORED", "rssi": -120, "age_s": 65535, "frame_hex": ann_frame.hex()}),
    ]

    def bad(name, raw, err):
        return {"name": name, "hex": raw.hex(), "error": err}

    invalid = [
        bad("empty", b"", "EMPTY"),
        bad("kind 0x00", b"\x00", "UNKNOWN_KIND"),
        bad("kind 0x7F", b"\x7f", "UNKNOWN_KIND"),
        bad("kind 0x09", b"\x09", "UNKNOWN_KIND"),
        bad("SET_NAME 21 bytes", b"\x08" + b"a" * 21, "BAD_LENGTH"),
        bad("SET_NAME with a line break", b"\x08a\nb", "BAD_FIELD"),
        bad("SET_NAME with DEL", b"\x08a\x7f", "BAD_FIELD"),
        bad("NODE_NAME 21 bytes", b"\x87" + b"a" * 21, "BAD_LENGTH"),
        bad("NODE_NAME with a zero byte", b"\x87a\x00", "BAD_FIELD"),
        bad("SET_POWER empty", b"\x07", "BAD_LENGTH"),
        bad("SET_POWER two bytes", b"\x07\x10\x10", "BAD_LENGTH"),
        bad("SET_POWER 4 dBm", b"\x07\x04", "BAD_FIELD"),
        bad("SET_POWER 23 dBm", b"\x07\x17", "BAD_FIELD"),
        bad("STATUS 15 bytes", b"\x85" + bytes(15), "BAD_LENGTH"),
        bad("STATUS 17 bytes", b"\x85" + bytes(17), "BAD_LENGTH"),
        bad("kind 0x88", b"\x88\x00", "UNKNOWN_KIND"),
        bad("STORED frame 12 bytes", b"\x86\xa0\x00\x01" + bytes(12), "BAD_LENGTH"),
        bad("STORED frame 201 bytes", b"\x86\xa0\x00\x01" + bytes(201), "BAD_LENGTH"),
        bad("SET_RADIO empty", b"\x05", "BAD_LENGTH"),
        bad("SET_RADIO two bytes", b"\x05\x00\x00", "BAD_LENGTH"),
        bad("SET_RADIO rate 4", b"\x05\x04", "BAD_FIELD"),
        bad("GET_STATUS with body", b"\x06\x00", "BAD_LENGTH"),
        bad("STATUS 6 bytes", b"\x85" + bytes(6), "BAD_LENGTH"),
        bad("STATUS 8 bytes", b"\x85" + bytes(8), "BAD_LENGTH"),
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


def room_ack_mac(key: bytes, acker_src: int, acked_src: int, acked: int) -> bytes:
    import hmac
    return hmac.new(key, b"room-ack" + acker_src.to_bytes(2, "big") + acked_src.to_bytes(2, "big")
                    + acked.to_bytes(4, "big"), hashlib.sha256).digest()[:8]


def img_key(k_dm: bytes, key_salt: bytes) -> bytes:
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=key_salt,
                info=b"lorachat-img-v1").derive(k_dm)


def req_mac(k_dm: bytes, img_id: int, bitmap: bytes) -> bytes:
    import hmac
    return hmac.new(k_dm, b"req" + img_id.to_bytes(2, "big") + bitmap, hashlib.sha256).digest()[:8]


def image_vectors(k_ab, uid_a, uid_b):
    """Alice (node 0x2E11) sends Bob (node 0x5A0C) a 300-byte image: offer + 2 chunks."""
    image = det_bytes("image-300", 300)
    img_id, key_salt = 0x1234, det_bytes("img-key-salt", 8)
    w, h = 64, 48
    offer_nonce = det_bytes("img-offer-nonce", 12)
    offer_inner = img_offer_inner(uid_a, 1762560200, img_id, key_salt, image, w, h)
    offer_frame, offer_ct = sealed_frame(TYPES["IMG_OFFER"], 3, 0x2E11, 0x5A0C, 0x55667788, k_ab,
                                         offer_nonce, offer_inner, uid_b.to_bytes(4, "big"))
    k_img = img_key(k_ab, key_salt)
    chunks = []
    for idx, data in enumerate(img_split(image)):
        if idx == 0:
            continue
        chunk_nonce = bytes(11) + bytes([idx])
        ad = bytes([(1 << 4) | TYPES["IMG_CHUNK"]]) + img_id.to_bytes(2, "big") + bytes([idx])
        ct = aead_seal(k_img, chunk_nonce, data, ad)
        msg_id = 0x0C000000 + idx
        fr = frame(TYPES["IMG_CHUNK"], 3, 0x2E11, 0x5A0C, msg_id, img_chunk(img_id, idx, ct))
        chunks.append({"idx": idx, "data_hex": data.hex(), "nonce_hex": chunk_nonce.hex(),
                       "ad_hex": ad.hex(), "ciphertext_hex": ct.hex(), "frame_hex": fr.hex()})
    n = img_chunk_count(len(image))
    reqs = []
    for missing in ([1, 2], [2], []):
        bm = bitmap_of(missing, n)
        mac = req_mac(k_ab, img_id, bm)
        fr = frame(TYPES["IMG_REQ"], 3, 0x5A0C, 0x2E11, 0x0D000000 + len(missing),
                   img_req(uid_a, img_id, bm, mac))
        reqs.append({"missing": missing, "bitmap_hex": bm.hex(), "mac_hex": mac.hex(),
                     "frame_hex": fr.hex()})
    return {"from": "alice", "to": "bob", "image_hex": image.hex(), "hash8_hex": hash8(image).hex(),
            "img_id": img_id, "key_salt_hex": key_salt.hex(), "width": w, "height": h,
            "chunks": n, "img_key_hex": k_img.hex(),
            "offer": {"nonce_hex": offer_nonce.hex(), "inner_hex": offer_inner.hex(),
                      "ciphertext_hex": offer_ct.hex(), "frame_hex": offer_frame.hex()},
            "chunk_frames": chunks, "requests": reqs}


def signature_vectors(x_priv: bytes, x_pub: bytes, uid: int, crew: bytes):
    """Alice's signing key, a signed ANNOUNCE and both kinds of signed SOS (§5.13)."""
    seed = ed25519_seed(x_priv)
    mesh = room_key("#mesh", "")
    lat, lon = e7(51.5074), e7(-0.1278)
    ann = signed_announce(x_pub, seed, 1762560000, 0x2E11, "alice")
    # The longest note that fits, in the largest body: exactly one 200-byte frame.
    sos = inner_sos(uid, 1762560060, lat, lon, 12, 1, "[Medical] by gate C")
    group = inner_ext(uid, 1762560120, 8,
                      group_sos_body(0x01020304, lat, lon, 12, 1, 1, "n" * 67))
    assert 13 + 2 + 12 + len(signed_inner(seed, crew, group)) + 16 == 200
    return {
        "private_hex": x_priv.hex(), "seed_hex": seed.hex(), "sign_key_hex": ed25519_pub(seed).hex(),
        "announce": {"hex": ann.hex(), "public_key_hex": x_pub.hex(), "at": 1762560000,
                     "node": 0x2E11, "nickname": "alice"},
        "sos": [{"name": n, "room_key_hex": k.hex(), "plain_hex": p.hex(),
                 "inner_hex": signed_inner(seed, k, p).hex()}
                for n, k, p in [("public", mesh, sos), ("group", crew, group)]],
    }


def group_code(room_key_: bytes, sender: int, receiver: int, nonces: bytes) -> bytes:
    import hmac
    return hmac.new(room_key_, b"hist" + sender.to_bytes(4, "big") + receiver.to_bytes(4, "big") + nonces,
                    hashlib.sha256).digest()[:4]


def photo_vectors(k_ab: bytes):
    """A 400-byte photo: 3 pieces, the last one 40 bytes."""
    import hmac
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    photo, salt, offer = det_bytes("photo-400", 400), det_bytes("photo-salt", 8), 0x55667788
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=salt, info=b"lorachat-photo-v1").derive(k_ab)
    pieces = []
    for i in range(0, 3):
        n = i.to_bytes(2, "big")
        data = photo[i * 180:(i + 1) * 180]
        ct = aead_seal(key, bytes(10) + n, data, b"\x08" + offer.to_bytes(4, "big") + n)
        pieces.append({"index": i, "data_hex": data.hex(), "hex": (b"\x08" + offer.to_bytes(4, "big") + n + ct).hex()})
    gets = []
    for first, bits in [(0, 0xE0000000), (2, 0x80000000), (0, 0)]:
        body = offer.to_bytes(4, "big") + first.to_bytes(2, "big") + bits.to_bytes(4, "big")
        mac = hmac.new(key, b"photo-get" + body, hashlib.sha256).digest()[:8]
        gets.append({"first": first, "bits": bits, "hex": (b"\x07" + body + mac).hex()})
    return {"photo_hex": photo.hex(), "hash_hex": hashlib.sha256(photo).digest()[:16].hex(), "key_salt_hex": salt.hex(),
            "offer_msg_id": offer, "photo_key_hex": key.hex(), "pieces": pieces, "gets": gets}


# BIP-340 (Schnorr, secp256k1), only to make vectors: slow and not constant time.
BIP_P = 2**256 - 2**32 - 977
BIP_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
BIP_G = (0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
         0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8)


def bip_add(a, b):
    if a is None or b is None:
        return a or b
    if a[0] == b[0] and a[1] != b[1]:
        return None
    if a == b:
        m = 3 * a[0] * a[0] * pow(2 * a[1], -1, BIP_P)
    else:
        m = (b[1] - a[1]) * pow(b[0] - a[0], -1, BIP_P)
    x = (m * m - a[0] - b[0]) % BIP_P
    return x, (m * (a[0] - x) - a[1]) % BIP_P


def bip_mul(k: int):
    out, q = None, BIP_G
    while k:
        if k & 1:
            out = bip_add(out, q)
        q = bip_add(q, q)
        k >>= 1
    return out


def bip_hash(tag: str, data: bytes) -> bytes:
    t = hashlib.sha256(tag.encode()).digest()
    return hashlib.sha256(t + t + data).digest()


def bip_sign(secret: bytes, msg: bytes, aux: bytes):
    """(public key, signature)."""
    d = int.from_bytes(secret, "big")
    x, y = bip_mul(d)
    d = d if y % 2 == 0 else BIP_N - d
    pub = x.to_bytes(32, "big")
    t = (d ^ int.from_bytes(bip_hash("BIP0340/aux", aux), "big")).to_bytes(32, "big")
    k = int.from_bytes(bip_hash("BIP0340/nonce", t + pub + msg), "big") % BIP_N
    rx, ry = bip_mul(k)
    k = k if ry % 2 == 0 else BIP_N - k
    r = rx.to_bytes(32, "big")
    e = int.from_bytes(bip_hash("BIP0340/challenge", r + pub + msg), "big") % BIP_N
    return pub, r + ((k + e * d) % BIP_N).to_bytes(32, "big")


NET_KIND = 4117


def net_vectors(crew: bytes, k_ab: bytes, uid_b: int, room_frame: bytes, dm_frame: bytes):
    """Notes for internet relays (PROTOCOL.md section 8)."""
    import base64
    import hmac

    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    out = []
    for name, key, to, from_board, at, keep, inner_frame in [
            ("group message from a board", crew, 0, True, 1767312000, 21600, room_frame),
            ("direct message to bob", k_ab, uid_b, False, 1767311999, 86400, dm_frame)]:
        box_key, seal_key = [HKDF(algorithm=hashes.SHA256(), length=32, salt=b"lorachat-net-v1", info=i).derive(key)
                             for i in (b"box", b"seal")]
        day = at // 86400
        box = hmac.new(box_key, to.to_bytes(4, "big") + day.to_bytes(4, "big"), hashlib.sha256).digest()
        plain = (bytes([1 if from_board else 0]) + at.to_bytes(4, "big") + inner_frame).ljust(205, b"\0")
        nonce = det_bytes("net-nonce " + name, 12)
        content = base64.b64encode(nonce + aead_seal(seal_key, nonce, plain, box)).decode()
        secret, aux = det_bytes("net-secret " + name, 32), det_bytes("net-aux " + name, 32)
        pub = bip_mul(int.from_bytes(secret, "big"))[0].to_bytes(32, "big")
        tags = [["t", box.hex()], ["expiration", str(at + keep)]]
        text = json.dumps([0, pub.hex(), at, NET_KIND, tags, content], separators=(",", ":"))
        id_ = hashlib.sha256(text.encode()).digest()
        _, sig = bip_sign(secret, id_, aux)
        out.append({"name": name, "key_hex": key.hex(), "to": to, "from_board": from_board, "at": at, "day": day,
                    "keep_s": keep, "frame_hex": inner_frame.hex(), "box_key_hex": box_key.hex(),
                    "seal_key_hex": seal_key.hex(), "box_hex": box.hex(), "nonce_hex": nonce.hex(),
                    "plain_hex": plain.hex(), "secret_hex": secret.hex(), "aux_hex": aux.hex(),
                    "event": {"id": id_.hex(), "pubkey": pub.hex(), "created_at": at, "kind": NET_KIND,
                              "tags": tags, "content": content, "sig": sig.hex()}})
    return out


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

    n_a, n_b = det_bytes("hist-nonce-a", 8), det_bytes("hist-nonce-b", 8)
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
        # Bob (node 0x5A0C) ACKs Alice's #crew message above (room_message).
        "room_ack": {"room": "#crew", "password": "backstage", "acker_src": 0x5A0C, "acked_src": 0x2E11,
                     "acked_msg_id": 0x0A0B0C0D,
                     "mac_hex": room_ack_mac(crew, 0x5A0C, 0x2E11, 0x0A0B0C0D).hex(),
                     "frame_hex": frame(TYPES["ROOM_ACK"], 0, 0x5A0C, BROADCAST, 0x0E0F1011,
                                        room_ack(room_tag(crew), 0x2E11, 0x0A0B0C0D,
                                                 room_ack_mac(crew, 0x5A0C, 0x2E11, 0x0A0B0C0D))).hex()},
        "image": image_vectors(k_ab, uid_a, uid_b),
        "signatures": signature_vectors(alice_priv, alice_pub, uid_a, crew),
        "loc_list": loc_list_vectors(crew),
        "history": {"alice_nonce_hex": n_a.hex(), "bob_nonce_hex": n_b.hex(),
                    "alice_to_bob_hex": group_code(crew, uid_a, uid_b, n_a + n_b).hex(),
                    "bob_to_alice_hex": group_code(crew, uid_b, uid_a, n_b + n_a).hex()},
        "photo": photo_vectors(k_ab),
        "net": net_vectors(crew, k_ab, uid_b, room_frame, dm_frame),
    }


def phone_chunks(message: bytes, max_chunk: int, seq: int = 0):
    room = max_chunk - 1
    parts = [message[i:i + room] for i in range(0, len(message), room)]
    return [bytes([(0x80 if i == 0 else 0) | (0x40 if i == len(parts) - 1 else 0) | ((seq + i) & 0x3F)]) + p
            for i, p in enumerate(parts)]


def phone_vectors():
    """Phone <-> phone Bluetooth messages (PROTOCOL.md section 7)."""
    full = frame(TYPES["ROOM_MSG"], 3, 0x0C0D, BROADCAST, 0x01020304,
                 room_msg(0xBEEF, det_bytes("nonce-1", 12), det_bytes("phone-ct", 173)))
    message = b"\x02" + full
    return {
        "phone_ids": [{"user_id": u, "phone_id": min(max(u >> 16, 1), 0xFFFE)}
                      for u in (0x12345678, 0x00001234, 0xFFFF0001)],
        "hello": {"user_id": 0xCAFEBABE, "hex": "0101cafebabe"},
        "frame": {"frame_hex": full.hex(), "hex": message.hex()},
        "bye": {"hex": "03"},
        "hist_rooms": [{"nonce_hex": nonce.hex(), "codes": codes,
                        "hex": (b"\x04" + nonce + b"".join(c.to_bytes(4, "big") for c in codes)).hex()}
                       for nonce in [det_bytes("hist-nonce", 8)] for codes in ([], [0xDEADBEEF, 1], list(range(20)))],
        "hist_have": [{"room": 0xDEADBEEF, "oldest_s": o, "msg_ids": ids,
                       "hex": (b"\x05\xde\xad\xbe\xef" + hist_req_body(o, ids)).hex()}
                      for o, ids in [(0, []), (60, [0xCAFEF00D]), (21600, list(range(60)))]],
        "hist_item": [{"from_board": board, "age_s": age, "frame_hex": f.hex(),
                       "hex": (bytes([6, 1 if board else 0]) + age.to_bytes(2, "big") + f).hex()}
                      for board, age, f in [(True, 0, full), (False, 21600, full)]],
        "invalid": [
            {"name": "empty", "hex": ""},
            {"name": "unknown kind", "hex": "7f00"},
            {"name": "HELLO too short", "hex": "0101cafeba"},
            {"name": "HELLO of another version", "hex": "0102cafebabe"},
            {"name": "FRAME shorter than a frame", "hex": "02" + "00" * 12},
            {"name": "FRAME longer than a frame", "hex": "02" + "00" * 201},
            {"name": "BYE with a body", "hex": "0300"},
            {"name": "HIST_ROOMS short nonce", "hex": "04" + "00" * 7},
            {"name": "HIST_ROOMS half a code", "hex": "04" + "00" * 10},
            {"name": "HIST_ROOMS 21 codes", "hex": "04" + "00" * 92},
            {"name": "HIST_HAVE no age", "hex": "05" + "00" * 4},
            {"name": "HIST_HAVE half a code", "hex": "05" + "00" * 8},
            {"name": "HIST_HAVE 61 codes", "hex": "05" + "00" * 189},
            {"name": "HIST_HAVE over 6 h", "hex": "05" + "00" * 4 + "5461"},
            {"name": "HIST_ITEM bits 2", "hex": "06020000" + full.hex()},
            {"name": "HIST_ITEM over 6 h", "hex": "06005461" + full.hex()},
            {"name": "HIST_ITEM shorter than a frame", "hex": "06000000" + "00" * 12},
            {"name": "HIST_ITEM longer than a frame", "hex": "06000000" + "00" * 201},
            {"name": "PHOTO_GET 17 bytes", "hex": "07" + "00" * 17},
            {"name": "PHOTO_GET 19 bytes", "hex": "07" + "00" * 19},
            {"name": "PHOTO_PIECE with no data", "hex": "08" + "00" * 22},
            {"name": "PHOTO_PIECE too long", "hex": "08" + "00" * 203},
        ],
        "chunks": [{"max_chunk": n, "chunks_hex": [c.hex() for c in phone_chunks(message, n)]}
                   for n in (20, 182, 244)],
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
        "phone": phone_vectors(),
        "bridged": bridged_vectors(),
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

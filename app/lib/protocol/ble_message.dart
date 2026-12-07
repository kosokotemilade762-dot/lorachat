import 'dart:convert';
import 'dart:typed_data';

import 'crc16.dart';
import 'frame.dart';

/// BLE message codec (phone <-> node). Spec: protocol/PROTOCOL.md §4.
const int maxBleMessage = 244; // MTU 247 - 3
const int maxFwVersion = 16;

/// Board names: up to 20 bytes of UTF-8 (PROTOCOL.md §4.4).
const int maxBoardName = 20;

/// No control characters in a board name (PROTOCOL.md §4.4).
bool boardNameBytesOk(List<int> b) => b.every((c) => c >= 0x20 && c != 0x7F);

/// Names match the `error` strings in protocol/vectors.json.
enum BleError { empty, unknownKind, badLength, badField }

extension BleErrorCode on BleError {
  String get code => switch (this) {
    BleError.empty => 'EMPTY',
    BleError.unknownKind => 'UNKNOWN_KIND',
    BleError.badLength => 'BAD_LENGTH',
    BleError.badField => 'BAD_FIELD',
  };
}

class BleFormatException implements Exception {
  const BleFormatException(this.error);
  final BleError error;
  @override
  String toString() => 'BleFormatException(${error.code})';
}

/// 6-digit passkey lock (PROTOCOL.md §4.6).
const int maxPasskey = 999999;
const int passkeyOff = 0xFFFFFFFF;

abstract final class NameStatus {
  static const int ok = 0;
  static const int notOwner = 1;
}

abstract final class TxStatus {
  static const int sent = 0;
  static const int queueFull = 1;
  static const int invalid = 2;
  static const int radioError = 3;
}

sealed class BleMessage {
  const BleMessage();

  int get kind;

  /// Throws [BleFormatException].
  static BleMessage decode(Uint8List buf) {
    if (buf.isEmpty) throw const BleFormatException(BleError.empty);
    final b = Uint8List.sublistView(buf, 1);
    final n = b.length;
    void len(bool ok) {
      if (!ok) throw const BleFormatException(BleError.badLength);
    }

    void field(bool ok) {
      if (!ok) throw const BleFormatException(BleError.badField);
    }

    switch (buf[0]) {
      case BleSend.kindId:
        len(n >= 8 && n <= 8 + maxPayload);
        field(b[0] <= 15 && b[3] <= maxTtl);
        return BleSend(
          type: b[0],
          dst: readU16(b, 1),
          ttl: b[3],
          msgId: readU32(b, 4),
          payload: Uint8List.fromList(b.sublist(8)),
        );
      case BleGetInfo.kindId:
        len(n == 0);
        return const BleGetInfo();
      case BleGetPeers.kindId:
        len(n == 0);
        return const BleGetPeers();
      case BleSetTtl.kindId:
        len(n == 1);
        field(b[0] >= 1 && b[0] <= maxTtl);
        return BleSetTtl(b[0]);
      case BleSetName.kindId:
        len(n >= 4 && n <= 4 + maxBoardName);
        final owner = readU32(b, 0);
        final name = b.sublist(4);
        field(owner != 0 && boardNameBytesOk(name));
        return BleSetName(
          owner: owner,
          name: utf8.decode(name, allowMalformed: true),
        );
      case BleNodeName.kindId:
        len(n >= 5 && n <= 5 + maxBoardName);
        final name = b.sublist(5);
        field(boardNameBytesOk(name));
        return BleNodeName(
          status: b[0],
          owner: readU32(b, 1),
          name: utf8.decode(name, allowMalformed: true),
        );
      case BleGetStored.kindId:
        len(n == 0);
        return const BleGetStored();
      case BleSetPasskey.kindId:
        len(n == 8);
        final owner = readU32(b, 0);
        final key = readU32(b, 4);
        field(owner != 0 && (key <= maxPasskey || key == passkeyOff));
        return BleSetPasskey(owner: owner, passkey: key);
      case BleStored.kindId:
        len(n >= 3 + frameOverhead && n <= 3 + maxFrame);
        return BleStored(
          rssi: b[0].toSigned(8),
          ageS: readU16(b, 1),
          frame: Uint8List.fromList(b.sublist(3)),
        );
      case BleNodeSecurity.kindId:
        len(n == 3);
        field(b[1] <= 1);
        return BleNodeSecurity(
          status: b[0],
          passkeyOn: b[1] == 1,
          stored: b[2],
        );
      case BleRecv.kindId:
        len(n >= 1 + frameOverhead && n <= 1 + maxFrame);
        return BleRecv(
          rssi: b[0].toSigned(8),
          frame: Uint8List.fromList(b.sublist(1)),
        );
      case BleTxDone.kindId:
        len(n == 5);
        return BleTxDone(msgId: readU32(b, 0), status: b[4]);
      case BleNodeInfo.kindId:
        len(n >= 7 && n <= 7 + maxFwVersion);
        final ver = b.sublist(7);
        field(ver.every((c) => c >= 0x20 && c <= 0x7E));
        return BleNodeInfo(
          nodeId: readU16(b, 0),
          protoVer: b[2],
          defaultTtl: b[3],
          queueDepth: b[4],
          batteryMv: readU16(b, 5),
          fwVersion: String.fromCharCodes(ver),
        );
      case BlePeer.kindId:
        len(n >= 3 + frameOverhead && n <= 3 + maxFrame);
        return BlePeer(
          rssi: b[0].toSigned(8),
          ageS: readU16(b, 1),
          frame: Uint8List.fromList(b.sublist(3)),
        );
      default:
        throw const BleFormatException(BleError.unknownKind);
    }
  }

  /// Throws [ArgumentError] if a field is out of range.
  Uint8List encode() {
    final out = BytesBuilder(copy: false)..addByte(kind);
    _encodeBody(out);
    return out.toBytes();
  }

  void _encodeBody(BytesBuilder out);
}

// ---------------------------------------------------------------- phone -> node

class BleSend extends BleMessage {
  const BleSend({
    required this.type,
    required this.dst,
    required this.ttl,
    required this.msgId,
    required this.payload,
  });
  static const int kindId = 0x01;
  final int type;
  final int dst;
  final int ttl;
  final int msgId;
  final Uint8List payload;

  @override
  int get kind => kindId;

  @override
  void _encodeBody(BytesBuilder out) {
    _check(type, 0, 15, 'type');
    _check(ttl, 0, maxTtl, 'ttl');
    _check(dst, 0, 0xFFFF, 'dst');
    _check(msgId, 0, 0xFFFFFFFF, 'msgId');
    _check(payload.length, 0, maxPayload, 'payload length');
    out.addByte(type);
    writeU16(out, dst);
    out.addByte(ttl);
    writeU32(out, msgId);
    out.add(payload);
  }
}

class BleGetInfo extends BleMessage {
  const BleGetInfo();
  static const int kindId = 0x02;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {}
}

class BleGetPeers extends BleMessage {
  const BleGetPeers();
  static const int kindId = 0x03;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {}
}

class BleSetTtl extends BleMessage {
  const BleSetTtl(this.ttl);
  static const int kindId = 0x04;
  final int ttl;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(ttl, 1, maxTtl, 'ttl');
    out.addByte(ttl);
  }
}

/// Names the board (PROTOCOL.md §4.4). [owner] is the phone's user id;
/// an empty [name] clears the name and the owner.
class BleSetName extends BleMessage {
  const BleSetName({required this.owner, required this.name});
  static const int kindId = 0x05;
  final int owner;
  final String name;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(owner, 1, 0xFFFFFFFF, 'owner');
    final b = utf8.encode(name);
    if (b.length > maxBoardName || !boardNameBytesOk(b)) {
      throw ArgumentError.value(
        name,
        'name',
        'must be <=20 bytes of UTF-8 without control characters',
      );
    }
    writeU32(out, owner);
    out.add(b);
  }
}

/// Asks for the frames the board kept while no phone was connected
/// (PROTOCOL.md §4.5).
class BleGetStored extends BleMessage {
  const BleGetStored();
  static const int kindId = 0x06;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {}
}

/// Turns the passkey lock on ([passkey] 0–999999) or off ([passkeyOff]).
/// Owner only (PROTOCOL.md §4.6). The board restarts afterwards.
class BleSetPasskey extends BleMessage {
  const BleSetPasskey({required this.owner, required this.passkey});
  static const int kindId = 0x07;
  final int owner;
  final int passkey;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(owner, 1, 0xFFFFFFFF, 'owner');
    if (passkey != passkeyOff) _check(passkey, 0, maxPasskey, 'passkey');
    writeU32(out, owner);
    writeU32(out, passkey);
  }
}

// ---------------------------------------------------------------- node -> phone

class BleRecv extends BleMessage {
  const BleRecv({required this.rssi, required this.frame});
  static const int kindId = 0x81;
  final int rssi; // dBm, signed
  final Uint8List frame; // raw frame incl. CRC; decode with Frame.decode
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(rssi, -128, 127, 'rssi');
    _check(frame.length, frameOverhead, maxFrame, 'frame length');
    out
      ..addByte(rssi & 0xFF)
      ..add(frame);
  }
}

class BleTxDone extends BleMessage {
  const BleTxDone({required this.msgId, required this.status});
  static const int kindId = 0x82;
  final int msgId;
  final int status; // see TxStatus; other values reserved
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(msgId, 0, 0xFFFFFFFF, 'msgId');
    _check(status, 0, 255, 'status');
    writeU32(out, msgId);
    out.addByte(status);
  }
}

class BleNodeInfo extends BleMessage {
  const BleNodeInfo({
    required this.nodeId,
    required this.protoVer,
    required this.defaultTtl,
    required this.queueDepth,
    required this.batteryMv,
    required this.fwVersion,
  });
  static const int kindId = 0x83;
  final int nodeId;
  final int protoVer;
  final int defaultTtl;
  final int queueDepth;
  final int batteryMv; // 0 = unknown
  final String fwVersion;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(nodeId, 0, 0xFFFF, 'nodeId');
    _check(protoVer, 0, 255, 'protoVer');
    _check(defaultTtl, 0, 255, 'defaultTtl');
    _check(queueDepth, 0, 255, 'queueDepth');
    _check(batteryMv, 0, 0xFFFF, 'batteryMv');
    final v = fwVersion.codeUnits;
    if (v.length > maxFwVersion || v.any((c) => c < 0x20 || c > 0x7E)) {
      throw ArgumentError.value(
        fwVersion,
        'fwVersion',
        'must be <=16 printable ASCII chars',
      );
    }
    writeU16(out, nodeId);
    out.add([protoVer, defaultTtl, queueDepth]);
    writeU16(out, batteryMv);
    out.add(v);
  }
}

class BlePeer extends BleMessage {
  const BlePeer({required this.rssi, required this.ageS, required this.frame});
  static const int kindId = 0x84;
  final int rssi;
  final int ageS;
  final Uint8List frame; // ANNOUNCE frame; decode with Frame.decode
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(rssi, -128, 127, 'rssi');
    _check(ageS, 0, 0xFFFF, 'ageS');
    _check(frame.length, frameOverhead, maxFrame, 'frame length');
    out.addByte(rssi & 0xFF);
    writeU16(out, ageS);
    out.add(frame);
  }
}

/// The board's name and owner (PROTOCOL.md §4.4): after NODE_INFO, and the
/// answer to SET_NAME. [owner] 0 = nobody; empty [name] = no name.
class BleNodeName extends BleMessage {
  const BleNodeName({
    required this.status,
    required this.owner,
    required this.name,
  });
  static const int kindId = 0x85;
  final int status; // see NameStatus; others reserved
  final int owner;
  final String name;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(status, 0, 255, 'status');
    _check(owner, 0, 0xFFFFFFFF, 'owner');
    final b = utf8.encode(name);
    if (b.length > maxBoardName || !boardNameBytesOk(b)) {
      throw ArgumentError.value(
        name,
        'name',
        'must be <=20 bytes of UTF-8 without control characters',
      );
    }
    out.addByte(status);
    writeU32(out, owner);
    out.add(b);
  }
}

/// A frame the board kept while no phone was connected (PROTOCOL.md §4.5).
/// Same layout as [BlePeer]; handle it like [BleRecv], heard [ageS] ago.
class BleStored extends BleMessage {
  const BleStored({required this.rssi, required this.ageS, required this.frame});
  static const int kindId = 0x86;
  final int rssi;
  final int ageS;
  final Uint8List frame;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(rssi, -128, 127, 'rssi');
    _check(ageS, 0, 0xFFFF, 'ageS');
    _check(frame.length, frameOverhead, maxFrame, 'frame length');
    out.addByte(rssi & 0xFF);
    writeU16(out, ageS);
    out.add(frame);
  }
}

/// Passkey lock state and stored frames waiting (PROTOCOL.md §4.5–4.6).
class BleNodeSecurity extends BleMessage {
  const BleNodeSecurity({
    required this.status,
    required this.passkeyOn,
    required this.stored,
  });
  static const int kindId = 0x87;
  final int status; // NameStatus.ok / NameStatus.notOwner; others reserved
  final bool passkeyOn;
  final int stored;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(status, 0, 255, 'status');
    _check(stored, 0, 255, 'stored');
    out.add([status, passkeyOn ? 1 : 0, stored]);
  }
}

/// Cuts [name] to at most [maxBoardName] bytes of UTF-8 without splitting a
/// character, and drops control characters (PROTOCOL.md §4.4).
String fitBoardName(String name) {
  final out = StringBuffer();
  var bytes = 0;
  for (final r in name.trim().runes) {
    if (r < 0x20 || r == 0x7F) continue;
    final n = utf8.encode(String.fromCharCode(r)).length;
    if (bytes + n > maxBoardName) break;
    bytes += n;
    out.writeCharCode(r);
  }
  return out.toString().trim();
}

void _check(int v, int min, int max, String name) {
  if (v < min || v > max) {
    throw ArgumentError.value(v, name, 'must be $min..$max');
  }
}

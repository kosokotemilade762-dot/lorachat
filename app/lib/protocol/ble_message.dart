import 'dart:convert';
import 'dart:typed_data';

import 'crc16.dart';
import 'frame.dart';

/// BLE message codec (phone <-> node). Spec: protocol/PROTOCOL.md §4.
const int maxBleMessage = 244; // MTU 247 - 3
const int maxFwVersion = 16;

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

/// SET_RADIO / STATUS air-rate codes (PROTOCOL.md §6.1).
abstract final class AirRate {
  static const int kbps2_4 = 0;
  static const int kbps4_8 = 1;
  static const int kbps9_6 = 2;
  static const int kbps19_2 = 3;

  /// Bits per second for a code, or null if the code is unknown.
  static int? bps(int code) => switch (code) {
    kbps2_4 => 2400,
    kbps4_8 => 4800,
    kbps9_6 => 9600,
    kbps19_2 => 19200,
    _ => null,
  };

  /// Bits per second for a code on a given radio. On a RAK3172 the four codes
  /// are LoRa presets (PROTOCOL.md §6.1): SF9/125, SF8/125, SF7/125, SF7/250.
  static int? bpsFor(int radio, int code) => radio == RadioKind.rak3172
      ? switch (code) {
          0 => 1758,
          1 => 3125,
          2 => 5469,
          3 => 10938,
          _ => null,
        }
      : bps(code);
}

const int maxAirRateCode = AirRate.kbps19_2;

/// STATUS `radio` values.
abstract final class RadioKind {
  static const int e220 = 1;
  static const int rak3172 = 2;
}

abstract final class TxStatus {
  static const int sent = 0;
  static const int queueFull = 1;
  static const int invalid = 2;
  static const int radioError = 3;

  /// Image frame over the board's image budget; try again shortly.
  static const int rateLimited = 4;
}

/// Longest board name, in bytes of UTF-8 (PROTOCOL.md §4.1).
const int maxBoardName = 20;

bool _nameOk(List<int> b) => b.every((c) => c >= 0x20 && c != 0x7F);

Uint8List _nameBytes(String name) {
  final b = utf8.encode(name);
  if (b.length > maxBoardName || !_nameOk(b)) {
    throw ArgumentError.value(name, 'name', 'not a board name');
  }
  return b;
}

/// [name] as a board can keep it: no line breaks and such, and cut between
/// two characters if it is too long.
String fitBoardName(String name) {
  final out = StringBuffer();
  var size = 0;
  for (final r in name.trim().runes) {
    if (r < 0x20 || r == 0x7F) continue;
    final c = String.fromCharCode(r);
    size += utf8.encode(c).length;
    if (size > maxBoardName) break;
    out.write(c);
  }
  return out.toString().trim();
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
      case BleSetRadio.kindId:
        len(n == 1);
        field(b[0] <= maxAirRateCode);
        return BleSetRadio(b[0]);
      case BleGetStatus.kindId:
        len(n == 0);
        return const BleGetStatus();
      case BleSetPower.kindId:
        len(n == 1);
        final dbm = b[0].toSigned(8);
        field(dbm >= minTxPowerDbm && dbm <= maxTxPowerDbm);
        return BleSetPower(dbm);
      case BleSetName.kindId || BleNodeName.kindId:
        len(n <= maxBoardName);
        field(_nameOk(b));
        final name = utf8.decode(b, allowMalformed: true);
        return buf[0] == BleSetName.kindId
            ? BleSetName(name)
            : BleNodeName(name);
      case BleStatus.kindId:
        len(n == 7 || n == 16);
        final stats = n == 16;
        return BleStatus(
          queueDepth: b[0],
          imgQueued: b[1],
          radio: b[2],
          airRate: b[3],
          maxFrame: b[4],
          airtimeMs: readU16(b, 5),
          txPower: stats ? b[7].toSigned(8) : null,
          txCount: stats ? readU32(b, 8) : null,
          airS: stats ? readU32(b, 12) : null,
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
      case BleStored.kindId:
        len(n >= 3 + frameOverhead && n <= 3 + maxFrame);
        return BleStored(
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

/// Names the board; empty takes the name away (DECISIONS #115).
class BleSetName extends BleMessage {
  const BleSetName(this.name);
  static const int kindId = 0x08;
  final String name;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) => out.add(_nameBytes(name));
}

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

/// Switch the board's air rate (all boards in a mesh must match). The node answers STATUS.
class BleSetRadio extends BleMessage {
  const BleSetRadio(this.airRate);
  static const int kindId = 0x05;
  final int airRate; // see AirRate
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(airRate, 0, maxAirRateCode, 'airRate');
    out.addByte(airRate);
  }
}

/// SET_POWER range (dBm), PROTOCOL.md §4.1 (fix 8).
const int minTxPowerDbm = 5;
const int maxTxPowerDbm = 22;

/// Phone -> node: set the radio's TX power (fix 8). Answered with STATUS.
class BleSetPower extends BleMessage {
  const BleSetPower(this.dbm);
  static const int kindId = 0x07;
  final int dbm;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    _check(dbm, minTxPowerDbm, maxTxPowerDbm, 'dbm');
    out.addByte(dbm);
  }
}

class BleGetStatus extends BleMessage {
  const BleGetStatus();
  static const int kindId = 0x06;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {}
}

// ---------------------------------------------------------------- node -> phone

/// The board's name, or empty if it has none.
class BleNodeName extends BleMessage {
  const BleNodeName(this.name);
  static const int kindId = 0x87;
  final String name;
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) => out.add(_nameBytes(name));
}

/// How busy the board is and how fast its radio is (PROTOCOL.md §4.2).
class BleStatus extends BleMessage {
  const BleStatus({
    required this.queueDepth,
    required this.imgQueued,
    required this.radio,
    required this.airRate,
    required this.maxFrame,
    required this.airtimeMs,
    this.txPower,
    this.txCount,
    this.airS,
  });
  static const int kindId = 0x85;

  /// Firmware 0.6+ (16-byte body, fix 8); null from older firmware.
  final int? txPower; // dBm
  final int? txCount; // frames transmitted since power-on
  final int? airS; // seconds on air since power-on
  bool get hasTxStats => txPower != null;
  final int queueDepth; // frames waiting to be sent
  final int imgQueued; // how many of them are IMG_* frames
  final int radio; // see RadioKind; others reserved
  final int airRate; // see AirRate; others mean "unknown"
  final int maxFrame; // largest frame in bytes
  final int airtimeMs; // airtime of one maxFrame frame
  @override
  int get kind => kindId;
  @override
  void _encodeBody(BytesBuilder out) {
    for (final (v, n) in [
      (queueDepth, 'queueDepth'),
      (imgQueued, 'imgQueued'),
      (radio, 'radio'),
      (airRate, 'airRate'),
      (maxFrame, 'maxFrame'),
    ]) {
      _check(v, 0, 255, n);
    }
    _check(airtimeMs, 0, 0xFFFF, 'airtimeMs');
    out.add([queueDepth, imgQueued, radio, airRate, maxFrame]);
    writeU16(out, airtimeMs);
    if (txPower == null && txCount == null && airS == null) return;
    if (txPower == null || txCount == null || airS == null) {
      throw ArgumentError('txPower, txCount and airS go together');
    }
    _check(txPower!, -128, 127, 'txPower');
    _check(txCount!, 0, 0xFFFFFFFF, 'txCount');
    _check(airS!, 0, 0xFFFFFFFF, 'airS');
    out.addByte(txPower! & 0xFF);
    writeU32(out, txCount!);
    writeU32(out, airS!);
  }
}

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

/// A frame from the board inbox: heard [ageS] seconds ago while no phone was
/// connected (PROTOCOL.md §4.2). Same layout as [BlePeer].
class BleStored extends BleMessage {
  const BleStored({
    required this.rssi,
    required this.ageS,
    required this.frame,
  });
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

void _check(int v, int min, int max, String name) {
  if (v < min || v > max) {
    throw ArgumentError.value(v, name, 'must be $min..$max');
  }
}

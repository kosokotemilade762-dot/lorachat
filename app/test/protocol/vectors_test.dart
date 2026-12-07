// Runs the Dart codecs against the shared golden vectors (protocol/vectors.json).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/crc16.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/payloads.dart';

Uint8List unhex(String s) => Uint8List.fromList([
  for (var i = 0; i + 1 < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  // `flutter test` runs with the app/ folder as the working directory.
  final vectors = jsonDecode(
    File('../protocol/vectors.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  List<Map<String, dynamic>> list(String section, String part) =>
      (vectors[section][part] as List).cast<Map<String, dynamic>>();

  test('protocol version matches', () {
    expect(vectors['protocol_version'], protocolVersion);
  });

  group('crc16', () {
    for (final v in (vectors['crc16'] as List).cast<Map<String, dynamic>>()) {
      test(v['name'], () => expect(crc16(unhex(v['input_hex'])), v['crc']));
    }
  });

  group('frames valid', () {
    for (final v in list('frames', 'valid')) {
      test(v['name'], () {
        final f = v['fields'] as Map<String, dynamic>;
        final fr = Frame.decode(unhex(v['hex']));
        expect(fr.type, f['type']);
        expect(fr.ttl, f['ttl']);
        expect(fr.flags, f['flags']);
        expect(fr.src, f['src']);
        expect(fr.dst, f['dst']);
        expect(fr.msgId, f['msg_id']);
        expect(hex(fr.payload), f['payload_hex']);
        final built = Frame(
          type: f['type'],
          ttl: f['ttl'],
          flags: f['flags'],
          src: f['src'],
          dst: f['dst'],
          msgId: f['msg_id'],
          payload: unhex(f['payload_hex']),
        );
        expect(hex(built.encode()), v['hex']);
      });
    }
  });

  group('frames invalid', () {
    for (final v in list('frames', 'invalid')) {
      test(v['name'], () {
        expect(
          () => Frame.decode(unhex(v['hex'])),
          throwsA(
            isA<FrameFormatException>().having(
              (e) => e.error.code,
              'error',
              v['error'],
            ),
          ),
        );
      });
    }
  });

  group('ble valid', () {
    for (final v in list('ble', 'valid')) {
      test(v['name'], () {
        final m = v['msg'] as Map<String, dynamic>;
        final msg = BleMessage.decode(unhex(v['hex']));
        final BleMessage built = switch (m['kind']) {
          'SEND' => BleSend(
            type: m['type'],
            dst: m['dst'],
            ttl: m['ttl'],
            msgId: m['msg_id'],
            payload: unhex(m['payload_hex']),
          ),
          'GET_INFO' => const BleGetInfo(),
          'GET_PEERS' => const BleGetPeers(),
          'SET_TTL' => BleSetTtl(m['ttl']),
          'RECV' => BleRecv(rssi: m['rssi'], frame: unhex(m['frame_hex'])),
          'TX_DONE' => BleTxDone(msgId: m['msg_id'], status: m['status']),
          'NODE_INFO' => BleNodeInfo(
            nodeId: m['node_id'],
            protoVer: m['proto_ver'],
            defaultTtl: m['default_ttl'],
            queueDepth: m['queue_depth'],
            batteryMv: m['battery_mv'],
            fwVersion: m['fw_version'],
          ),
          'SET_NAME' => BleSetName(owner: m['owner'], name: m['name']),
          'NODE_NAME' => BleNodeName(
            status: m['status'],
            owner: m['owner'],
            name: m['name'],
          ),
          'GET_STORED' => const BleGetStored(),
          'SET_PASSKEY' => BleSetPasskey(
            owner: m['owner'],
            passkey: m['passkey'],
          ),
          'STORED' => BleStored(
            rssi: m['rssi'],
            ageS: m['age_s'],
            frame: unhex(m['frame_hex']),
          ),
          'NODE_SECURITY' => BleNodeSecurity(
            status: m['status'],
            passkeyOn: m['passkey_on'] == 1,
            stored: m['stored'],
          ),
          'PEER' => BlePeer(
            rssi: m['rssi'],
            ageS: m['age_s'],
            frame: unhex(m['frame_hex']),
          ),
          _ => throw StateError('unknown kind ${m['kind']}'),
        };
        expect(msg.runtimeType, built.runtimeType);
        switch (msg) {
          case BleSend s:
            expect(
              [s.type, s.dst, s.ttl, s.msgId, hex(s.payload)],
              [m['type'], m['dst'], m['ttl'], m['msg_id'], m['payload_hex']],
            );
          case BleGetInfo() || BleGetPeers() || BleGetStored():
            break;
          case BleSetPasskey k:
            expect([k.owner, k.passkey], [m['owner'], m['passkey']]);
          case BleStored st:
            expect(
              [st.rssi, st.ageS, hex(st.frame)],
              [m['rssi'], m['age_s'], m['frame_hex']],
            );
          case BleNodeSecurity sec:
            expect(
              [sec.status, sec.passkeyOn ? 1 : 0, sec.stored],
              [m['status'], m['passkey_on'], m['stored']],
            );
          case BleSetTtl s:
            expect(s.ttl, m['ttl']);
          case BleRecv r:
            expect([r.rssi, hex(r.frame)], [m['rssi'], m['frame_hex']]);
          case BleTxDone t:
            expect([t.msgId, t.status], [m['msg_id'], m['status']]);
          case BleNodeInfo i:
            expect(
              [
                i.nodeId,
                i.protoVer,
                i.defaultTtl,
                i.queueDepth,
                i.batteryMv,
                i.fwVersion,
              ],
              [
                m['node_id'],
                m['proto_ver'],
                m['default_ttl'],
                m['queue_depth'],
                m['battery_mv'],
                m['fw_version'],
              ],
            );
          case BleSetName n:
            expect([n.owner, n.name], [m['owner'], m['name']]);
          case BleNodeName n:
            expect(
              [n.status, n.owner, n.name],
              [m['status'], m['owner'], m['name']],
            );
          case BlePeer p:
            expect(
              [p.rssi, p.ageS, hex(p.frame)],
              [m['rssi'], m['age_s'], m['frame_hex']],
            );
        }
        expect(hex(built.encode()), v['hex']);
      });
    }
  });

  group('ble invalid', () {
    for (final v in list('ble', 'invalid')) {
      test(v['name'], () {
        expect(
          () => BleMessage.decode(unhex(v['hex'])),
          throwsA(
            isA<BleFormatException>().having(
              (e) => e.error.code,
              'error',
              v['error'],
            ),
          ),
        );
      });
    }
  });

  group('payloads valid', () {
    for (final v in list('payloads', 'valid')) {
      test(v['name'], () {
        final f = v['fields'] as Map<String, dynamic>;
        final raw = unhex(v['hex']);
        final Uint8List reencoded;
        switch (v['frame_type']) {
          case 'ANNOUNCE':
            final p = AnnouncePayload.decode(raw);
            expect(
              [hex(p.publicKey), p.nickname],
              [f['public_key_hex'], f['nickname']],
            );
            reencoded = AnnouncePayload(
              publicKey: unhex(f['public_key_hex']),
              nickname: f['nickname'],
            ).encode();
          case 'ROOM_MSG':
            final p = RoomMsgPayload.decode(raw);
            expect(
              [p.roomTag, hex(p.nonce), hex(p.ciphertext)],
              [f['room_tag'], f['nonce_hex'], f['ciphertext_hex']],
            );
            reencoded = RoomMsgPayload(
              roomTag: f['room_tag'],
              nonce: unhex(f['nonce_hex']),
              ciphertext: unhex(f['ciphertext_hex']),
            ).encode();
          case 'DM':
            final p = DmPayload.decode(raw);
            expect(
              [p.toUser, hex(p.nonce), hex(p.ciphertext)],
              [f['to_user'], f['nonce_hex'], f['ciphertext_hex']],
            );
            reencoded = DmPayload(
              toUser: f['to_user'],
              nonce: unhex(f['nonce_hex']),
              ciphertext: unhex(f['ciphertext_hex']),
            ).encode();
          case 'DM_ACK':
            final p = DmAckPayload.decode(raw);
            expect(
              [p.toUser, p.ackedMsgId, hex(p.mac)],
              [f['to_user'], f['acked_msg_id'], f['mac_hex']],
            );
            reencoded = DmAckPayload(
              toUser: f['to_user'],
              ackedMsgId: f['acked_msg_id'],
              mac: unhex(f['mac_hex']),
            ).encode();
          case 'PING':
            expect(PingPayload.decode(raw).replyTo, f['reply_to']);
            reencoded = PingPayload(replyTo: f['reply_to']).encode();
          case 'INNER' when f['location'] != null || f['sos'] != null:
            final p = InnerPlaintext.decode(raw);
            expect(
              [p.sender, p.sentAt, p.text],
              [f['sender'], f['sent_at'], f['text']],
            );
            final loc = f['location'] as Map<String, dynamic>?;
            if (loc != null) {
              final l = p.location!;
              expect(
                [l.latE7, l.lonE7, l.accuracy, l.mode.index, l.minutesLeft],
                [
                  loc['lat_e7'],
                  loc['lon_e7'],
                  loc['accuracy'],
                  loc['mode'],
                  loc['minutes_left'],
                ],
              );
              reencoded = InnerPlaintext.location(
                sender: f['sender'],
                sentAt: f['sent_at'],
                location: LocationBody(
                  latE7: loc['lat_e7'],
                  lonE7: loc['lon_e7'],
                  accuracy: loc['accuracy'],
                  mode: LocationMode.values[loc['mode']],
                  minutesLeft: loc['minutes_left'],
                ),
              ).encode();
            } else {
              final sos = f['sos'] as Map<String, dynamic>;
              final b = p.sos!;
              expect(
                [b.latE7, b.lonE7, b.accuracy, b.active],
                [
                  sos['lat_e7'],
                  sos['lon_e7'],
                  sos['accuracy'],
                  sos['state'] == 1,
                ],
              );
              reencoded = InnerPlaintext.sos(
                sender: f['sender'],
                sentAt: f['sent_at'],
                sos: SosBody(
                  latE7: sos['lat_e7'],
                  lonE7: sos['lon_e7'],
                  accuracy: sos['accuracy'],
                  active: sos['state'] == 1,
                ),
                note: f['text'],
              ).encode();
            }
          case 'INNER':
            final p = InnerPlaintext.decode(raw);
            expect(
              [p.sender, p.sentAt, p.text, p.replyTo, p.reactsTo, p.reaction],
              [
                f['sender'],
                f['sent_at'],
                f['text'],
                f['reply_to'],
                f['reacts_to'],
                f['reaction'],
              ],
            );
            reencoded = f['reacts_to'] != null
                ? InnerPlaintext.reaction(
                    sender: f['sender'],
                    sentAt: f['sent_at'],
                    reactsTo: f['reacts_to'],
                    reaction: f['reaction'],
                  ).encode()
                : InnerPlaintext(
                    sender: f['sender'],
                    sentAt: f['sent_at'],
                    text: f['text'],
                    replyTo: f['reply_to'],
                  ).encode();
          default:
            throw StateError('unknown frame_type ${v['frame_type']}');
        }
        expect(hex(reencoded), v['hex']);
      });
    }
  });

  group('payloads invalid', () {
    for (final v in list('payloads', 'invalid')) {
      test(v['name'], () {
        final raw = unhex(v['hex']);
        final decode = switch (v['frame_type']) {
          'ANNOUNCE' => AnnouncePayload.decode,
          'ROOM_MSG' => RoomMsgPayload.decode,
          'DM' => DmPayload.decode,
          'DM_ACK' => DmAckPayload.decode,
          'PING' => PingPayload.decode,
          'INNER' => InnerPlaintext.decode,
          _ => throw StateError('unknown frame_type ${v['frame_type']}'),
        };
        expect(() => decode(raw), throwsA(isA<PayloadFormatException>()));
      });
    }
  });

  test('fitBoardName cuts to 20 bytes on a character boundary', () {
    expect(fitBoardName("  Temi's board  "), "Temi's board");
    expect(utf8.encode(fitBoardName('🎶' * 10)).length, 20);
    expect(fitBoardName('🎶' * 10), '🎶' * 5);
    expect(fitBoardName('ab\ncd'), 'abcd');
    expect(utf8.encode(fitBoardName('é' * 15)).length, 20);
  });
}

// Runs the Dart codecs against the shared golden vectors (protocol/vectors.json).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/protocol/ble_message.dart';
import 'package:lorachat/protocol/bridge_payload.dart';
import 'package:lorachat/protocol/crc16.dart';
import 'package:lorachat/protocol/frame.dart';
import 'package:lorachat/protocol/image_payloads.dart';
import 'package:lorachat/protocol/location_list.dart';
import 'package:lorachat/protocol/payloads.dart';
import 'package:lorachat/protocol/phone_message.dart';

import '../support/vectors.dart';

void main() {
  final vectors = loadVectors();
  List<Json> list(String section, String part) =>
      vectors.obj(section).objs(part);

  test('protocol version matches', () {
    expect(vectors['protocol_version'], protocolVersion);
  });

  group('crc16', () {
    for (final v in vectors.objs('crc16')) {
      test(
        v.at('name'),
        () => expect(crc16(unhex(v.at('input_hex'))), v['crc']),
      );
    }
  });

  group('frames valid', () {
    for (final v in list('frames', 'valid')) {
      test(v.at('name'), () {
        final f = v['fields'] as Json;
        final fr = Frame.decode(unhex(v.at('hex')));
        expect(fr.type, f['type']);
        expect(fr.ttl, f['ttl']);
        expect(fr.flags, f['flags']);
        expect(fr.src, f['src']);
        expect(fr.dst, f['dst']);
        expect(fr.msgId, f['msg_id']);
        expect(hex(fr.payload), f['payload_hex']);
        final built = Frame(
          type: f.at('type'),
          ttl: f.at('ttl'),
          flags: f.at('flags'),
          src: f.at('src'),
          dst: f.at('dst'),
          msgId: f.at('msg_id'),
          payload: unhex(f.at('payload_hex')),
        );
        expect(hex(built.encode()), v['hex']);
      });
    }
  });

  group('frames invalid', () {
    for (final v in list('frames', 'invalid')) {
      test(v.at('name'), () {
        expect(
          () => Frame.decode(unhex(v.at('hex'))),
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
      test(v.at('name'), () {
        final m = v['msg'] as Json;
        final msg = BleMessage.decode(unhex(v.at('hex')));
        final BleMessage built = switch (m['kind']) {
          'SEND' => BleSend(
            type: m.at('type'),
            dst: m.at('dst'),
            ttl: m.at('ttl'),
            msgId: m.at('msg_id'),
            payload: unhex(m.at('payload_hex')),
          ),
          'GET_INFO' => const BleGetInfo(),
          'GET_PEERS' => const BleGetPeers(),
          'SET_TTL' => BleSetTtl(m.at('ttl')),
          'RECV' => BleRecv(
            rssi: m.at('rssi'),
            frame: unhex(m.at('frame_hex')),
          ),
          'TX_DONE' => BleTxDone(msgId: m.at('msg_id'), status: m.at('status')),
          'NODE_INFO' => BleNodeInfo(
            nodeId: m.at('node_id'),
            protoVer: m.at('proto_ver'),
            defaultTtl: m.at('default_ttl'),
            queueDepth: m.at('queue_depth'),
            batteryMv: m.at('battery_mv'),
            fwVersion: m.at('fw_version'),
          ),
          'SET_RADIO' => BleSetRadio(m.at('air_rate')),
          'GET_STATUS' => const BleGetStatus(),
          'SET_POWER' => BleSetPower(m.at('tx_power')),
          'SET_NAME' => BleSetName(m.at('name')),
          'NODE_NAME' => BleNodeName(m.at('name')),
          'STATUS' => BleStatus(
            queueDepth: m.at('queue_depth'),
            imgQueued: m.at('img_queued'),
            radio: m.at('radio'),
            airRate: m.at('air_rate'),
            maxFrame: m.at('max_frame'),
            airtimeMs: m.at('airtime_ms'),
            txPower: m.at('tx_power'),
            txCount: m.at('tx_count'),
            airS: m.at('air_s'),
          ),
          'PEER' => BlePeer(
            rssi: m.at('rssi'),
            ageS: m.at('age_s'),
            frame: unhex(m.at('frame_hex')),
          ),
          'STORED' => BleStored(
            rssi: m.at('rssi'),
            ageS: m.at('age_s'),
            frame: unhex(m.at('frame_hex')),
          ),
          _ => throw StateError('unknown kind ${m['kind']}'),
        };
        expect(msg.runtimeType, built.runtimeType);
        switch (msg) {
          case final BleSend s:
            expect(
              [s.type, s.dst, s.ttl, s.msgId, hex(s.payload)],
              [m['type'], m['dst'], m['ttl'], m['msg_id'], m['payload_hex']],
            );
          case BleGetInfo() || BleGetPeers() || BleGetStatus():
            break;
          case final BleSetRadio r:
            expect(r.airRate, m['air_rate']);
          case final BleSetPower p:
            expect(p.dbm, m['tx_power']);
          case BleSetName(:final name) || BleNodeName(:final name):
            expect(name, m['name']);
          case final BleStatus s:
            expect(
              [
                s.queueDepth,
                s.imgQueued,
                s.radio,
                s.airRate,
                s.maxFrame,
                s.airtimeMs,
                s.txPower,
                s.txCount,
                s.airS,
              ],
              [
                m['queue_depth'],
                m['img_queued'],
                m['radio'],
                m['air_rate'],
                m['max_frame'],
                m['airtime_ms'],
                m['tx_power'],
                m['tx_count'],
                m['air_s'],
              ],
            );
          case final BleSetTtl s:
            expect(s.ttl, m['ttl']);
          case final BleRecv r:
            expect([r.rssi, hex(r.frame)], [m['rssi'], m['frame_hex']]);
          case final BleTxDone t:
            expect([t.msgId, t.status], [m['msg_id'], m['status']]);
          case final BleNodeInfo i:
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
          case final BlePeer p:
            expect(
              [p.rssi, p.ageS, hex(p.frame)],
              [m['rssi'], m['age_s'], m['frame_hex']],
            );
          case final BleStored p:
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
      test(v.at('name'), () {
        expect(
          () => BleMessage.decode(unhex(v.at('hex'))),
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
      test(v.at('name'), () {
        final f = v['fields'] as Json;
        final raw = unhex(v.at('hex'));
        final Uint8List reencoded;
        switch (v['frame_type']) {
          case 'ANNOUNCE':
            final p = AnnouncePayload.decode(raw);
            expect(
              [hex(p.publicKey), p.nickname],
              [f['public_key_hex'], f['nickname']],
            );
            reencoded = AnnouncePayload(
              publicKey: unhex(f.at('public_key_hex')),
              nickname: f.at('nickname'),
            ).encode();
          case 'ROOM_MSG':
            final p = RoomMsgPayload.decode(raw);
            expect(
              [p.roomTag, hex(p.nonce), hex(p.ciphertext)],
              [f['room_tag'], f['nonce_hex'], f['ciphertext_hex']],
            );
            reencoded = RoomMsgPayload(
              roomTag: f.at('room_tag'),
              nonce: unhex(f.at('nonce_hex')),
              ciphertext: unhex(f.at('ciphertext_hex')),
            ).encode();
          case 'DM':
            final p = DmPayload.decode(raw);
            expect(
              [p.toUser, hex(p.nonce), hex(p.ciphertext)],
              [f['to_user'], f['nonce_hex'], f['ciphertext_hex']],
            );
            reencoded = DmPayload(
              toUser: f.at('to_user'),
              nonce: unhex(f.at('nonce_hex')),
              ciphertext: unhex(f.at('ciphertext_hex')),
            ).encode();
          case 'ROOM_ACK':
            final p = RoomAckPayload.decode(raw);
            expect(
              [p.roomTag, p.ackedSrc, p.ackedMsgId, hex(p.mac)],
              [f['room_tag'], f['acked_src'], f['acked_msg_id'], f['mac_hex']],
            );
            reencoded = RoomAckPayload(
              roomTag: f.at('room_tag'),
              ackedSrc: f.at('acked_src'),
              ackedMsgId: f.at('acked_msg_id'),
              mac: unhex(f.at('mac_hex')),
            ).encode();
          case 'DM_ACK':
            final p = DmAckPayload.decode(raw);
            expect(
              [p.toUser, p.ackedMsgId, hex(p.mac)],
              [f['to_user'], f['acked_msg_id'], f['mac_hex']],
            );
            reencoded = DmAckPayload(
              toUser: f.at('to_user'),
              ackedMsgId: f.at('acked_msg_id'),
              mac: unhex(f.at('mac_hex')),
            ).encode();
          case 'IMG_OFFER':
            final p = ImgOfferPayload.decode(raw);
            expect(
              [p.toUser, hex(p.nonce), hex(p.ciphertext)],
              [f['to_user'], f['nonce_hex'], f['ciphertext_hex']],
            );
            reencoded = ImgOfferPayload(
              toUser: f.at('to_user'),
              nonce: unhex(f.at('nonce_hex')),
              ciphertext: unhex(f.at('ciphertext_hex')),
            ).encode();
          case 'IMG_CHUNK':
            final p = ImgChunkPayload.decode(raw);
            expect(
              [p.imgId, p.idx, hex(p.ciphertext)],
              [f['img_id'], f['idx'], f['ciphertext_hex']],
            );
            reencoded = ImgChunkPayload(
              imgId: f.at('img_id'),
              idx: f.at('idx'),
              ciphertext: unhex(f.at('ciphertext_hex')),
            ).encode();
          case 'IMG_REQ':
            final p = ImgReqPayload.decode(raw);
            expect(
              [p.toUser, p.imgId, hex(p.bitmap), hex(p.mac)],
              [f['to_user'], f['img_id'], f['bitmap_hex'], f['mac_hex']],
            );
            reencoded = ImgReqPayload(
              toUser: f.at('to_user'),
              imgId: f.at('img_id'),
              bitmap: unhex(f.at('bitmap_hex')),
              mac: unhex(f.at('mac_hex')),
            ).encode();
          case 'IMG_INNER':
            final p = ImageOfferInner.decode(raw);
            expect(
              [
                p.sender,
                p.sentAt,
                p.imgId,
                hex(p.keySalt),
                p.size,
                p.chunks,
                hex(p.hash8),
                p.mime,
                p.width,
                p.height,
                hex(p.chunk0),
              ],
              [
                f['sender'],
                f['sent_at'],
                f['img_id'],
                f['key_salt_hex'],
                f['size'],
                f['chunks'],
                f['hash8_hex'],
                f['mime'],
                f['width'],
                f['height'],
                f['chunk0_hex'],
              ],
            );
            reencoded = ImageOfferInner(
              sender: f.at('sender'),
              sentAt: f.at('sent_at'),
              imgId: f.at('img_id'),
              keySalt: unhex(f.at('key_salt_hex')),
              size: f.at('size'),
              hash8: unhex(f.at('hash8_hex')),
              mime: f.at('mime'),
              width: f.at('width'),
              height: f.at('height'),
              chunk0: unhex(f.at('chunk0_hex')),
            ).encode();
          case 'PING':
            expect(PingPayload.decode(raw).replyTo, f['reply_to']);
            reencoded = PingPayload(replyTo: f.at('reply_to')).encode();
          case 'INNER_EXT':
            final p = InnerPlaintext.decode(raw);
            expect([p.sender, p.sentAt], [f['sender'], f['sent_at']]);
            if (f['ext'] == 'rich') {
              expect(
                [
                  p.urgent ? MessageEffect.urgentCode : p.effect,
                  p.timer,
                  p.text,
                  p.replyTo,
                ],
                [f['effect'], f['timer'], f['text'], f['reply_to']],
              );
              reencoded = InnerPlaintext(
                sender: f.at('sender'),
                sentAt: f.at('sent_at'),
                text: f.at('text'),
                replyTo: f.at('reply_to'),
                urgent: f['effect'] == MessageEffect.urgentCode,
                effect: f['effect'] == MessageEffect.urgentCode
                    ? 0
                    : f.at<int>('effect'),
                timer: f.at('timer'),
              ).encode();
              break;
            }
            final ExtBody want = switch (f['ext'] as String) {
              'pin' => PinBody(ref: f.at('ref'), on: f.at('on')),
              'timer' => TimerBody(f.at('timer')),
              'poll' => PollBody(
                question: f.at('question'),
                choices: (f['choices'] as List).cast<String>(),
              ),
              'vote' => VoteBody(poll: f.at('poll'), choice: f.at('choice')),
              'close' => PollCloseBody(
                poll: f.at('poll'),
                counts: (f['counts'] as List).cast<int>(),
              ),
              'group_sos' => GroupSosBody(
                sosId: f.at('sos_id'),
                sos: SosBody(
                  latE7: f.at('lat_e7'),
                  lonE7: f.at('lon_e7'),
                  accuracy: f.at('accuracy'),
                  active: f['state'] == 1,
                ),
                type: f.at('type'),
                note: f.at('note'),
              ),
              'seen' => SosSeenBody(
                toUser: f.at('to_user'),
                sosId: f.at('sos_id'),
              ),
              'profile_req' => ProfileReqBody(
                code: unhex(f.at('code_hex')),
                haveVersion: f.at('have_version'),
                wantPic: f.at('want_pic'),
              ),
              'profile' => ProfileBody(
                version: f.at('version'),
                avatar: f.at('avatar'),
                pic: f.at('pic'),
                bio: f.at('bio'),
              ),
              'find' => FindReqBody(f.at('to_user')),
              'place' => PlaceBody(
                id: f.at('id'),
                by: f.at('by'),
                at: f.at('at'),
                latE7: f.at('lat_e7'),
                lonE7: f.at('lon_e7'),
                type: f.at('type'),
                here: f.at('here'),
                meetAt: f.at('meet_at'),
                name: f.at('label'),
              ),
              'places_req' => PlacesReqBody([
                for (final [id as int, at as int, by as int]
                    in (f['versions'] as List).cast<List<Object?>>())
                  placeVersionHash(id: id, at: at, by: by),
              ]),
              'hist_req' => HistReqBody(
                f.at<List<dynamic>>('msg_ids').cast<int>().map(messageCode).toList(),
                oldestS: f.at('oldest_s'),
              ),
              'hist_msg' => HistMsgBody(
                fromUser: f.at('from_user'),
                msgId: f.at('msg_id'),
                sentAt: f.at('orig_sent_at'),
                text: f.at('body'),
              ),
              'photo_info' => PhotoInfoBody(
                offerMsgId: f.at('offer_msg_id'),
                keySalt: unhex(f.at('key_salt_hex')),
                size: f.at('size'),
                hash: unhex(f.at('hash_hex')),
                width: f.at('width'),
                height: f.at('height'),
              ),
              final x => fail('unknown ext $x'),
            };
            expect(p.ext!.toString(), want.toString());
            reencoded = InnerPlaintext.extended(
              sender: f.at('sender'),
              sentAt: f.at('sent_at'),
              ext: want,
            ).encode();
          case 'INNER' when f['location'] != null || f['sos'] != null:
            final p = InnerPlaintext.decode(raw);
            expect(
              [p.sender, p.sentAt, p.text],
              [f['sender'], f['sent_at'], f['text']],
            );
            final loc = f['location'] as Json?;
            if (loc != null) {
              final l = p.location!;
              expect(
                [
                  l.latE7,
                  l.lonE7,
                  l.accuracy,
                  l.mode.index,
                  l.minutesLeft,
                  l.untilStopped,
                ],
                [
                  loc['lat_e7'],
                  loc['lon_e7'],
                  loc['accuracy'],
                  loc['mode'],
                  loc['minutes_left'],
                  loc['until_stopped'] ?? false,
                ],
              );
              reencoded = InnerPlaintext.location(
                sender: f.at('sender'),
                sentAt: f.at('sent_at'),
                location: LocationBody(
                  latE7: loc.at('lat_e7'),
                  lonE7: loc.at('lon_e7'),
                  accuracy: loc.at('accuracy'),
                  mode: LocationMode.values[loc.at('mode')],
                  minutesLeft: loc.at('minutes_left'),
                ),
              ).encode();
            } else {
              final sos = f['sos'] as Json;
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
                sender: f.at('sender'),
                sentAt: f.at('sent_at'),
                sos: SosBody(
                  latE7: sos.at('lat_e7'),
                  lonE7: sos.at('lon_e7'),
                  accuracy: sos.at('accuracy'),
                  active: sos['state'] == 1,
                ),
                note: f.at('text'),
              ).encode();
            }
          case 'INNER':
            final p = InnerPlaintext.decode(raw);
            expect(
              [
                p.sender,
                p.sentAt,
                p.text,
                p.replyTo,
                p.reactsTo,
                p.reaction,
                p.urgent,
              ],
              [
                f['sender'],
                f['sent_at'],
                f['text'],
                f['reply_to'],
                f['reacts_to'],
                f['reaction'],
                f['urgent'] ?? false,
              ],
            );
            reencoded = f['reacts_to'] != null
                ? InnerPlaintext.reaction(
                    sender: f.at('sender'),
                    sentAt: f.at('sent_at'),
                    reactsTo: f.at('reacts_to'),
                    reaction: f.at('reaction'),
                  ).encode()
                : InnerPlaintext(
                    sender: f.at('sender'),
                    sentAt: f.at('sent_at'),
                    text: f.at('text'),
                    replyTo: f.at('reply_to'),
                    urgent: f.at('urgent') ?? false,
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
      test(v.at('name'), () {
        final raw = unhex(v.at('hex'));
        final decode = switch (v['frame_type']) {
          'ANNOUNCE' => AnnouncePayload.decode,
          'ROOM_MSG' => RoomMsgPayload.decode,
          'DM' => DmPayload.decode,
          'DM_ACK' => DmAckPayload.decode,
          'ROOM_ACK' => RoomAckPayload.decode,
          'PING' => PingPayload.decode,
          'INNER' => InnerPlaintext.decode,
          'IMG_OFFER' => ImgOfferPayload.decode,
          'IMG_CHUNK' => ImgChunkPayload.decode,
          'IMG_REQ' => ImgReqPayload.decode,
          'IMG_INNER' => ImageOfferInner.decode,
          _ => throw StateError('unknown frame_type ${v['frame_type']}'),
        };
        expect(() => decode(raw), throwsA(isA<PayloadFormatException>()));
      });
    }
  });

  // Phone <-> phone Bluetooth messages (PROTOCOL.md §7).
  test('phone messages', () {
    final v = loadVectors().obj('phone');
    for (final p in v.objs('phone_ids')) {
      expect(phoneIdOf(p.at('user_id')), p['phone_id']);
    }
    final hello = v.obj('hello');
    expect(hex(PhoneHello(hello.at('user_id')).encode()), hello['hex']);
    expect(
      (PhoneMessage.decode(unhex(hello.at('hex')))! as PhoneHello).userId,
      hello['user_id'],
    );
    final frame = v.obj('frame');
    final whole = unhex(frame.at('hex'));
    expect(hex(PhoneFrame(unhex(frame.at('frame_hex'))).encode()), hex(whole));
    expect(
      hex((PhoneMessage.decode(whole)! as PhoneFrame).raw),
      frame['frame_hex'],
    );
    expect(hex(const PhoneBye().encode()), v.obj('bye')['hex']);
    expect(PhoneMessage.decode(unhex('03')), isA<PhoneBye>());
    for (final bad in v.objs('invalid')) {
      expect(
        PhoneMessage.decode(unhex(bad.at('hex'))),
        isNull,
        reason: bad.at('name'),
      );
    }
    for (final c in v.objs('chunks')) {
      final chunks = PhoneSplitter().split(whole, c.at('max_chunk'));
      expect(chunks.map(hex), c['chunks_hex']);
      expect(chunks.map(PhoneJoiner().add).toList().last, whole);
    }
  });

  test('missed messages between phones (§7.8)', () {
    final v = loadVectors().obj('phone');
    for (final r in v.objs('hist_rooms')) {
      final m = PhoneMessage.decode(unhex(r.at('hex')))! as HistRooms;
      expect([hex(m.nonce), m.codes], [r['nonce_hex'], r['codes']]);
      expect(hex(m.encode()), r['hex']);
    }
    for (final h in v.objs('hist_have')) {
      final m = PhoneMessage.decode(unhex(h.at('hex')))! as HistHave;
      final ids = h.at<List<dynamic>>('msg_ids').cast<int>();
      expect([m.room, m.oldestS], [h['room'], h['oldest_s']]);
      expect(m.ids, ids.map(messageCode));
      expect(hex(m.encode()), h['hex']);
    }
    for (final i in v.objs('hist_item')) {
      final m = PhoneMessage.decode(unhex(i.at('hex')))! as HistItem;
      expect(
        [m.fromBoard, m.ageS, hex(m.frame)],
        [i['from_board'], i['age_s'], i['frame_hex']],
      );
      expect(hex(m.encode()), i['hex']);
      // The longest message there is still fits through a link.
      final pieces = PhoneSplitter().split(m.encode(), 20);
      expect(pieces.map(PhoneJoiner().add).toList().last, m.encode());
    }
  });

  group('envelopes (§3.10)', () {
    final v = vectors.obj('bridged');
    for (final e in v.objs('valid')) {
      test(e.at('name'), () {
        final outer = Frame.decode(unhex(e.at('frame_hex')));
        expect([outer.type, outer.dst], [FrameType.bridged, broadcastId]);
        final p = BridgedPayload.decode(outer.payload);
        expect(
          [p.type, p.src, p.dst, p.fromBoard, hex(p.payload)],
          [e['type'], e['src'], e['dst'], e['from_board'], e['payload_hex']],
        );
        final inner = p.unwrap(outer);
        expect(inner.msgId, e['msg_id']);
        expect(hex(inner.associatedData()), e['inner_ad_hex']);
        final again = BridgedPayload.wrap(inner, fromBoard: p.fromBoard)!;
        expect(hex(again.encode()), e['hex']);
      });
    }
    for (final e in v.objs('invalid')) {
      test('refuses ${e.at<String>('name')}', () {
        expect(
          () => BridgedPayload.decode(unhex(e.at('hex'))),
          throwsA(isA<PayloadFormatException>()),
        );
      });
    }
    test("a payload that is too long doesn't cross", () {
      final f = Frame(
        type: FrameType.roomMsg,
        ttl: 7,
        src: 1,
        dst: broadcastId,
        msgId: 1,
        payload: unhex(v.at('too_long_payload_hex')),
      );
      expect(BridgedPayload.wrap(f, fromBoard: false), isNull);
    });
  });

  group('location lists (§3.11)', () {
    final v = vectors.obj('crypto').obj('loc_list');
    for (final e in v.objs('valid')) {
      test(e.at('name'), () {
        final people = <ListedPosition>[
          for (final p in e.objs('people'))
            (
              user: p.at('user_id'),
              latE7: p.at('lat_e7'),
              lonE7: p.at('lon_e7'),
              ageS: p.at('age_s'),
            ),
        ];
        final list = LocationList(
          writer: e.at('writer'),
          sentAt: e.at('sent_at'),
          latE7: e.at('lat_e7'),
          lonE7: e.at('lon_e7'),
          people: people,
        );
        expect(hex(list.encode()), e['plain_hex']);
        final read = LocationList.decode(unhex(e.at('plain_hex')));
        expect([read.writer, read.sentAt], [e['writer'], e['sent_at']]);
        expect(read.people.map((p) => p.user), people.map((p) => p.user));
        for (final (i, p) in read.people.indexed) {
          expect((p.latE7 - people[i].latE7).abs(), lessThanOrEqualTo(90));
          expect((p.lonE7 - people[i].lonE7).abs(), lessThanOrEqualTo(90));
        }
        expect(hex(read.encode()), e['plain_hex']);
      });
    }
    for (final e in v.objs('invalid')) {
      test('refuses ${e.at<String>('name')}', () {
        expect(
          () => LocationList.decode(unhex(e.at('hex'))),
          throwsA(isA<PayloadFormatException>()),
        );
      });
    }
  });

  test('location list: rounding never leaves the map', () {
    for (final (lat, lon) in [(maxLatE7, 0), (0, maxLonE7), (0, -maxLonE7)]) {
      final p = (user: 1, latE7: lat, lonE7: lon, ageS: 0);
      final fromLat = lat - 100 * lat.sign, fromLon = lon - 100 * lon.sign;
      expect(LocationList.inRange(fromLat, fromLon, p), isFalse);
      expect(LocationList.inRange(lat, lon, p), isTrue);
      LocationList from(int a, int b) => LocationList(
        writer: 2,
        sentAt: 3,
        latE7: a,
        lonE7: b,
        people: [p],
      );
      expect(
        () => from(fromLat, fromLon).encode(),
        throwsA(isA<PayloadFormatException>()),
      );
      expect(LocationList.decode(from(lat, lon).encode()).people.single, p);
    }
  });
}

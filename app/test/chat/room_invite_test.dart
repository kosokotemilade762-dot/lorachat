import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/room_invite.dart';

void main() {
  final key = Uint8List.fromList(List.generate(32, (i) => i));
  const example =
      'lorachat:room1:crew:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8:1';

  test('encodes the PROTOCOL.md §5.12 example', () {
    expect(
      RoomInvite(name: '#crew', key: key, protectedRoom: true).encode(),
      example,
    );
  });

  test('decodes it back (whitespace ignored)', () {
    final i = RoomInvite.decode('  $example\n')!;
    expect(i.name, '#crew');
    expect(i.key, key);
    expect(i.protectedRoom, isTrue);
    final open = RoomInvite.decode(example.replaceAll(RegExp(r':1$'), ':0'))!;
    expect(open.protectedRoom, isFalse);
  });

  test('rejects anything else', () {
    for (final bad in [
      '',
      'lorachat:v1:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8', // verify code
      example.replaceFirst('room1', 'room2'),
      example.replaceFirst(':1', ':2'),
      example.replaceFirst('crew', 'Crew'), // not normalized
      example.replaceFirst('crew', 'cr ew'),
      example.replaceFirst('crew', ''),
      example.replaceFirst('AAEC', 'AAE'), // key too short
      example.replaceFirst('Hh8', 'Hh8A'), // too long
      example.replaceFirst('AAEC', 'AA!C'), // not base64url
      '$example:extra',
    ]) {
      expect(RoomInvite.decode(bad), isNull, reason: bad);
    }
  });
}

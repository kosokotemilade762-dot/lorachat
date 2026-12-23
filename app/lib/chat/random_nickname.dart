import 'dart:convert';
import 'dart:math';

import '../protocol/payloads.dart';

/// A friendly random nickname for the first run ("Swift Heron 27"), so setup
/// needs no typing (fix 1). Always fits the 16-byte ANNOUNCE limit.
String randomNickname([Random? random]) {
  final r = random ?? Random.secure();
  for (;;) {
    final name =
        '${_adjectives[r.nextInt(_adjectives.length)]} '
        '${_animals[r.nextInt(_animals.length)]} '
        '${10 + r.nextInt(90)}';
    if (utf8.encode(name).length <= maxNicknameBytes) return name;
  }
}

const _adjectives = [
  'Swift',
  'Brave',
  'Calm',
  'Bright',
  'Lucky',
  'Quiet',
  'Bold',
  'Clever',
  'Happy',
  'Keen',
  'Sunny',
  'Wild',
  'Kind',
  'Jolly',
  'Rapid',
  'Steady',
  'Cosmic',
  'Misty',
  'Fuzzy',
  'Mellow',
  'Nimble',
  'Proud',
  'Witty',
  'Zesty',
];

const _animals = [
  'Heron',
  'Otter',
  'Fox',
  'Lynx',
  'Owl',
  'Panda',
  'Koala',
  'Gecko',
  'Bison',
  'Moose',
  'Raven',
  'Tiger',
  'Crane',
  'Seal',
  'Wren',
  'Hare',
  'Yak',
  'Llama',
  'Finch',
  'Shark',
  'Robin',
  'Mole',
  'Newt',
  'Puma',
];

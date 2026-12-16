import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/chat/random_nickname.dart';
import 'package:lorachat/protocol/payloads.dart';

void main() {
  test('random nicknames always fit an ANNOUNCE (16 bytes) and vary', () {
    final r = Random(1);
    final names = {for (var i = 0; i < 2000; i++) randomNickname(r)};
    expect(names.length, greaterThan(1500));
    for (final n in names) {
      expect(utf8.encode(n).length, lessThanOrEqualTo(maxNicknameBytes));
      expect(n.trim(), n);
      expect(
        RegExp(r'^[A-Z][a-z]+ [A-Z][a-z]+ \d\d$').hasMatch(n),
        isTrue,
        reason: n,
      );
    }
  });
}

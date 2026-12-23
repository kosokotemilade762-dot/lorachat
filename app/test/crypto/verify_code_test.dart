import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/verify_code.dart';

void main() {
  final key = Uint8List.fromList(List.generate(32, (i) => i * 7 + 3));

  test('round trip, 55 characters, no padding', () {
    final code = VerifyCode.encode(key);
    expect(code, startsWith('lorachat:v1:'));
    expect(code, hasLength(12 + 43));
    expect(code, isNot(contains('=')));
    expect(VerifyCode.decode(code), key);
    expect(VerifyCode.decode('  $code\n'), key); // scanners add whitespace
  });

  test('rejects anything else', () {
    final code = VerifyCode.encode(key);
    for (final bad in [
      '',
      'https://example.com',
      'lorachat:v2:${code.substring(12)}',
      code.substring(0, code.length - 1),
      '${code}A',
      '${code.substring(0, code.length - 1)}*',
    ]) {
      expect(VerifyCode.decode(bad), isNull, reason: bad);
    }
  });
}

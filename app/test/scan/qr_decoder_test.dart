// DECISIONS #82: the pure-Dart QR reader that replaced mobile_scanner/ML Kit.
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lorachat/crypto/verify_code.dart';
import 'package:lorachat/scan/qr_decoder.dart';
import 'package:zxing2/qrcode.dart';

/// Renders [text] as a QR code: [scale] pixels per module, a quiet zone,
/// rows padded to [stride], optional rotation by 90° and noise.
(Uint8List, int, int, int) render(
  String text, {
  int scale = 4,
  int pad = 0,
  bool rotate = false,
  int noise = 0,
}) {
  final m = Encoder.encode(text, ErrorCorrectionLevel.m).matrix!;
  final n = m.width;
  final quiet = 4 * scale;
  final size = n * scale + 2 * quiet;
  final stride = size + pad;
  final rnd = Random(3);
  final out = Uint8List(stride * size)..fillRange(0, stride * size, 0);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final mx = (x - quiet) ~/ scale, my = (y - quiet) ~/ scale;
      final inside = x >= quiet && y >= quiet && mx < n && my < n;
      final dark =
          inside && (rotate ? m.get(my, n - 1 - mx) : m.get(mx, my)) == 1;
      var v = dark ? 30 : 225;
      if (noise > 0) v = (v + rnd.nextInt(2 * noise + 1) - noise).clamp(0, 255);
      out[y * stride + x] = v;
    }
  }
  return (out, size, size, stride);
}

void main() {
  const invite =
      'lorachat:room1:crew:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8:1';

  test('reads a room invite', () {
    final (img, w, h, s) = render(invite);
    expect(decodeQr(img, w, h, rowStride: s), invite);
  });

  test('padded camera rows, rotation and sensor noise', () {
    final (img, w, h, s) = render(invite, pad: 48, rotate: true, noise: 40);
    expect(decodeQr(img, w, h, rowStride: s), invite);
    expect(decodeQrFrame(QrFrame(img, w, h, s)), invite);
  });

  test('a verification code (binary-looking text) round-trips', () {
    const code = 'lorachat:verify1:q83vEjRWeJq8EjRWeJq83vEjRWeJq8EjRWeJq83vE';
    final (img, w, h, s) = render(code, scale: 3);
    expect(decodeQr(img, w, h, rowStride: s), code);
  });

  test('a frame is read in the background when the screen holds things that '
      "can't be sent to an isolate", () async {
    final code = VerifyCode.encode(
      Uint8List.fromList(List.generate(32, (i) => i * 7 % 256)),
      profileCode: Uint8List(8),
    );
    final (img, w, h, s) = render(code);
    final camera = ReceivePort(); // like the camera: tied to this isolate
    addTearDown(camera.close);
    final codes = <String>[];
    final errors = <Object>[];
    final reader = QrFrameReader(
      onCode: (c) {
        codes.add(c);
        camera.hashCode;
      },
      onError: errors.add,
    );
    final first = reader.add(QrFrame(img, w, h, s));
    expect(reader.busy, isTrue);
    await reader.add(QrFrame(img, w, h, s)); // skipped, one at a time
    await first;
    expect(errors, isEmpty);
    expect(codes, [code]);
    expect(reader.busy, isFalse);
  });

  test('no code, or bad sizes: null, never a throw', () {
    final blank = Uint8List(200 * 200)..fillRange(0, 40000, 200);
    expect(decodeQr(blank, 200, 200), isNull);
    expect(decodeQr(Uint8List(10), 200, 200), isNull);
    expect(decodeQr(blank, 0, 0), isNull);
    expect(decodeQr(blank, 200, 200, rowStride: 100), isNull);
  });
}

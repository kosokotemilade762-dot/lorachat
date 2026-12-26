import 'dart:isolate';
import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// Finds and reads a QR code in a greyscale (luminance) image: the Y plane of
/// a camera frame, one byte per pixel. Pure Dart (zxing2), so scanning
/// works without Google ML Kit and sends nothing anywhere (DECISIONS #82).
///
/// [rowStride] is the bytes per row in [luma] (camera rows are often
/// padded); defaults to [width]. Returns null when no readable QR code is in
/// the picture. Any rotation works.
String? decodeQr(Uint8List luma, int width, int height, {int? rowStride}) {
  final stride = rowStride ?? width;
  if (width <= 0 || height <= 0 || stride < width) return null;
  if (luma.length < stride * (height - 1) + width) return null;
  try {
    final source = _LumaSource(luma, width, height, stride);
    final bitmap = BinaryBitmap(HybridBinarizer(source));
    return QRCodeReader().decode(bitmap).text;
  } on ReaderException {
    return null; // nothing found, or damaged
  } catch (_) {
    return null; // never let one bad frame break the scanner
  }
}

/// Arguments for [decodeQrFrame], so a frame can be decoded in a background
/// isolate (Isolate.run) away from the UI thread.
class QrFrame {
  const QrFrame(this.luma, this.width, this.height, this.rowStride);
  final Uint8List luma;
  final int width;
  final int height;
  final int rowStride;
}

String? decodeQrFrame(QrFrame f) =>
    decodeQr(f.luma, f.width, f.height, rowStride: f.rowStride);

/// Decodes camera frames in a background isolate, one at a time: frames that
/// arrive meanwhile are skipped.
class QrFrameReader {
  QrFrameReader({required this.onCode, required this.onError});
  final void Function(String code) onCode;
  final void Function(Object error) onError;

  bool _busy = false;
  bool get busy => _busy;

  Future<void> add(QrFrame frame) async {
    if (_busy) return;
    _busy = true;
    try {
      final code = await _decodeInBackground(frame);
      if (code != null) onCode(code);
    } catch (e) {
      onError(e);
    } finally {
      _busy = false;
    }
  }

  // Static on purpose: a closure written where `this` is also captured takes
  // `this` along to the isolate. That holds the camera, which can't be sent,
  // so every frame failed.
  static Future<String?> _decodeInBackground(QrFrame frame) =>
      Isolate.run(() => decodeQrFrame(frame));
}

/// A greyscale image with padded rows, as zxing reads it.
class _LumaSource extends LuminanceSource {
  _LumaSource(Uint8List luma, super.width, super.height, this._stride)
    : _data = Int8List.view(luma.buffer, luma.offsetInBytes, luma.length);

  final Int8List _data;
  final int _stride;

  @override
  Int8List getRow(int y, Int8List? row) {
    if (row == null || row.length < width) row = Int8List(width);
    row.setRange(0, width, _data, y * _stride);
    return row;
  }

  @override
  Int8List getMatrix() {
    if (_stride == width) return Int8List.sublistView(_data, 0, width * height);
    final out = Int8List(width * height);
    for (var y = 0; y < height; y++) {
      out.setRange(y * width, (y + 1) * width, _data, y * _stride);
    }
    return out;
  }
}

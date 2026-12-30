part of 'payloads.dart';

// Full photos between two phones (PROTOCOL.md §3.8.6, §7.9, DECISIONS #128).

const int maxPhotoBytes = 300 * 1024;
const int maxPhotoSide = 1024;
const int photoPieceBytes = 180;
const int photoHashLength = 16;
const int photoSaltLength = 8;

int photoPieces(int size) => (size + photoPieceBytes - 1) ~/ photoPieceBytes;

/// "There is a full photo for that thumbnail."
class PhotoInfoBody extends ExtBody {
  const PhotoInfoBody({
    required this.offerMsgId,
    required this.keySalt,
    required this.size,
    required this.hash,
    required this.width,
    required this.height,
  });
  final int offerMsgId;
  final Uint8List keySalt;
  final int size;

  /// The first 16 bytes of the photo's SHA-256.
  final Uint8List hash;
  final int width;
  final int height;
  @override
  int get sub => 17;

  /// As saved in the database.
  static PhotoInfoBody fromBytes(Uint8List b) => _decode(b);
  Uint8List toBytes() {
    final out = BytesBuilder();
    _write(out);
    return out.toBytes();
  }

  static PhotoInfoBody _decode(Uint8List b) {
    ExtBody._length(b, 35, 'photo info');
    final p = PhotoInfoBody(
      offerMsgId: readU32(b, 0),
      keySalt: Uint8List.fromList(b.sublist(4, 12)),
      size: readU24(b, 12),
      hash: Uint8List.fromList(b.sublist(15, 31)),
      width: readU16(b, 31),
      height: readU16(b, 33),
    );
    p._check();
    return p;
  }

  void _check() {
    if (keySalt.length != photoSaltLength) _bad('photo salt');
    if (hash.length != photoHashLength) _bad('photo hash');
    if (size < 1 || size > maxPhotoBytes) _bad('photo size $size');
    if (width < 1 || width > maxPhotoSide) _bad('photo width $width');
    if (height < 1 || height > maxPhotoSide) _bad('photo height $height');
  }

  @override
  void _write(BytesBuilder out) {
    _check();
    writeU32(out, offerMsgId);
    out.add(keySalt);
    writeU24(out, size);
    out.add(hash);
    writeU16(out, width);
    writeU16(out, height);
  }

  @override
  String toString() =>
      'PhotoInfo($offerMsgId, $keySalt, $size, $hash, ${width}x$height)';
}

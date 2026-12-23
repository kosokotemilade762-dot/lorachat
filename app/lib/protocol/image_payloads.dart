import 'dart:typed_data';

import 'crc16.dart';
import 'frame.dart';
import 'payloads.dart';

/// Image payload layouts (thumbnails in DMs). Spec: protocol/PROTOCOL.md §3.8.
///
/// An image travels as one IMG_OFFER (which also carries the first 123 bytes, "chunk 0")
/// plus IMG_CHUNK frames of up to 168 bytes each. The receiver asks for missing chunks with
/// IMG_REQ. These classes only lay out bytes; encryption is in MeshCrypto.

/// Frame types 6–8 (PROTOCOL.md §2.2).
abstract final class ImageFrameType {
  static const int offer = 6;
  static const int chunk = 7;
  static const int req = 8;
  static bool contains(int type) => type >= offer && type <= req;
}

/// Largest image the protocol allows (the first release ships a smaller budget).
const int maxImageBytes = 3072;

/// Image bytes inside the offer, and in each IMG_CHUNK frame.
const int imageChunk0Bytes = 123;
const int imageChunkBytes = 168;

/// Highest chunk index (a 3072-byte image is chunks 0…18).
const int maxImageChunkIdx = 18;
const int maxImageChunks = maxImageChunkIdx + 1;

const int imageKeySaltLength = 8;
const int imageHashLength = 8;
const int imageReqMacLength = 8;
const int imageMimeWebp = 1;

/// A profile picture (PROTOCOL.md §3.6.3): never shown in the chat.
const int imageMimeProfile = 2;
bool _knownMime(int m) => m == imageMimeWebp || m == imageMimeProfile;

/// Fixed part of the offer plaintext, before chunk 0.
const int imageOfferHeaderLength = 32;

/// How many chunks (counting chunk 0) an image of [size] bytes needs.
int imageChunkCount(int size) {
  if (size < 1 || size > maxImageBytes) {
    throw ArgumentError.value(size, 'size', 'must be 1..$maxImageBytes');
  }
  final rest = size > imageChunk0Bytes ? size - imageChunk0Bytes : 0;
  return 1 + (rest + imageChunkBytes - 1) ~/ imageChunkBytes;
}

/// Bytes in the IMG_REQ bitmap for an image of [chunks] chunks.
int imageBitmapLength(int chunks) => (chunks + 7) ~/ 8;

/// IMG_OFFER (type 6): laid out like a DM (§3.3), but its plaintext is [ImageOfferInner].
class ImgOfferPayload {
  ImgOfferPayload({
    required this.toUser,
    required this.nonce,
    required this.ciphertext,
  });
  final int toUser;
  final Uint8List nonce;
  final Uint8List ciphertext; // ciphertext || 16-byte tag

  static const int minLength =
      4 + nonceLength + macTagLength + imageOfferHeaderLength + 1; // 65

  static ImgOfferPayload decode(Uint8List b) {
    if (b.length < minLength) _bad('img offer length ${b.length}');
    return ImgOfferPayload(
      toUser: readU32(b, 0),
      nonce: Uint8List.fromList(b.sublist(4, 16)),
      ciphertext: Uint8List.fromList(b.sublist(16)),
    );
  }

  Uint8List encode() {
    if (toUser < 0 || toUser > 0xFFFFFFFF) _bad('toUser out of range');
    if (nonce.length != nonceLength) _bad('nonce must be 12 bytes');
    if (4 + nonceLength + ciphertext.length < minLength) {
      _bad('ciphertext too short for an offer');
    }
    final out = BytesBuilder(copy: false);
    writeU32(out, toUser);
    out
      ..add(nonce)
      ..add(ciphertext);
    return out.toBytes();
  }
}

/// The decrypted offer (PROTOCOL.md §3.8.2).
class ImageOfferInner {
  ImageOfferInner({
    required this.sender,
    required this.sentAt,
    required this.imgId,
    required this.keySalt,
    required this.size,
    required this.hash8,
    required this.width,
    required this.height,
    required this.chunk0,
    this.mime = imageMimeWebp,
  });

  final int sender; // user_id
  final int sentAt; // Unix seconds
  final int imgId;
  final Uint8List keySalt;
  final int size;
  final Uint8List hash8;
  final int mime;
  final int width;
  final int height;
  final Uint8List chunk0;

  int get chunks => imageChunkCount(size);

  static ImageOfferInner decode(Uint8List b) {
    if (b.length < imageOfferHeaderLength + 1) {
      _bad('img offer plaintext length ${b.length}');
    }
    final size = readU16(b, 18);
    if (size < 1 || size > maxImageBytes) _bad('img size $size');
    if (b[20] != imageChunkCount(size)) _bad('img chunk count ${b[20]}');
    final chunk0Len = size < imageChunk0Bytes ? size : imageChunk0Bytes;
    if (b.length != imageOfferHeaderLength + chunk0Len) {
      _bad('img chunk 0 length');
    }
    if (!_knownMime(b[29])) _bad('img mime ${b[29]}');
    if (b[30] == 0 || b[31] == 0) _bad('img dimensions');
    return ImageOfferInner(
      sender: readU32(b, 0),
      sentAt: readU32(b, 4),
      imgId: readU16(b, 8),
      keySalt: Uint8List.fromList(b.sublist(10, 18)),
      size: size,
      hash8: Uint8List.fromList(b.sublist(21, 29)),
      mime: b[29],
      width: b[30],
      height: b[31],
      chunk0: Uint8List.fromList(b.sublist(imageOfferHeaderLength)),
    );
  }

  Uint8List encode() {
    if (keySalt.length != imageKeySaltLength) _bad('key salt must be 8 bytes');
    if (hash8.length != imageHashLength) _bad('hash must be 8 bytes');
    if (size < 1 || size > maxImageBytes) _bad('img size $size');
    final chunk0Len = size < imageChunk0Bytes ? size : imageChunk0Bytes;
    if (chunk0.length != chunk0Len) _bad('chunk 0 must be $chunk0Len bytes');
    if (!_knownMime(mime)) _bad('mime $mime');
    if (width < 1 || width > 255 || height < 1 || height > 255) {
      _bad('dimensions must be 1..255');
    }
    if (imgId < 0 || imgId > 0xFFFF) _bad('imgId out of range');
    final out = BytesBuilder(copy: false);
    writeU32(out, sender);
    writeU32(out, sentAt);
    writeU16(out, imgId);
    out.add(keySalt);
    writeU16(out, size);
    out
      ..addByte(chunks)
      ..add(hash8)
      ..add([mime, width, height])
      ..add(chunk0);
    return out.toBytes();
  }
}

/// IMG_CHUNK (type 7): one encrypted piece of the image, index 1…18.
class ImgChunkPayload {
  ImgChunkPayload({
    required this.imgId,
    required this.idx,
    required this.ciphertext,
  });
  final int imgId;
  final int idx;
  final Uint8List ciphertext; // ciphertext || 16-byte tag

  static const int minLength = 3 + macTagLength + 1; // 20

  static ImgChunkPayload decode(Uint8List b) {
    if (b.length < minLength) _bad('img chunk length ${b.length}');
    if (b[2] < 1 || b[2] > maxImageChunkIdx) _bad('img chunk idx ${b[2]}');
    return ImgChunkPayload(
      imgId: readU16(b, 0),
      idx: b[2],
      ciphertext: Uint8List.fromList(b.sublist(3)),
    );
  }

  Uint8List encode() {
    if (imgId < 0 || imgId > 0xFFFF) _bad('imgId out of range');
    if (idx < 1 || idx > maxImageChunkIdx) _bad('idx out of range');
    if (ciphertext.length < macTagLength + 1) _bad('ciphertext too short');
    if (3 + ciphertext.length > maxPayload) _bad('chunk too long');
    final out = BytesBuilder(copy: false);
    writeU16(out, imgId);
    out
      ..addByte(idx)
      ..add(ciphertext);
    return out.toBytes();
  }
}

/// IMG_REQ (type 8): which chunks the receiver still needs. All-zero bitmap = "done".
class ImgReqPayload {
  ImgReqPayload({
    required this.toUser,
    required this.imgId,
    required this.bitmap,
    required this.mac,
  });
  final int toUser;
  final int imgId;
  final Uint8List bitmap;
  final Uint8List mac;

  static ImgReqPayload decode(Uint8List b) {
    if (b.length < 15 || b.length > 17) _bad('img req length ${b.length}');
    return ImgReqPayload(
      toUser: readU32(b, 0),
      imgId: readU16(b, 4),
      bitmap: Uint8List.fromList(b.sublist(6, b.length - imageReqMacLength)),
      mac: Uint8List.fromList(b.sublist(b.length - imageReqMacLength)),
    );
  }

  Uint8List encode() {
    if (toUser < 0 || toUser > 0xFFFFFFFF) _bad('toUser out of range');
    if (imgId < 0 || imgId > 0xFFFF) _bad('imgId out of range');
    if (bitmap.isEmpty || bitmap.length > 3) _bad('bitmap must be 1..3 bytes');
    if (mac.length != imageReqMacLength) _bad('mac must be 8 bytes');
    final out = BytesBuilder(copy: false);
    writeU32(out, toUser);
    writeU16(out, imgId);
    out
      ..add(bitmap)
      ..add(mac);
    return out.toBytes();
  }

  bool get isDone => bitmap.every((b) => b == 0);
}

/// Bitmap helpers: bit for chunk i = byte i ~/ 8, mask 0x80 >> (i % 8).
Uint8List imageBitmap(Iterable<int> wanted, int chunks) {
  final out = Uint8List(imageBitmapLength(chunks));
  for (final i in wanted) {
    if (i < 1 || i >= chunks) {
      throw ArgumentError.value(i, 'chunk', 'must be 1..${chunks - 1}');
    }
    out[i >> 3] |= 0x80 >> (i & 7);
  }
  return out;
}

/// The chunk indexes set in [bitmap], ignoring chunk 0 and bits past [chunks].
List<int> imageBitmapIndexes(Uint8List bitmap, int chunks) => [
  for (var i = 1; i < chunks && (i >> 3) < bitmap.length; i++)
    if (bitmap[i >> 3] & (0x80 >> (i & 7)) != 0) i,
];

/// Nonce and associated data for chunk encryption (PROTOCOL.md §3.8.3).
Uint8List imageChunkNonce(int idx) => Uint8List(nonceLength)..[11] = idx;

Uint8List imageChunkAd(int imgId, int idx) => Uint8List.fromList([
  (protocolVersion << 4) | ImageFrameType.chunk,
  (imgId >> 8) & 0xFF,
  imgId & 0xFF,
  idx,
]);

Never _bad(String why) => throw PayloadFormatException(why);

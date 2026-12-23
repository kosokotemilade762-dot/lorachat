import 'dart:typed_data';

import '../crypto/mesh_crypto.dart';
import '../protocol/image_payloads.dart';

/// Splitting an image into chunks and putting it back together
/// (PROTOCOL.md §3.8.1). No crypto here except the SHA-256 check.

/// Chunk 0 (first 123 bytes, travels in the offer), then 168-byte pieces.
List<Uint8List> splitImage(Uint8List image) {
  final count = imageChunkCount(image.length); // throws if 0 or > 3072 bytes
  return [
    for (var i = 0; i < count; i++)
      Uint8List.sublistView(image, chunkStart(i), chunkEnd(i, image.length)),
  ];
}

/// Byte offset where chunk [idx] starts.
int chunkStart(int idx) =>
    idx == 0 ? 0 : imageChunk0Bytes + (idx - 1) * imageChunkBytes;

/// Byte offset just past chunk [idx] of an image of [size] bytes.
int chunkEnd(int idx, int size) {
  final end = idx == 0 ? imageChunk0Bytes : chunkStart(idx) + imageChunkBytes;
  return end < size ? end : size;
}

/// First 8 bytes of SHA-256 of the whole image.
Uint8List imageHash8(Uint8List image) =>
    Uint8List.sublistView(MeshCrypto.sha256(image), 0, imageHashLength);

/// Collects the chunks of one incoming image, in any order, with duplicates.
class ImageAssembly {
  ImageAssembly({required this.size, required this.hash8, Uint8List? chunk0})
    : chunks = imageChunkCount(size),
      _parts = List.filled(imageChunkCount(size), null) {
    if (chunk0 != null) add(0, chunk0);
  }

  final int size;
  final int chunks;
  final Uint8List hash8;
  final List<Uint8List?> _parts;

  /// Stores chunk [idx]. False if the index or length is wrong, or it was
  /// already there (a duplicate).
  bool add(int idx, Uint8List data) {
    if (idx < 0 || idx >= chunks || _parts[idx] != null) return false;
    if (data.length != chunkEnd(idx, size) - chunkStart(idx)) return false;
    _parts[idx] = Uint8List.fromList(data);
    return true;
  }

  bool has(int idx) => _parts[idx] != null;
  int get received => _parts.where((p) => p != null).length;
  bool get isComplete => received == chunks;

  /// Chunk indexes still missing (chunk 0 always comes with the offer).
  List<int> get missing => [
    for (var i = 1; i < chunks; i++)
      if (_parts[i] == null) i,
  ];

  /// The whole image if every chunk is in and the hash matches, else null.
  Uint8List? get bytes {
    if (!isComplete) return null;
    final out = Uint8List(size);
    for (var i = 0; i < chunks; i++) {
      out.setRange(chunkStart(i), chunkEnd(i, size), _parts[i]!);
    }
    final h = imageHash8(out);
    for (var i = 0; i < imageHashLength; i++) {
      if (h[i] != hash8[i]) return null;
    }
    return out;
  }

  /// The received bytes so far in order, with zeros for the gaps. Lets the UI
  /// try a partial decode; usually only works when just the end is missing.
  Uint8List partialBytes() {
    final out = Uint8List(size);
    for (var i = 0; i < chunks; i++) {
      final p = _parts[i];
      if (p != null) out.setRange(chunkStart(i), chunkEnd(i, size), p);
    }
    return out;
  }
}

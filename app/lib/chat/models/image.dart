import 'dart:typed_data';

import 'photo.dart';

/// Where a thumbnail bubble is (UI_GUIDELINES: placeholder → progress → image).
enum ImageState {
  /// Received the offer; "Tap to load".
  offered,

  /// Asking the sender for chunks.
  loading,

  /// The whole image is here ([SharedImage.bytes] set). Always the case for
  /// your own.
  complete,

  /// Gave up after 2 minutes; tap to try again.
  incomplete,

  /// Arrived whole but didn't match its hash.
  failed,
}

/// A thumbnail in a DM (PROTOCOL.md §3.8, DECISIONS #67).
class SharedImage {
  SharedImage({
    required this.offer,
    required this.width,
    required this.height,
    required this.size,
    required this.chunks,
    this.bytes,
    this.near = false,
    ImageState? state,
    int? received,
  }) : state =
           state ?? (bytes != null ? ImageState.complete : ImageState.offered),
       received = received ?? (bytes != null ? chunks : 1);

  /// The offer's plaintext (ImageOfferInner), kept so an image can still be
  /// loaded after the app restarts.
  final Uint8List offer;
  final int width;
  final int height;

  /// Bytes of the whole image, and how many chunks it has (PROTOCOL §3.8.1).
  final int size;
  final int chunks;

  /// Offered phone to phone: the rest only comes that way too.
  final bool near;

  /// The WebP bytes, once complete.
  Uint8List? bytes;
  ImageState state;

  /// Chunks received so far (the offer carries chunk 0).
  int received;

  /// Sender side: chunk frames the board has transmitted (incl. resends).
  int chunksSent = 0;

  /// The full photo, if there is one (docs/design/missed-messages.md part E).
  SharedPhoto? photo;

  double get progress => chunks == 0 ? 0 : received / chunks;

  SharedImage copy() => SharedImage(
    offer: offer,
    width: width,
    height: height,
    size: size,
    chunks: chunks,
    bytes: bytes,
    near: near,
    state: state,
    received: received,
  )
    ..chunksSent = chunksSent
    ..photo = photo;

  /// The text stored with the message (chat list preview, notifications).
  static const previewText = '🖼 Thumbnail';
}

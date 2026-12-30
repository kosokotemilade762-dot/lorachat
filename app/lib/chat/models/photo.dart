import 'dart:typed_data';

import '../../protocol/payloads.dart' show PhotoInfoBody, photoPieces;

/// A photo made ready for sending: small enough, and nothing in it but the
/// picture.
typedef FullPhoto = ({Uint8List bytes, int width, int height});

/// Where a full photo is, next to its preview.
enum PhotoState {
  /// Theirs, and loads only after a tap (not from a contact).
  offered,

  /// Wanted, but their phone isn't linked.
  waiting,
  loading,

  /// Here: your own always is.
  complete,

  /// It arrived, but isn't what they said they sent.
  failed,
}

/// The full photo behind a picture in a DM (PROTOCOL.md §3.8.6).
class SharedPhoto {
  SharedPhoto(this.info, this.state, {Set<int>? blocks, this.told = false})
    : blocks = blocks ?? {};
  final PhotoInfoBody info;
  PhotoState state;

  /// Saved blocks of 32 pieces, while it isn't complete.
  final Set<int> blocks;

  /// Ours: their phone has it all, or doesn't want it any more.
  bool told;

  /// Loading stopped although their phone is linked. Not saved.
  bool paused = false;

  /// Pieces here so far.
  int received = 0;
  int get pieces => photoPieces(info.size);

  /// How long it took, if it came in one go.
  Duration? took;
}

/// What the database knows about a photo, without the photo itself.
class SavedPhoto {
  const SavedPhoto({
    required this.conversationId,
    required this.sender,
    required this.msgId,
    required this.info,
    required this.state,
    this.told = false,
    this.blocks = const {},
  });
  final String conversationId;
  final int sender;
  final int msgId;
  final Uint8List info;
  final PhotoState state;
  final bool told;
  final Set<int> blocks;
}

import 'package:flutter/foundation.dart';

import '../chat/models.dart';
import 'image_enhancer.dart';

enum EnhanceStatus { working, done, failed }

class ThumbnailEnhancement {
  ThumbnailEnhancement(this.status);
  EnhanceStatus status;
  EnhancedImage? result;

  /// Show the enhanced picture (true) or the original thumbnail.
  bool showEnhanced = true;
}

/// "Enhance" results for received thumbnails (DECISIONS #87), kept in memory
/// for this app session only: they're cheap to remake and never sent.
class ThumbnailEnhancements extends ChangeNotifier {
  ThumbnailEnhancements({ImageEnhancer? enhancer}) : _enhancer = enhancer;

  /// The one the chat screens use.
  static final instance = ThumbnailEnhancements();

  ImageEnhancer? _enhancer;
  ImageEnhancer get enhancer => _enhancer ??= ImageEnhancer();

  final _items = <String, ThumbnailEnhancement>{};

  static String keyFor(ChatMessage m) => '${m.senderUserId}:${m.msgId}';

  ThumbnailEnhancement? of(ChatMessage m) => _items[keyFor(m)];

  /// Enhances a complete thumbnail. Does nothing if it's already done or
  /// running; tries again after a failure.
  Future<void> enhance(ChatMessage m) async {
    final bytes = m.image?.bytes;
    if (bytes == null) return;
    final key = keyFor(m);
    final existing = _items[key];
    if (existing != null && existing.status != EnhanceStatus.failed) return;

    final item = ThumbnailEnhancement(EnhanceStatus.working);
    _items[key] = item;
    notifyListeners();
    try {
      item.result = await enhancer.enhance(bytes);
      item.status = EnhanceStatus.done;
    } catch (e) {
      debugPrint('ThumbnailEnhancements: $e');
      item.status = EnhanceStatus.failed;
    }
    notifyListeners();
  }

  /// Switch between the enhanced picture and the original.
  void toggle(ChatMessage m) {
    final item = _items[keyFor(m)];
    if (item == null || item.status != EnhanceStatus.done) return;
    item.showEnhanced = !item.showEnhanced;
    notifyListeners();
  }
}

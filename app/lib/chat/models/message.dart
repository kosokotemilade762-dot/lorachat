import '../../protocol/payloads.dart' show DisappearTimer, MessageEffect;
import 'extra_json.dart';
import 'image.dart';
import 'location.dart';
import 'poll.dart';

/// Outgoing message lifecycle (UI_GUIDELINES.md §1, PLAN.md §8).
/// Room messages end at [transmitted]; only DMs reach [delivered] (DECISIONS #18).
/// Ticks of an outgoing message (PROTOCOL.md §5.11), in order. `handed` =
/// the BLE write to the board succeeded; `transmitted` = on air (TX_DONE).
enum DeliveryStatus { queued, handed, transmitted, delivered, failed }

class ChatMessage {
  ChatMessage({
    required this.msgId,
    required this.text,
    required this.outgoing,
    required this.at,
    required this.senderUserId,
    required this.senderName,
    this.status = DeliveryStatus.queued,
    this.rssi,
    this.replyTo,
    Map<int, int>? reactions,
    this.location,
    this.image,
    this.sentAt,
    this.heardBy = 0,
    this.urgent = false,
    this.effect = MessageEffect.none,
    this.effectSeen = false,
    this.timer = DisappearTimer.off,
    this.readAt,
    this.poll,
    this.notice = false,
    this.otherBoard = false,
    this.missedFrom,
    this.copied = false,
    this.carriedBy = 0,
    this.onNet = false,
  }) : reactions = reactions ?? {};
  final int msgId;
  final String text;
  final bool outgoing;
  final DateTime at;
  final int senderUserId;

  /// Changes when you rename them (DECISIONS #89).
  String senderName;
  DeliveryStatus status;
  final int? rssi;

  /// msg_id of the message this one quotes (PROTOCOL.md §3.6.1), if any.
  final int? replyTo;

  /// Reactions on this message: user id -> reaction 1–6 (one per person).
  final Map<int, int> reactions;

  /// Set for location pins, live shares and SOS (PROTOCOL.md §3.6.2).
  /// Live shares and SOS update this object in place.
  final SharedLocation? location;

  /// Set for thumbnails in DMs (PROTOCOL.md §3.8). Updated in place while
  /// it loads.
  final SharedImage? image;

  /// When the sender wrote it, by the sender's clock (`sent_at`, PROTOCOL.md
  /// §3.6). Null for your own messages (they use [at]) or when unknown.
  /// For incoming messages [at] is when this phone received it.
  final DateTime? sentAt;

  /// Room messages you sent: how many members ACKed it (ROOM_ACK, §3.9).
  int heardBy;

  /// Sent as URGENT (PROTOCOL.md §3.6.1, fix 10).
  final bool urgent;

  /// How it's shown (PROTOCOL.md §3.6.3).
  final MessageEffect effect;

  /// The effect has played, or a hidden message was tapped open.
  bool effectSeen;

  /// Disappears this long after [readAt] (off = stays).
  final DisappearTimer timer;

  /// When it was read on this phone (your own: when you sent it).
  DateTime? readAt;

  /// When it goes away, or null: no timer, or not read yet.
  DateTime? get expiresAt => timer == DisappearTimer.off || readAt == null
      ? null
      : readAt!.add(timer.duration);

  /// A poll (PROTOCOL.md §3.6.3), updated in place as votes arrive.
  final PollState? poll;

  /// A small line in the chat ("Ada turned on disappearing messages"), not a
  /// message anyone sent.
  final bool notice;

  /// It names someone we know but came from another board than theirs, so
  /// somebody else in the room may have written it (PROTOCOL.md §5.14).
  final bool otherBoard;

  /// Whose phone brought it later, by name: we missed it when it was sent
  /// (docs/design/missed-messages.md part C). Null: heard as it was sent.
  final String? missedFrom;

  /// Only as true as [missedFrom]: they passed on the words over LoRa, not the
  /// sealed original (PROTOCOL.md §3.6.6).
  final bool copied;

  /// Nobody confirmed this DM yet, but this many phones nearby carry a copy
  /// (PROTOCOL.md §7.7).
  int carriedBy;

  /// A relay on the internet has it (PROTOCOL.md §8). Not that they got it.
  bool onNet;

  /// [missedFrom] of one that waited on the internet.
  static const fromNet = 'the internet';

  /// A hidden message nobody tapped yet on this phone.
  bool get concealed =>
      effect == MessageEffect.hidden && !effectSeen && !outgoing;

  /// The text for lists, notifications and quotes: a hidden message stays
  /// hidden there too.
  String get preview => concealed ? hiddenPreview : text;
  static const hiddenPreview = 'Hidden message · tap to see';

  /// Everything newer than the first schema, as JSON (null = nothing set).
  String? encodeExtra() => encodeExtraJson({
    if (effect != MessageEffect.none) 'fx': effect.code,
    if (effectSeen) 'fs': true,
    if (timer != DisappearTimer.off) 'dt': timer.index,
    if (readAt != null && timer != DisappearTimer.off)
      'ra': readAt!.millisecondsSinceEpoch,
    if (poll != null) 'po': poll!.toJson(),
    if (notice) 'no': true,
    if (otherBoard) 'ob': true,
    'mf': ?missedFrom,
    if (copied) 'mc': true,
    if (carriedBy > 0) 'cb': carriedBy,
    if (onNet) 'nt': true,
    if (image?.near ?? false) 'in': true,
  });

  /// The fields in [encodeExtra]'s JSON, for the database.
  static ({
    MessageEffect effect,
    bool effectSeen,
    DisappearTimer timer,
    DateTime? readAt,
    PollState? poll,
    bool notice,
    bool otherBoard,
    String? missedFrom,
    bool copied,
    int carriedBy,
    bool onNet,
    bool imageNear,
  })
  decodeExtra(String? s) {
    final j = decodeExtraJson(s);
    final ra = j['ra'] as int?;
    return (
      effect: MessageEffect.of(j['fx'] as int? ?? 0),
      effectSeen: j['fs'] == true,
      timer: DisappearTimer.of(j['dt'] as int? ?? 0),
      readAt: ra == null ? null : DateTime.fromMillisecondsSinceEpoch(ra),
      poll: PollState.fromJson(j['po']),
      notice: j['no'] == true,
      otherBoard: j['ob'] == true,
      missedFrom: j['mf'] as String?,
      copied: j['mc'] == true,
      carriedBy: j['cb'] as int? ?? 0,
      onNet: j['nt'] == true,
      imageNear: j['in'] == true,
    );
  }

  /// How long an incoming message took to arrive, or null if unknown.
  /// A sender clock ahead of ours counts as no delay.
  Duration? get delay {
    final s = sentAt;
    if (outgoing || s == null) return null;
    final d = at.difference(s);
    return d.isNegative ? Duration.zero : d;
  }

  /// Received more than 2 minutes after it was sent (PROTOCOL.md §3.6).
  bool get delayed => (delay ?? Duration.zero) > delayedAfter;
  static const delayedAfter = Duration(minutes: 2);

  ChatMessage copy() => ChatMessage(
    msgId: msgId,
    text: text,
    outgoing: outgoing,
    at: at,
    senderUserId: senderUserId,
    senderName: senderName,
    status: status,
    rssi: rssi,
    replyTo: replyTo,
    reactions: Map.of(reactions),
    location: location?.copy(),
    image: image?.copy(),
    sentAt: sentAt,
    heardBy: heardBy,
    urgent: urgent,
    effect: effect,
    effectSeen: effectSeen,
    timer: timer,
    readAt: readAt,
    poll: poll?.copy(),
    notice: notice,
    otherBoard: otherBoard,
    missedFrom: missedFrom,
    copied: copied,
    carriedBy: carriedBy,
    onNet: onNet,
  );
}

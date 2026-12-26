import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:vibration/vibration.dart';

import '../protocol/payloads.dart' show MessageEffect;

/// One method per haptic event (UI_GUIDELINES.md §3). Screens call these,
/// never HapticFeedback or Vibration directly.
abstract final class AppHaptics {
  /// Non-essential haptics (everything except [incoming]). Settings toggle.
  static bool enabled = true;

  /// Incoming-message pulses. Only off if the user explicitly disables it.
  static bool incomingEnabled = true;

  // Patterns: [wait, buzz, wait, buzz, ...] in ms; intensities 0-255 per segment.
  static const incomingPattern = [0, 180, 120, 180];

  /// Urgent message notification (fix 10): long, insistent.
  static const urgentPattern = [0, 600, 200, 600, 200, 600];
  static const incomingIntensities = [0, 255, 0, 255];
  static const failedPattern = [0, 60, 70, 60];
  static const failedIntensities = [0, 255, 0, 255];
  static const disconnectedPattern = [0, 110, 90, 110, 90, 110];
  static const disconnectedIntensities = [0, 170, 0, 170, 0, 170];

  /// Someone's SOS: long and unmistakable, three heavy pulses twice.
  static const sosPattern = [
    0,
    400,
    150,
    400,
    150,
    400,
    500,
    400,
    150,
    400,
    150,
    400,
  ];
  static const sosIntensities = [
    0,
    255,
    0,
    255,
    0,
    255,
    0,
    255,
    0,
    255,
    0,
    255,
  ];

  /// You reached the person you were finding.
  static const arrivedPattern = [0, 90, 80, 90];
  static const arrivedIntensities = [0, 200, 0, 200];
  static const deliveredMs = 22;
  static const deliveredAmplitude = 90;

  static bool? _hasVibrator;
  static bool? _hasAmplitude;

  /// Platform haptics only exist on phones; the web preview must not crash.
  static bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Future<void> init() async {
    if (!_supported) return;
    try {
      _hasVibrator = await Vibration.hasVibrator();
      _hasAmplitude = await Vibration.hasAmplitudeControl();
    } catch (_) {
      _hasVibrator = false;
      _hasAmplitude = false;
    }
  }

  @awaitNotRequired
  static Future<void> send() => _simple(HapticFeedback.lightImpact);
  @awaitNotRequired
  static Future<void> connected() => _simple(HapticFeedback.heavyImpact);
  @awaitNotRequired
  static Future<void> tabChange() => _simple(HapticFeedback.mediumImpact);
  @awaitNotRequired
  static Future<void> selection() => _simple(HapticFeedback.selectionClick);

  /// Someone reacted to your message (lighter than a new message).
  @awaitNotRequired
  static Future<void> reaction() => _simple(HapticFeedback.lightImpact);

  /// Long-press opened the reaction bar.
  @awaitNotRequired
  static Future<void> longPress() => _simple(HapticFeedback.mediumImpact);

  /// A swipe crossed the "reply" threshold.
  @awaitNotRequired
  static Future<void> swipeReply() => _simple(HapticFeedback.selectionClick);

  /// SOS hold: each second of the 3-second hold ticks.
  @awaitNotRequired
  static Future<void> sosTick() => _simple(HapticFeedback.mediumImpact);

  /// Your SOS went out.
  @awaitNotRequired
  static Future<void> sosSent() => _simple(HapticFeedback.heavyImpact);

  /// You long-pressed Send: the message goes out as urgent (fix 10).
  @awaitNotRequired
  static Future<void> urgent() => _simple(HapticFeedback.heavyImpact);

  /// Find screen: the arrow just lined up with the target.
  @awaitNotRequired
  static Future<void> onTarget() => _simple(HapticFeedback.selectionClick);

  /// Someone near you needs help. Like [incoming], this always plays unless
  /// incoming haptics are explicitly off.
  @awaitNotRequired
  static Future<void> sos() async {
    if (!incomingEnabled) return;
    await _pattern(
      sosPattern,
      sosIntensities,
      fallback: HapticFeedback.heavyImpact,
    );
  }

  /// A message effect, once, as it plays (DECISIONS #91).
  @awaitNotRequired
  static Future<void> effect(MessageEffect e) async {
    if (!enabled || e == MessageEffect.none) return;
    final (pattern, intensities) = switch (e) {
      MessageEffect.slam => ([0, 30, 60, 160], [0, 80, 0, 255]),
      MessageEffect.loud => ([0, 90, 50, 90, 50, 90], [0, 255, 0, 200, 0, 150]),
      MessageEffect.confetti => (
        [0, 25, 90, 25, 90, 25, 90, 25],
        [0, 140, 0, 120, 0, 100, 0, 80],
      ),
      MessageEffect.fireworks => (
        [0, 60, 500, 90, 500, 60],
        [0, 220, 0, 255, 0, 200],
      ),
      MessageEffect.lasers => ([0, 350, 150, 350], [0, 90, 0, 120]),
      _ => ([0, 25], [0, 60]), // gentle, hidden
    };
    await _pattern(pattern, intensities, fallback: HapticFeedback.lightImpact);
  }

  /// How often the SOS alarm repeats [sosPattern] (it lasts ~3.7 s).
  static const sosAlarmEvery = Duration(milliseconds: 4500);
  static Timer? _sosAlarm;

  /// Someone's SOS is on screen and not acknowledged yet: buzz [sosPattern]
  /// over and over until [stopSosAlarm] (DECISIONS #88).
  static void startSosAlarm() {
    if (_sosAlarm != null) return;
    sos();
    _sosAlarm = Timer.periodic(sosAlarmEvery, (_) => sos());
  }

  static void stopSosAlarm() {
    _sosAlarm?.cancel();
    _sosAlarm = null;
    if (!_supported) return;
    unawaited(Vibration.cancel().then((_) {}, onError: (Object _) {}));
  }

  static bool get sosAlarmRunning => _sosAlarm != null;

  @awaitNotRequired
  static Future<void> arrived() async {
    if (!enabled) return;
    await _pattern(
      arrivedPattern,
      arrivedIntensities,
      fallback: HapticFeedback.mediumImpact,
    );
  }

  @awaitNotRequired
  static Future<void> delivered() async {
    if (!enabled || !_supported) return;
    if (_hasAmplitude == true) {
      await _vibrate(duration: deliveredMs, amplitude: deliveredAmplitude);
    } else {
      await HapticFeedback.lightImpact();
    }
  }

  @awaitNotRequired
  static Future<void> incoming() async {
    if (!incomingEnabled) return;
    await _pattern(
      incomingPattern,
      incomingIntensities,
      fallback: HapticFeedback.heavyImpact,
    );
  }

  @awaitNotRequired
  static Future<void> failed() async {
    if (!enabled) return;
    await _pattern(
      failedPattern,
      failedIntensities,
      fallback: HapticFeedback.vibrate,
    );
  }

  @awaitNotRequired
  static Future<void> disconnected() async {
    if (!enabled) return;
    await _pattern(
      disconnectedPattern,
      disconnectedIntensities,
      fallback: HapticFeedback.mediumImpact,
    );
  }

  static Future<void> _simple(Future<void> Function() f) async {
    if (!enabled || !_supported) return;
    await f();
  }

  static Future<void> _pattern(
    List<int> pattern,
    List<int> intensities, {
    required Future<void> Function() fallback,
  }) async {
    if (!_supported) return;
    if (_hasVibrator != true) return fallback();
    if (_hasAmplitude == true) {
      await _vibrate(pattern: pattern, intensities: intensities);
    } else {
      await _vibrate(pattern: pattern);
    }
  }

  static Future<void> _vibrate({
    int duration = 500,
    List<int> pattern = const [],
    List<int> intensities = const [],
    int amplitude = -1,
  }) async {
    try {
      await Vibration.vibrate(
        duration: duration,
        pattern: pattern,
        intensities: intensities,
        amplitude: amplitude,
      );
    } catch (_) {
      // Haptics are best-effort; never crash the UI over them.
    }
  }
}

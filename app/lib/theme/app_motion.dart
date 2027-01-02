import 'package:flutter/widgets.dart';

import '../mood/mood.dart' show MoodKind;

/// How a ring moves: which way and how long a turn takes, how many waves run
/// around it, how high they are, and how often it swells in one turn.
typedef RingStyle = ({
  Duration turn,
  bool backwards,
  int waves,
  double height,
  int swells,
});

/// The only place durations, curves and springs are defined.
abstract final class AppMotion {
  static const fast = Duration(milliseconds: 150);
  static const normal = Duration(milliseconds: 250);
  static const slow = Duration(milliseconds: 400);

  /// One outward ripple when a message is transmitted over LoRa.
  static const ripple = Duration(milliseconds: 700);

  /// Horizontal shake when a message fails.
  static const shake = Duration(milliseconds: 450);
  static const shakeDistance = 8.0;

  /// Swipe a bubble this far (logical px) to reply to it.
  static const swipeReplyDistance = 56.0;

  /// Refresh rate of "heard 12s ago" labels.
  static const uiTick = Duration(seconds: 1);

  /// How long a message found by search stays highlighted.
  static const highlight = Duration(milliseconds: 1800);

  /// Signal bars drop to zero when no LoRa packet was heard for this long.
  static const signalStaleAfter = Duration(seconds: 90);

  /// One cycle of the radio-wave rings while scanning.
  static const scanPulse = Duration(milliseconds: 1800);

  /// Antenna wiggle on the mascot while scanning.
  static const wiggle = Duration(milliseconds: 900);

  /// Duration of the "you're on the air" celebration.
  static const celebration = Duration(milliseconds: 2600);

  // Map, location, SOS (Phase 6c)
  /// Hold the SOS button this long to send (so it can't fire from a pocket).
  static const sosHold = Duration(seconds: 3);

  /// One beat of the pulsing SOS marker / banner.
  static const sosPulse = Duration(milliseconds: 1100);

  /// Compass arrow catching up with the phone's heading.
  static const compassTurn = Duration(milliseconds: 180);

  /// Facing within this many degrees of the target counts as "on target".
  static const onTargetDegrees = 12.0;

  /// Closer than this (metres) counts as "you're here".
  static const arrivedMeters = 12.0;

  /// A shared position older than this is drawn faded.
  static const locationStaleAfter = Duration(minutes: 10);

  /// Refresh of "updated 2 min ago" and live-share countdowns.
  static const locationTick = Duration(seconds: 15);

  // Message effects (DECISIONS #91)
  static const effectBubble = Duration(milliseconds: 700);
  static const effectGentle = Duration(milliseconds: 1600);
  static const effectScreen = Duration(milliseconds: 3200);
  static const effectReduced = Duration(milliseconds: 900);

  // Mood rings (DECISIONS #140)
  /// The single turn of a ring that then rests.
  static const ringOnce = Duration(milliseconds: 2400);

  /// How the ring of each mood moves.
  static RingStyle ring(MoodKind k) => switch (k) {
    MoodKind.hyped => _ring(3, 7, 0.9, swells: 3),
    MoodKind.chill => _ring(9, 2, 0.5),
    MoodKind.happy => _ring(5, 5, 0.6, swells: 2),
    MoodKind.tired => _ring(12, 2, 0.35),
    MoodKind.overwhelmed => _ring(4, 9, 0.7, backwards: true),
    MoodKind.inThePit => _ring(3, 4, 1, swells: 2),
    MoodKind.gettingFood => _ring(6, 3, 0.6),
    MoodKind.atTheBar => _ring(7, 4, 0.5, backwards: true),
    MoodKind.bathroom => _ring(5, 6, 0.4),
    MoodKind.headingOut => _ring(4, 3, 0.8),
    MoodKind.comeFindMe => _ring(4, 5, 0.8, swells: 4),
    MoodKind.needABreak => _ring(10, 3, 0.3, backwards: true),
    MoodKind.dontDisturb => _ring(14, 1, 0.2),
    MoodKind.lowBattery => _ring(8, 1, 0.5, swells: 2),
  };

  static RingStyle _ring(
    int seconds,
    int waves,
    double height, {
    int swells = 1,
    bool backwards = false,
  }) => (
    turn: Duration(seconds: seconds),
    backwards: backwards,
    waves: waves,
    height: height,
    swells: swells,
  );

  static const standard = Curves.easeOutCubic;
  static const emphasized = Curves.easeOutBack;
  static const exit = Curves.easeInCubic;
  static const rippleCurve = Curves.easeOut;

  /// Quick, nearly-critically-damped spring (snaps into place).
  static const springSnappy = SpringDescription(
    mass: 1,
    stiffness: 520,
    damping: 34,
  );

  /// Bouncier spring (visible overshoot) for celebratory moments.
  static const springBouncy = SpringDescription(
    mass: 1,
    stiffness: 320,
    damping: 13,
  );

  /// Tab icon bounce: 1.0 -> 1.15 -> 1.0.
  static const tabBounceScale = 1.15;

  /// True when the OS asks for reduced motion. Springs, shakes and ripples are
  /// then replaced with short fades (UI_GUIDELINES.md §1 Accessibility).
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// [normal] normally, [fast] under reduced motion.
  static Duration adaptive(BuildContext context) =>
      reduced(context) ? fast : normal;
}

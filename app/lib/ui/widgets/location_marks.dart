import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../chat/chat_service.dart';
import '../../chat/models.dart';
import '../../protocol/payloads.dart' show PlaceType;
import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import '../format.dart';
import 'signal_bars.dart';

/// Marker color for a shared location: SOS red, live accent, pin neutral,
/// faded once it's old.
Color markerColor(SharedLocation l, DateTime now) {
  if (l.kind == LocationKind.sos && !l.ended) return AppColors.sos;
  if (now.difference(l.updatedAt) > AppMotion.locationStaleAfter) {
    return AppColors.markerStale;
  }
  return l.isActive(now) ? AppColors.markerLive : AppColors.markerPin;
}

/// A person on the map or radar: their initial in a colored circle.
/// An active SOS pulses (a steady ring under reduce-motion).
class PersonMarker extends StatelessWidget {
  const PersonMarker({
    super.key,
    required this.name,
    required this.location,
    required this.now,
    this.onTap,
  });
  final String name;
  final SharedLocation location;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final color = markerColor(location, now);
    final sos = location.kind == LocationKind.sos && !location.ended;
    final initial = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    Widget dot = Container(
      width: AppSizes.mapMarker - 8,
      height: AppSizes.mapMarker - 8,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.background, width: 2),
      ),
      child: sos
          ? Icon(AppIcons.sos, size: AppSizes.iconDense, color: AppColors.onSos)
          : Text(
              initial,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: AppColors.markerText,
                fontWeight: FontWeight.w700,
              ),
            ),
    );
    if (sos) dot = SosPulse(child: dot);
    return Semantics(
      button: onTap != null,
      label: sos ? '$name needs help' : name,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox.square(
          dimension: AppSizes.minTapTarget,
          child: Center(child: dot),
        ),
      ),
    );
  }
}

/// A place on the map or radar: its icon on a rounded square, so it doesn't
/// look like a person. A meet-up is filled in: it's the one to go to.
class PlaceMarker extends StatelessWidget {
  const PlaceMarker({super.key, required this.place, this.onTap});
  final Place place;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final meet = place.kind == PlaceType.meetUp;
    return Semantics(
      button: onTap != null,
      label: 'Place: ${place.label}',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox.square(
          dimension: AppSizes.minTapTarget,
          child: Center(
            child: Container(
              width: AppSizes.mapMarker - 8,
              height: AppSizes.mapMarker - 8,
              decoration: BoxDecoration(
                color: meet ? AppColors.accent : AppColors.surfaceRaised,
                borderRadius: BorderRadius.circular(AppSizes.radiusSmall),
                border: Border.all(color: AppColors.accent, width: 2),
              ),
              child: Icon(
                AppIcons.place(place.kind),
                size: AppSizes.iconDense,
                color: meet ? AppColors.textOnAccent : AppColors.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A pulsing red ring behind [child] (SOS). Under reduce-motion: a still ring.
class SosPulse extends StatelessWidget {
  const SosPulse({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ring = Container(
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        color: AppColors.sosSurface,
      ),
    );
    if (AppMotion.reduced(context)) {
      return Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(child: Transform.scale(scale: 1.35, child: ring)),
          child,
        ],
      );
    }
    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: ring
              .animate(onPlay: (c) => c.repeat())
              .scale(
                begin: const Offset(1, 1),
                end: const Offset(1.9, 1.9),
                duration: AppMotion.sosPulse,
                curve: AppMotion.standard,
              )
              .fadeOut(duration: AppMotion.sosPulse),
        ),
        child,
      ],
    );
  }
}

/// You: a blue dot with an accuracy halo.
class MeDot extends StatelessWidget {
  const MeDot({super.key, this.size = AppSizes.meDot});
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'You',
    child: Container(
      width: size * 2,
      height: size * 2,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.meAccuracy,
        shape: BoxShape.circle,
      ),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: AppColors.me,
          shape: BoxShape.circle,
          border: Border.all(color: AppColors.textPrimary, width: 2.5),
        ),
      ),
    ),
  );
}

/// Signal of someone's latest location update: bars, and a plain warning
/// on a weak link (some updates may be lost, DECISIONS #66).
class LocationSignal extends StatelessWidget {
  const LocationSignal({super.key, required this.rssi, required this.now});
  final int rssi;
  final DateTime now;

  /// Same threshold as the DM weak-link retry waits.
  static bool isWeak(int rssi) => rssi < ChatService.weakLinkDbm;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final weak = isWeak(rssi);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SignalBars(level: rssiLevel(rssi, now, now)),
        const SizedBox(width: AppSizes.gap),
        Flexible(
          child: Text(
            weak
                ? 'Weak signal ($rssi dBm): some updates may not arrive'
                : 'Signal $rssi dBm',
            style: text.labelLarge?.copyWith(
              color: weak ? AppColors.warning : AppColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

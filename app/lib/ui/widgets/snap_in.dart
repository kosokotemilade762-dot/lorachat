import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import '../../theme/app_motion.dart';

/// Plays a quick spring "snap" scale (0.8 -> 1.0) once when first shown.
/// Used when a board connects (UI_GUIDELINES.md §1 Pairing).
class SnapIn extends StatefulWidget {
  const SnapIn({super.key, required this.child});
  final Widget child;

  @override
  State<SnapIn> createState() => _SnapInState();
}

class _SnapInState extends State<SnapIn> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!AppMotion.reduced(context)) {
      _c.animateWith(SpringSimulation(AppMotion.springSnappy, 0.8, 1.0, 0));
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, child) => Transform.scale(scale: _c.value, child: child),
    child: widget.child,
  );
}

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../theme/app_motion.dart';

/// Rebuilds [builder] now and then, so "heard 12s ago" and "43 min left" stay
/// true when nothing else happens.
class ClockTick extends StatefulWidget {
  const ClockTick({
    super.key,
    this.every = AppMotion.locationTick,
    required this.builder,
  });
  final Duration every;
  final WidgetBuilder builder;

  @override
  State<ClockTick> createState() => _ClockTickState();
}

class _ClockTickState extends State<ClockTick> {
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(widget.every, (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_sizes.dart';
import 'glass.dart';

class AppTab {
  const AppTab({required this.label, required this.icon, this.badge});
  final String label;
  final IconData Function({bool active}) icon;

  /// Shows a dot; the words are for screen readers.
  final String? badge;
}

/// Bottom tab bar: a glass pill that floats over the lists, with a bubble that
/// slides to the selected tab (DECISIONS #98). The selected icon
/// switches light -> fill with a spring bounce (1.0 -> ~1.15 -> 1.0), plus the tab-change haptic (UI_GUIDELINES.md §1, §3).
class AppTabBar extends StatelessWidget {
  const AppTabBar({
    super.key,
    required this.tabs,
    required this.index,
    required this.onSelect,
  });
  final List<AppTab> tabs;
  final int index;
  final ValueChanged<int> onSelect;

  /// Space between the pill's edge and the bubble.
  static const _inset = 4.0;

  /// Clear of the phone's own buttons; an iPhone's home line may be close.
  static double _below(BuildContext context) {
    final system = MediaQuery.viewPaddingOf(context).bottom;
    return Theme.of(context).platform == TargetPlatform.iOS
        ? max(AppSizes.gap, system - AppSizes.gapLarge)
        : system + AppSizes.gap;
  }

  @override
  Widget build(BuildContext context) {
    final round = BorderRadius.circular(AppSizes.tabBarHeight / 2);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSizes.tabBarMargin,
        AppSizes.gap,
        AppSizes.tabBarMargin,
        _below(context),
      ),
      child: Container(
        // The glass edge alone can't be seen on a light page.
        foregroundDecoration: BoxDecoration(
          borderRadius: round,
          border: AppColors.palette.isDark
              ? null
              : Border.all(color: AppColors.outline),
        ),
        child: GlassSurface(
        borderRadius: round,
        child: SizedBox(
          height: AppSizes.tabBarHeight,
          child: Padding(
            padding: const EdgeInsets.all(_inset),
            child: Stack(
              children: [
                AnimatedAlign(
                  alignment: Alignment(-1 + 2 * index / (tabs.length - 1), 0),
                  duration: AppMotion.reduced(context)
                      ? Duration.zero
                      : AppMotion.normal,
                  curve: AppMotion.standard,
                  child: FractionallySizedBox(
                    widthFactor: 1 / tabs.length,
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: AppColors.accent.withValues(alpha: 0.16),
                        shape: const StadiumBorder(),
                      ),
                    ),
                  ),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < tabs.length; i++)
                      Expanded(
                        child: _TabItem(
                          tab: tabs[i],
                          selected: i == index,
                          onTap: () {
                            if (i == index) return;
                            AppHaptics.tabChange();
                            onSelect(i);
                          },
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }
}

class _TabItem extends StatefulWidget {
  const _TabItem({
    required this.tab,
    required this.selected,
    required this.onTap,
  });
  final AppTab tab;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_TabItem> createState() => _TabItemState();
}

class _TabItemState extends State<_TabItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scale = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );

  /// Initial velocity that makes [AppMotion.springBouncy] peak near
  /// [AppMotion.tabBounceScale] before settling back at 1.0.
  static const _kick = 3.6;

  @override
  void didUpdateWidget(_TabItem old) {
    super.didUpdateWidget(old);
    if (!old.selected && widget.selected && !AppMotion.reduced(context)) {
      _scale.animateWith(SpringSimulation(AppMotion.springBouncy, 1, 1, _kick));
    }
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.selected ? AppColors.accent : AppColors.textSecondary;
    final text = Theme.of(context).textTheme;
    return Semantics(
      selected: widget.selected,
      button: true,
      label: widget.tab.label,
      value: widget.tab.badge,
      child: InkResponse(
        onTap: widget.onTap,
        containedInkWell: true,
        highlightShape: BoxShape.rectangle,
        customBorder: const StadiumBorder(),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTapTarget),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedBuilder(
                animation: _scale,
                builder: (context, child) =>
                    Transform.scale(scale: _scale.value, child: child),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedSwitcher(
                      duration: AppMotion.fast,
                      child: Icon(
                        widget.tab.icon(active: widget.selected),
                        key: ValueKey(widget.selected),
                        size: AppSizes.iconTabBar,
                        color: color,
                      ),
                    ),
                    if (widget.tab.badge != null)
                      Positioned(
                        right: -2,
                        top: -2,
                        child: SizedBox.square(
                          dimension: 10,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppColors.accent,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                widget.tab.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                // The bar has a fixed height; bigger text would be cut off.
                textScaler: MediaQuery.textScalerOf(
                  context,
                ).clamp(maxScaleFactor: 1.3),
                style: text.labelMedium?.copyWith(
                  color: color,
                  fontWeight: widget.selected
                      ? FontWeight.w700
                      : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

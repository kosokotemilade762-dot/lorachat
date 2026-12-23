import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';

import '../../settings/app_settings.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_sizes.dart';

/// The Liquid Glass look (DECISIONS #90): what's behind is blurred, with a
/// light tint, a bright thin edge and a soft highlight. Used on the tab bar,
/// headers, message box, menus and sheets. Never inside list rows (each one
/// costs a blur), and chat bubbles stay solid.
///
/// With "Reduce glass" on, or when the phone asks for high contrast, it's a
/// plain solid surface.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.edge = GlassEdge.all,
  });
  final Widget child;
  final BorderRadius borderRadius;
  final GlassEdge edge;

  static const _blur = 18.0;
  static const _tint = 0.72;

  static bool reduced(BuildContext context) =>
      MediaQuery.highContrastOf(context) ||
      (context.watch<AppSettings?>()?.reduceGlass ?? false);

  @override
  Widget build(BuildContext context) {
    final solid = reduced(context);
    final dark = AppColors.palette.isDark;
    final side = BorderSide(
      color: solid
          ? AppColors.outline
          : AppColors.glassEdge.withValues(alpha: dark ? 0.18 : 0.7),
    );
    final box = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: edge == GlassEdge.all ? borderRadius : null,
        color: solid ? AppColors.surface : null,
        gradient: solid
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.alphaBlend(
                    AppColors.glassEdge.withValues(alpha: dark ? 0.06 : 0.4),
                    AppColors.surface,
                  ).withValues(alpha: _tint),
                  AppColors.surface.withValues(alpha: _tint),
                ],
              ),
        border: switch (edge) {
          GlassEdge.all => Border.fromBorderSide(side),
          GlassEdge.top => Border(top: side),
          GlassEdge.bottom => Border(bottom: side),
        },
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
    return ClipRRect(
      borderRadius: borderRadius,
      child: solid
          ? box
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: _blur, sigmaY: _blur),
              child: box,
            ),
    );
  }
}

/// Where the bright line goes.
enum GlassEdge { all, top, bottom }

/// [showModalBottomSheet] with a glass sheet.
Future<T?> showGlassSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool isDismissible = true,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: isScrollControlled,
  isDismissible: isDismissible,
  backgroundColor: AppColors.transparent,
  elevation: 0,
  showDragHandle: false,
  builder: (sheet) => GlassSurface(
    borderRadius: const BorderRadius.vertical(
      top: Radius.circular(AppSizes.radiusSheet),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.textSecondary.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        Flexible(child: builder(sheet)),
      ],
    ),
  ),
);

/// A glass header (and optional glass footer) floating over a list. The list
/// gets the padding that keeps its first and last rows clear of them.
class GlassScaffoldBody extends StatefulWidget {
  const GlassScaffoldBody({
    super.key,
    required this.header,
    required this.builder,
    this.footer,
  });
  final Widget header;
  final Widget? footer;
  final Widget Function(BuildContext context, EdgeInsets padding) builder;

  @override
  State<GlassScaffoldBody> createState() => _GlassScaffoldBodyState();
}

class _GlassScaffoldBodyState extends State<GlassScaffoldBody> {
  // Close guesses, so the first frame already looks right.
  double _top = 60;
  double _bottom = 68;

  void _set(void Function() change) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(change);
    });
  }

  @override
  Widget build(BuildContext context) {
    final footer = widget.footer;
    return Stack(
      children: [
        Positioned.fill(
          child: widget.builder(
            context,
            EdgeInsets.only(
              top: _top,
              bottom: footer == null
                  ? MediaQuery.paddingOf(context).bottom
                  : _bottom,
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: MeasureHeight(
            onChange: (h) => _set(() => _top = h),
            child: GlassSurface(edge: GlassEdge.bottom, child: widget.header),
          ),
        ),
        if (footer != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: MeasureHeight(
              onChange: (h) => _set(() => _bottom = h),
              child: GlassSurface(edge: GlassEdge.top, child: footer),
            ),
          ),
      ],
    );
  }
}

/// Reports its child's height whenever it changes.
class MeasureHeight extends SingleChildRenderObjectWidget {
  const MeasureHeight({
    super.key,
    required this.onChange,
    required super.child,
  });
  final ValueChanged<double> onChange;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _MeasureHeight(onChange);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _MeasureHeight).onChange = onChange;
}

class _MeasureHeight extends RenderProxyBox {
  _MeasureHeight(this.onChange);
  ValueChanged<double> onChange;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == _last) return;
    _last = size.height;
    onChange(size.height);
  }
}

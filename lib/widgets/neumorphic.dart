import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

// Gene - Dec, 4, 2026: Shared neumorphic surface, well, toggle, and button primitives.

/// Elevation style for a neumorphic surface.
enum NeuSurfaceKind { raised, convex, recessed, flat }

/// Depth preset controlling shadow offset and blur radius.
enum NeuDepth { subtle, medium, strong }

class _NeuMetrics {
  final double outerOffset;
  final double outerBlur;
  final double innerOffset;
  final double innerBlur;

  const _NeuMetrics({
    required this.outerOffset,
    required this.outerBlur,
    required this.innerOffset,
    required this.innerBlur,
  });

  static _NeuMetrics of(NeuDepth depth) {
    switch (depth) {
      case NeuDepth.subtle:
        return const _NeuMetrics(
          outerOffset: 2.5,
          outerBlur: 5.5,
          innerOffset: 2.0,
          innerBlur: 4.0,
        );
      case NeuDepth.medium:
        return const _NeuMetrics(
          outerOffset: 4.5,
          outerBlur: 10.0,
          innerOffset: 3.0,
          innerBlur: 6.5,
        );
      case NeuDepth.strong:
        return const _NeuMetrics(
          outerOffset: 7.0,
          outerBlur: 16.0,
          innerOffset: 4.5,
          innerBlur: 9.0,
        );
    }
  }
}

/// Paints concave inner shadows clipped to a rounded rectangle or circle.
class NeuInsetShadowPainter extends CustomPainter {
  final double borderRadius;
  final bool isCircle;
  final double offset;
  final double blur;
  final Color darkColor;
  final Color lightColor;

  const NeuInsetShadowPainter({
    required this.borderRadius,
    this.isCircle = false,
    required this.offset,
    required this.blur,
    required this.darkColor,
    required this.lightColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final rect = Offset.zero & size;
    final sigma = blur * 0.5;
    final outerBounds = rect.inflate(blur * 3 + offset * 2);

    canvas.save();
    if (isCircle) {
      canvas.clipPath(Path()..addOval(rect));
      _paintShadowLayer(
        canvas,
        outerBounds,
        Path()..addOval(rect.shift(Offset(offset, offset))),
        darkColor,
        sigma,
      );
      _paintShadowLayer(
        canvas,
        outerBounds,
        Path()..addOval(rect.shift(Offset(-offset, -offset))),
        lightColor,
        sigma,
      );
    } else {
      final rrect = RRect.fromRectAndRadius(rect, Radius.circular(borderRadius));
      canvas.clipRRect(rrect);
      _paintShadowLayer(
        canvas,
        outerBounds,
        Path()..addRRect(rrect.shift(Offset(offset, offset))),
        darkColor,
        sigma,
      );
      _paintShadowLayer(
        canvas,
        outerBounds,
        Path()..addRRect(rrect.shift(Offset(-offset, -offset))),
        lightColor,
        sigma,
      );
    }
    canvas.restore();
  }

  void _paintShadowLayer(
    Canvas canvas,
    Rect outerBounds,
    Path innerCutout,
    Color color,
    double sigma,
  ) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(outerBounds)
      ..addPath(innerCutout, Offset.zero);
    final paint = Paint()
      ..color = color
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant NeuInsetShadowPainter oldDelegate) {
    return borderRadius != oldDelegate.borderRadius ||
        isCircle != oldDelegate.isCircle ||
        offset != oldDelegate.offset ||
        blur != oldDelegate.blur ||
        darkColor != oldDelegate.darkColor ||
        lightColor != oldDelegate.lightColor;
  }
}

/// Core soft-UI container supporting extruded, convex, recessed, and flat surfaces.
// Gene - Dec, 4, 2026: Add isModalShell for dialogs over dark scrims and snap on brightness change
class NeuBox extends StatefulWidget {
  final Widget? child;
  final NeuSurfaceKind kind;
  final NeuDepth depth;
  final double borderRadius;
  final bool isCircle;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;
  final Color? color;
  final Color? borderColor;
  final double borderWidth;
  final Clip clipBehavior;
  final Duration? duration;
  final bool overlayInsetShadow;
  final bool isModalShell;

  const NeuBox({
    super.key,
    this.child,
    this.kind = NeuSurfaceKind.raised,
    this.depth = NeuDepth.medium,
    this.borderRadius = 12,
    this.isCircle = false,
    this.padding,
    this.margin,
    this.width,
    this.height,
    this.color,
    this.borderColor,
    this.borderWidth = 1.0,
    this.clipBehavior = Clip.none,
    this.duration,
    this.overlayInsetShadow = false,
    this.isModalShell = false,
  });

  @override
  State<NeuBox> createState() => _NeuBoxState();
}

class _NeuBoxState extends State<NeuBox> {
  Brightness? _lastBrightness;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final brightnessChanged =
        _lastBrightness != null && _lastBrightness != colors.brightness;
    _lastBrightness = colors.brightness;

    final metrics = _NeuMetrics.of(widget.depth);
    final radius = widget.isCircle ? null : BorderRadius.circular(widget.borderRadius);
    final shape = widget.isCircle ? BoxShape.circle : BoxShape.rectangle;

    final decoration = _buildDecoration(colors, metrics, radius, shape);
    Widget content = widget.child ?? const SizedBox.shrink();

    if (widget.kind == NeuSurfaceKind.recessed) {
      final insetPainter = NeuInsetShadowPainter(
        borderRadius: widget.borderRadius,
        isCircle: widget.isCircle,
        offset: metrics.innerOffset,
        blur: metrics.innerBlur,
        darkColor: colors.neuShadowDark.withValues(alpha: colors.isDark ? 0.85 : 0.72),
        lightColor: colors.neuShadowLight.withValues(alpha: colors.isDark ? 0.48 : 0.82),
      );
      if (widget.padding != null) {
        content = Padding(padding: widget.padding!, child: content);
      }
      content = CustomPaint(
        painter: widget.overlayInsetShadow ? null : insetPainter,
        foregroundPainter: widget.overlayInsetShadow ? insetPainter : null,
        child: content,
      );
    }

    final effectivePadding =
        widget.kind == NeuSurfaceKind.recessed ? null : widget.padding;

    if (widget.duration != null) {
      return AnimatedContainer(
        duration: brightnessChanged ? Duration.zero : widget.duration!,
        curve: Curves.easeOutCubic,
        width: widget.width,
        height: widget.height,
        margin: widget.margin,
        padding: effectivePadding,
        decoration: decoration,
        clipBehavior: widget.clipBehavior,
        child: content,
      );
    }

    return Container(
      width: widget.width,
      height: widget.height,
      margin: widget.margin,
      padding: effectivePadding,
      decoration: decoration,
      clipBehavior: widget.clipBehavior,
      child: content,
    );
  }

  BoxDecoration _buildDecoration(
    AppColors colors,
    _NeuMetrics metrics,
    BorderRadius? radius,
    BoxShape shape,
  ) {
    switch (widget.kind) {
      case NeuSurfaceKind.raised:
      case NeuSurfaceKind.convex:
        final useSolidTint = widget.color != null;
        final isConvex = widget.kind == NeuSurfaceKind.convex;
        final gradient = useSolidTint
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: isConvex
                    ? [
                        Color.lerp(colors.neuSurfaceLight, Colors.white, colors.isDark ? 0.03 : 0.12)!,
                        colors.neuSurfaceDark,
                      ]
                    : [colors.neuSurfaceLight, colors.neuSurfaceDark],
              );

        return BoxDecoration(
          color: useSolidTint ? widget.color : null,
          gradient: gradient,
          shape: shape,
          borderRadius: radius,
          border: Border.all(
            color: widget.borderColor ?? colors.neuRim,
            width: widget.borderWidth,
          ),
          boxShadow: widget.isModalShell
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: colors.isDark ? 0.62 : 0.24),
                    offset: const Offset(0, 14),
                    blurRadius: 32,
                  ),
                ]
              : [
                  BoxShadow(
                    color: colors.neuShadowLight.withValues(alpha: colors.isDark ? 0.75 : 0.9),
                    offset: Offset(-metrics.outerOffset, -metrics.outerOffset),
                    blurRadius: metrics.outerBlur,
                  ),
                  BoxShadow(
                    color: colors.neuShadowDark.withValues(alpha: colors.isDark ? 0.92 : 0.72),
                    offset: Offset(metrics.outerOffset, metrics.outerOffset),
                    blurRadius: metrics.outerBlur,
                  ),
                ],
        );

      case NeuSurfaceKind.recessed:
        return BoxDecoration(
          color: widget.color ?? colors.neuRecessed,
          shape: shape,
          borderRadius: radius,
          border: Border.all(
            color: widget.borderColor ?? colors.border.withValues(alpha: 0.65),
            width: widget.borderWidth,
          ),
        );

      case NeuSurfaceKind.flat:
        return BoxDecoration(
          color: widget.color ?? colors.disabledBg,
          shape: shape,
          borderRadius: radius,
          border: Border.all(
            color: widget.borderColor ?? colors.border.withValues(alpha: 0.5),
            width: widget.borderWidth,
          ),
        );
    }
  }
}

/// Tactile interactive surface that lifts on hover and presses inward on tap.
class NeuInteractive extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final bool isActive;
  final NeuDepth depth;
  final double borderRadius;
  final bool isCircle;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;
  final Color? color;
  final Color? activeColor;
  final Color? borderColor;
  final Color? activeBorderColor;
  final String? tooltip;

  const NeuInteractive({
    super.key,
    required this.child,
    this.onTap,
    this.isActive = false,
    this.depth = NeuDepth.subtle,
    this.borderRadius = 10,
    this.isCircle = false,
    this.padding,
    this.margin,
    this.width,
    this.height,
    this.color,
    this.activeColor,
    this.borderColor,
    this.activeBorderColor,
    this.tooltip,
  });

  @override
  State<NeuInteractive> createState() => _NeuInteractiveState();
}

class _NeuInteractiveState extends State<NeuInteractive> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final enabled = widget.onTap != null;

    final NeuSurfaceKind kind;
    Color? fillColor = widget.color;
    Color? border = widget.borderColor;

    if (!enabled) {
      kind = NeuSurfaceKind.flat;
      fillColor = widget.color ?? colors.disabledBg;
      border = widget.borderColor ?? colors.border.withValues(alpha: 0.45);
    } else if (_pressed || widget.isActive) {
      kind = NeuSurfaceKind.recessed;
      if (widget.isActive) {
        fillColor = widget.activeColor ?? colors.selectedBg;
        border = widget.activeBorderColor ?? colors.selectedBorder;
      } else {
        border = widget.borderColor ?? colors.borderSubtle;
      }
    } else if (_hovered) {
      kind = NeuSurfaceKind.convex;
      border = widget.borderColor ?? colors.borderSubtle;
    } else {
      kind = NeuSurfaceKind.convex;
    }

    final shapeBorder = widget.isCircle
        ? const CircleBorder()
        : RoundedRectangleBorder(borderRadius: BorderRadius.circular(widget.borderRadius));

    Widget surface = NeuBox(
      kind: kind,
      depth: widget.depth,
      borderRadius: widget.borderRadius,
      isCircle: widget.isCircle,
      width: widget.width,
      height: widget.height,
      margin: widget.margin,
      color: fillColor,
      borderColor: border,
      clipBehavior: Clip.antiAlias,
      duration: const Duration(milliseconds: 130),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: widget.onTap,
          onHover: enabled ? (v) => setState(() => _hovered = v) : null,
          onHighlightChanged: enabled ? (v) => setState(() => _pressed = v) : null,
          customBorder: shapeBorder,
          splashColor: colors.accent.withValues(alpha: 0.08),
          highlightColor: Colors.transparent,
          hoverColor: Colors.transparent,
          child: Padding(
            padding: widget.padding ?? EdgeInsets.zero,
            child: widget.child,
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      surface = Tooltip(message: widget.tooltip!, child: surface);
    }
    return surface;
  }
}

/// Recessed well container that highlights its rim when a descendant input has focus.
class NeuWell extends StatefulWidget {
  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final double? height;
  final Color? color;

  const NeuWell({
    super.key,
    required this.child,
    this.borderRadius = 10,
    this.padding,
    this.height,
    this.color,
  });

  @override
  State<NeuWell> createState() => _NeuWellState();
}

class _NeuWellState extends State<NeuWell> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (_focused != focused) {
          setState(() => _focused = focused);
        }
      },
      child: NeuBox(
        kind: NeuSurfaceKind.recessed,
        depth: NeuDepth.subtle,
        borderRadius: widget.borderRadius,
        height: widget.height,
        padding: widget.padding,
        color: widget.color ?? colors.inputBg,
        borderColor: _focused
            ? colors.inputFocusBorder
            : colors.border.withValues(alpha: 0.6),
        duration: const Duration(milliseconds: 130),
        child: widget.child,
      ),
    );
  }
}

/// Recessed groove holding segmented mode pills.
class NeuSegmentedTrack extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  const NeuSegmentedTrack({
    super.key,
    required this.child,
    this.borderRadius = 11,
    this.padding = const EdgeInsets.all(3),
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return NeuBox(
      kind: NeuSurfaceKind.recessed,
      depth: NeuDepth.subtle,
      borderRadius: borderRadius,
      padding: padding,
      color: colors.neuRecessed,
      child: child,
    );
  }
}

/// Single option pill inside a [NeuSegmentedTrack].
class NeuSegment extends StatefulWidget {
  final Widget child;
  final bool selected;
  final VoidCallback? onTap;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final bool useAccentFill;
  final String? tooltip;

  const NeuSegment({
    super.key,
    required this.child,
    required this.selected,
    this.onTap,
    this.borderRadius = 8,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    this.useAccentFill = false,
    this.tooltip,
  });

  @override
  State<NeuSegment> createState() => _NeuSegmentState();
}

class _NeuSegmentState extends State<NeuSegment> {
  bool _hovered = false;
  Brightness? _lastBrightness;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final brightnessChanged =
        _lastBrightness != null && _lastBrightness != colors.brightness;
    _lastBrightness = colors.brightness;
    final enabled = widget.onTap != null;

    BoxDecoration decoration;
    if (widget.selected) {
      if (widget.useAccentFill) {
        decoration = BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [colors.accentLight, colors.accentDeep],
          ),
          borderRadius: BorderRadius.circular(widget.borderRadius),
          border: Border.all(
            color: Colors.white.withValues(alpha: colors.isDark ? 0.2 : 0.35),
          ),
          boxShadow: [
            BoxShadow(
              color: colors.neuShadowDark.withValues(alpha: colors.isDark ? 0.75 : 0.45),
              offset: const Offset(1.5, 1.5),
              blurRadius: 4,
            ),
          ],
        );
      } else {
        decoration = BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [colors.neuSurfaceLight, colors.neuSurfaceDark],
          ),
          borderRadius: BorderRadius.circular(widget.borderRadius),
          border: Border.all(color: colors.neuRim),
          boxShadow: [
            BoxShadow(
              color: colors.neuShadowLight.withValues(alpha: colors.isDark ? 0.5 : 0.7),
              offset: const Offset(-1.5, -1.5),
              blurRadius: 3.5,
            ),
            BoxShadow(
              color: colors.neuShadowDark.withValues(alpha: colors.isDark ? 0.75 : 0.48),
              offset: const Offset(1.5, 1.5),
              blurRadius: 3.5,
            ),
          ],
        );
      }
    } else {
      decoration = BoxDecoration(
        color: _hovered && enabled
            ? colors.hoverBg.withValues(alpha: 0.4)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(widget.borderRadius),
      );
    }

    Widget item = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: widget.onTap,
        onHover: enabled ? (v) => setState(() => _hovered = v) : null,
        borderRadius: BorderRadius.circular(widget.borderRadius),
        splashColor: colors.accent.withValues(alpha: 0.08),
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        child: AnimatedContainer(
          duration: brightnessChanged
              ? Duration.zero
              : const Duration(milliseconds: 130),
          curve: Curves.easeOutCubic,
          padding: widget.padding,
          decoration: decoration,
          child: widget.child,
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      item = Tooltip(message: widget.tooltip!, child: item);
    }
    return item;
  }
}

/// Decorative gradient + soft-shadow shell around native primary CTA buttons.
class NeuAccentButtonShell extends StatelessWidget {
  final Widget child;
  final bool enabled;
  final double borderRadius;
  final Color? startColor;
  final Color? endColor;

  const NeuAccentButtonShell({
    super.key,
    required this.child,
    this.enabled = true,
    this.borderRadius = 10,
    this.startColor,
    this.endColor,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final radius = BorderRadius.circular(borderRadius);

    if (!enabled) {
      return Container(
        decoration: BoxDecoration(
          color: colors.disabledBg,
          borderRadius: radius,
          border: Border.all(color: colors.border.withValues(alpha: 0.5)),
        ),
        child: child,
      );
    }

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            startColor ?? colors.accentLight,
            endColor ?? colors.accentDeep,
          ],
        ),
        borderRadius: radius,
        border: Border.all(
          color: Colors.white.withValues(alpha: colors.isDark ? 0.18 : 0.35),
        ),
        boxShadow: [
          BoxShadow(
            color: colors.neuShadowLight.withValues(alpha: colors.isDark ? 0.55 : 0.75),
            offset: const Offset(-2, -2),
            blurRadius: 5,
          ),
          BoxShadow(
            color: colors.neuShadowDark.withValues(alpha: colors.isDark ? 0.85 : 0.65),
            offset: const Offset(2.5, 2.5),
            blurRadius: 6,
          ),
        ],
      ),
      child: child,
    );
  }
}

/// Soft raised shell around native OutlinedButton controls.
class NeuOutlinedButtonShell extends StatelessWidget {
  final Widget child;
  final double borderRadius;

  const NeuOutlinedButtonShell({
    super.key,
    required this.child,
    this.borderRadius = 8,
  });

  @override
  Widget build(BuildContext context) {
    return NeuBox(
      kind: NeuSurfaceKind.convex,
      depth: NeuDepth.subtle,
      borderRadius: borderRadius,
      child: child,
    );
  }
}

/// Circular or rounded-square embossed icon badge for headers and empty states.
class NeuIconMedallion extends StatelessWidget {
  final IconData icon;
  final double size;
  final double iconSize;
  final Color? iconColor;
  final Color? backgroundColor;
  final bool isCircle;
  final double borderRadius;

  const NeuIconMedallion({
    super.key,
    required this.icon,
    this.size = 44,
    this.iconSize = 20,
    this.iconColor,
    this.backgroundColor,
    this.isCircle = false,
    this.borderRadius = 12,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return NeuBox(
      kind: NeuSurfaceKind.convex,
      depth: NeuDepth.subtle,
      width: size,
      height: size,
      isCircle: isCircle,
      borderRadius: borderRadius,
      color: backgroundColor,
      child: Center(
        child: Icon(
          icon,
          size: iconSize,
          color: iconColor ?? colors.accent,
        ),
      ),
    );
  }
}

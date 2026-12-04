import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// A one-pixel divider that can be dragged to resize the panel beside it.
/// The hit area is wider than the line so it stays grabbable.
class DragHandle extends StatefulWidget {
  /// Positive delta means the pointer moved right.
  final ValueChanged<double> onDrag;

  const DragHandle({super.key, required this.onDrag});

  @override
  State<DragHandle> createState() => _DragHandleState();
}

class _DragHandleState extends State<DragHandle> {
  bool _active = false;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _active = true),
      onExit: (_) => setState(() => _active = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
        // Gene - Dec, 4, 2026: Replace 1px divider line with a centered pill grip
        child: SizedBox(
          width: 12,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: _active ? 4 : 3,
              height: _active ? 48 : 34,
              decoration: BoxDecoration(
                color: _active ? colors.accent : colors.neuSurfaceLight,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: _active ? colors.accent : colors.borderSubtle.withValues(alpha: 0.7),
                  width: 0.8,
                ),
                boxShadow: [
                  BoxShadow(
                    color: colors.neuShadowDark.withValues(alpha: colors.isDark ? 0.65 : 0.45),
                    offset: const Offset(1, 1),
                    blurRadius: 2,
                  ),
                ],
              ),
            ),
          ),
        ),
        /*
        child: SizedBox(
          width: 7,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: _active ? 3 : 1,
              color: _active ? colors.accent : colors.border,
            ),
          ),
        ),
        */
      ),
    );
  }
}

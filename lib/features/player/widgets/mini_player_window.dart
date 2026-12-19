import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// 同一播放会话反复缩小、还原时保留用户选择。键盘临时压缩可用空间时不覆盖它。
class MiniPlayerPlacement {
  bool _right = true;
  double? _centerY;
  double _scale = 1;
  bool _expanded = false;
}

class MiniPlayerWindow extends StatefulWidget {
  const MiniPlayerWindow({
    super.key,
    required this.placement,
    required this.portrait,
    required this.video,
    required this.controls,
    required this.onTap,
  });

  final MiniPlayerPlacement placement;
  final bool portrait;
  final Widget video;
  final Widget? controls;
  final VoidCallback onTap;

  @override
  State<MiniPlayerWindow> createState() => _MiniPlayerWindowState();
}

class _MiniPlayerWindowState extends State<MiniPlayerWindow>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: 1,
  );
  Rect? _animateFrom;
  Rect? _moving;
  late Rect _start;
  Offset? _anchor;
  int _pointers = 0;

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  void _animateFromRect(Rect rect) {
    setState(() {
      _animateFrom = rect;
      _moving = null;
    });
    _animation.forward(from: 0);
  }

  void _releasePointer(PointerEvent event) {
    // ScaleGestureRecognizer 在手指数改变时也会结束一段手势。
    // 等最后一个触点离开，避免双指切回单指时突然吸边。
    if (--_pointers == 0) _snap();
  }

  void _snap() {
    final rect = _moving;
    if (rect == null) return;
    final bounds = _WindowBounds(MediaQuery.of(context), widget.portrait);
    final placement = widget.placement;
    if (rect.width < bounds.area.width) {
      placement._right = rect.center.dx >= bounds.area.center.dx;
    }
    placement._centerY = rect.center.dy;
    _animateFromRect(rect);
  }

  void _update(ScaleUpdateDetails event, _WindowBounds bounds) {
    if (_start.width <= 0) return;
    final anchor = _anchor ??=
        event.focalPoint - event.focalPointDelta - _start.topLeft;
    final width = bounds.limitWidth(_start.width * event.scale);
    final origin = event.focalPoint - anchor * (width / _start.width);
    setState(() {
      _moving = bounds.constrain(origin, width);
      if (event.scale != 1) {
        widget.placement
          .._expanded = false
          .._scale = width / bounds.baseWidth;
      }
    });
  }

  void _toggleSize(Rect rect, _WindowBounds bounds) {
    final placement = widget.placement;
    placement._centerY = rect.center.dy;
    if (placement._expanded) {
      placement._expanded = false;
    } else if (rect.width >= bounds.maxWidth - 0.5) {
      // 已经捏合到上限时，双击直接缩小。
      placement._scale = bounds.baseWidth < bounds.maxWidth
          ? 1
          : bounds.minWidth / bounds.baseWidth;
    } else {
      placement._expanded = true;
    }
    _animateFromRect(rect);
  }

  @override
  Widget build(BuildContext context) {
    final bounds = _WindowBounds(MediaQuery.of(context), widget.portrait);
    final target = bounds.docked(widget.placement);
    return Stack(
      children: [
        AnimatedBuilder(
          animation: _animation,
          builder: (context, _) {
            final rect =
                _moving ??
                Rect.lerp(
                  _animateFrom ?? target,
                  target,
                  Curves.easeOutCubic.transform(_animation.value),
                )!;
            final visible = bounds.constrain(rect.topLeft, rect.width);
            return Positioned.fromRect(
              rect: visible,
              child: Listener(
                onPointerDown: (_) => _pointers++,
                onPointerUp: _releasePointer,
                onPointerCancel: _releasePointer,
                child: GestureDetector(
                  dragStartBehavior: DragStartBehavior.down,
                  onScaleStart: (_) {
                    _animation.stop();
                    _start = _moving ?? visible;
                    _anchor = null;
                  },
                  onScaleUpdate: (event) => _update(event, bounds),
                  onScaleEnd: (_) {
                    if (_pointers == 0) _snap();
                  },
                  child: Material(
                    key: const ValueKey('mini-player'),
                    color: Colors.black,
                    elevation: 10,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: widget.onTap,
                          onDoubleTap: () => _toggleSize(visible, bounds),
                          child: Center(child: widget.video),
                        ),
                        if (widget.controls != null) ...[
                          const IgnorePointer(
                            child: ColoredBox(color: Colors.black38),
                          ),
                          Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: widget.controls,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _WindowBounds {
  _WindowBounds(MediaQueryData media, bool portrait)
    : ratio = portrait ? 9 / 16 : 16 / 9,
      baseWidth = portrait ? 144 : 224,
      area = Rect.fromLTRB(
        media.padding.left + 12,
        media.padding.top + 12,
        media.size.width - media.padding.right - 12,
        media.size.height -
            math.max(media.padding.bottom, media.viewInsets.bottom) -
            12,
      );

  final Rect area;
  final double ratio;
  final double baseWidth;

  double get maxWidth => math.max(
    0,
    math.min(baseWidth * 2, math.min(area.width, area.height * ratio)),
  );
  double get minWidth => math.min(maxWidth, ratio < 1 ? 108 : 160);
  double limitWidth(double width) => width.clamp(minWidth, maxWidth);

  Rect constrain(Offset origin, double requestedWidth) {
    final width = limitWidth(requestedWidth);
    final height = width / ratio;
    return Rect.fromLTWH(
      origin.dx.clamp(area.left, math.max(area.left, area.right - width)),
      origin.dy.clamp(area.top, math.max(area.top, area.bottom - height)),
      width,
      height,
    );
  }

  Rect docked(MiniPlayerPlacement placement) {
    final width = placement._expanded
        ? maxWidth
        : limitWidth(baseWidth * placement._scale);
    final centerY = placement._centerY ?? area.bottom - 80 - width / ratio / 2;
    return constrain(
      Offset(
        placement._right ? area.right - width : area.left,
        centerY - width / ratio / 2,
      ),
      width,
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The artwork scrolls away while the status bar keeps its own safe strip.
class HomeImmersiveHeaderDelegate extends SliverPersistentHeaderDelegate {
  const HomeImmersiveHeaderDelegate({
    required this.topInset,
    required this.height,
    required this.surface,
    required this.carousel,
    required this.toolbar,
  });

  final double topInset;
  final double height;
  final Color surface;
  final Widget carousel;
  final Widget toolbar;

  @override
  double get minExtent => topInset;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final collapseExtent = height - topInset;
    final offset = shrinkOffset.clamp(0.0, collapseExtent);
    final collapsed = offset >= collapseExtent;
    final statusStyle =
        (!collapsed || surface.computeLuminance() < 0.179
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemStatusBarContrastEnforced: false,
            );

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: -offset,
            left: 0,
            right: 0,
            height: height,
            child: Visibility(
              visible: !collapsed,
              maintainState: true,
              maintainAnimation: true,
              maintainSize: true,
              child: carousel,
            ),
          ),
          // Carry the content surface onto the artwork. This scrolls away
          // with the hero whether history or the category row comes next.
          if (!collapsed)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 8,
              child: IgnorePointer(
                child: DecoratedBox(
                  key: const ValueKey('home-content-top-edge'),
                  decoration: BoxDecoration(
                    color: surface,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.elliptical(16, 8),
                    ),
                  ),
                ),
              ),
            ),
          if (!collapsed)
            Positioned.fill(
              top: topInset,
              child: ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Transform.translate(
                    offset: Offset(0, -offset),
                    child: toolbar,
                  ),
                ),
              ),
            ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topInset,
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              key: const ValueKey('home-hero-status-bar'),
              value: statusStyle,
              child: AbsorbPointer(
                child: ColoredBox(
                  color: collapsed ? surface : Colors.transparent,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(HomeImmersiveHeaderDelegate oldDelegate) =>
      topInset != oldDelegate.topInset ||
      height != oldDelegate.height ||
      surface != oldDelegate.surface ||
      carousel != oldDelegate.carousel ||
      toolbar != oldDelegate.toolbar;
}

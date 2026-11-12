import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme.dart';
import 'nav_reflection.dart';
import 'nav_tab_shatter.dart';

typedef _TabImpact = ({int target, NavTabShatter motion});

class FloatingNavBar extends StatefulWidget {
  const FloatingNavBar({
    super.key,
    required this.selectedIndex,
    required this.onSelect,
    required this.showUpdateDot,
    required this.scrollDistance,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final bool showUpdateDot;
  final ValueListenable<double> scrollDistance;

  @override
  State<FloatingNavBar> createState() => _FloatingNavBarState();
}

class _FloatingNavBarState extends State<FloatingNavBar>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const _items = [
    (Icons.home_outlined, Icons.home, '首页'),
    (Icons.search, Icons.search, '搜索'),
    (Icons.person_outline, Icons.person, '我的'),
  ];

  late final NavReflectionController _reflection;
  late final AnimationController _breath;
  late final AnimationController _impactClock;
  final _impact = ValueNotifier<_TabImpact?>(null);
  final _barKey = GlobalKey();
  final _iconKeys = List.generate(_items.length, (_) => GlobalKey());
  static const _impactTopPadding = 24.0;
  List<Offset>? _iconCenters;
  ({Size size, TextScaler textScaler, TextDirection direction})? _iconLayout;
  bool _iconRefreshScheduled = false;
  int? _pendingImpactTarget;
  late double _lastDistance;
  bool _motionEnabled = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    _reflection = NavReflectionController(vsync: this);
    _breath = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
    _impactClock = AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) _impact.value = null;
      });
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _lastDistance = widget.scrollDistance.value;
    widget.scrollDistance.addListener(_handleScroll);
  }

  @override
  void didUpdateWidget(FloatingNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollDistance != widget.scrollDistance) {
      oldWidget.scrollDistance.removeListener(_handleScroll);
      _lastDistance = widget.scrollDistance.value;
      widget.scrollDistance.addListener(_handleScroll);
    }
    if (oldWidget.selectedIndex != widget.selectedIndex) {
      _reflection.changePalette(
        animate: !MediaQuery.disableAnimationsOf(context),
      );
      if (_pendingImpactTarget == widget.selectedIndex) {
        _pendingImpactTarget = null;
      } else {
        _cancelImpact();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final iconLayout = (
      size: MediaQuery.sizeOf(context),
      textScaler: MediaQuery.textScalerOf(context),
      direction: Directionality.of(context),
    );
    if (iconLayout != _iconLayout) {
      _iconLayout = iconLayout;
      _refreshIconCentersAfterLayout();
    }
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    _motionEnabled =
        !reducedMotion &&
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    _syncBreathing();
    if (!_canAnimateImpact) _cancelImpact();
    if (reducedMotion) {
      _reflection.finishTransition();
      _breath.value = 0;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncBreathing();
    if (!_canAnimateImpact) _cancelImpact();
  }

  bool get _canAnimateImpact => _motionEnabled && _foreground;

  void _onTabTap(int index) {
    final from = widget.selectedIndex;
    if (index != from || _pendingImpactTarget != null) {
      _cancelImpact();
      if (index != from && _canAnimateImpact) _startImpact(from, index);
    }
    widget.onSelect(index);
  }

  void _cancelImpact() {
    _pendingImpactTarget = null;
    if (_impact.value == null) return;
    _impact.value = null;
    _impactClock.reset();
  }

  void _startImpact(int from, int to) {
    final centers = _iconCenters;
    if (centers == null || centers[from] == centers[to]) return;
    final motion = NavTabShatter(from: centers[from], to: centers[to]);
    _pendingImpactTarget = to;
    _impact.value = (target: to, motion: motion);
    _impactClock
      ..duration = motion.duration
      ..forward(from: 0);

    // A controlled selection can decline a tap or replace it with another one.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _impact.value?.motion == motion &&
          _pendingImpactTarget == to) {
        _cancelImpact();
      }
    });
  }

  void _refreshIconCentersAfterLayout() {
    _iconCenters = null;
    if (_iconRefreshScheduled) return;
    _iconRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _iconRefreshScheduled = false;
      _cancelImpact();
      final bar = _barKey.currentContext?.findRenderObject();
      if (bar is! RenderBox || !bar.hasSize) return;
      final centers = <Offset>[];
      for (final key in _iconKeys) {
        final icon = key.currentContext?.findRenderObject();
        if (icon is! RenderBox || !icon.hasSize) return;
        final center =
            icon.localToGlobal(icon.size.center(Offset.zero), ancestor: bar) +
            const Offset(0, _impactTopPadding);
        if (!center.isFinite) return;
        centers.add(center);
      }
      _iconCenters = centers;
    });
  }

  bool _onBarSizeChanged(SizeChangedLayoutNotification notification) {
    _refreshIconCentersAfterLayout();
    return false;
  }

  void _syncBreathing() {
    if (_motionEnabled && _foreground) {
      if (!_breath.isAnimating) _breath.repeat(reverse: true);
    } else {
      _breath.stop();
    }
  }

  void _handleScroll() {
    final distance = widget.scrollDistance.value;
    final delta = distance - _lastDistance;
    _lastDistance = distance;
    if (widget.selectedIndex == 0 && !MediaQuery.disableAnimationsOf(context)) {
      _reflection.advanceScroll(delta);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.scrollDistance.removeListener(_handleScroll);
    _reflection.dispose();
    _breath.dispose();
    _impactClock.dispose();
    _impact.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isTablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final height = isTablet ? 72.0 : 60.0;
    final radius = height / 2;
    final surfaceAlpha = widget.selectedIndex == 0
        ? context.appColors.navigationHomeAlpha
        : context.appColors.navigationPageAlpha;
    return Container(
      key: const ValueKey('floating-nav-bar'),
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: context.appColors.scrim,
            blurRadius: isTablet ? 24 : 16,
            offset: Offset(0, isTablet ? 6 : 4),
          ),
        ],
      ),
      child: NotificationListener<SizeChangedLayoutNotification>(
        onNotification: _onBarSizeChanged,
        child: SizeChangedLayoutNotifier(
          child: Stack(
            key: _barKey,
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: -NavBacklightPainter.padding,
                right: -NavBacklightPainter.padding,
                top: -NavBacklightPainter.padding,
                bottom: -NavBacklightPainter.padding,
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      key: const ValueKey('nav-backlight'),
                      painter: NavBacklightPainter(
                        controller: _reflection,
                        breath: _breath,
                        isDark: isDark,
                        isTablet: isTablet,
                      ),
                    ),
                  ),
                ),
              ),
              ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: BackdropFilter(
                  filter: ImageFilter.blur(
                    sigmaX: isTablet ? 20 : 16,
                    sigmaY: isTablet ? 20 : 16,
                  ),
                  child: Material(
                    key: const ValueKey('floating-nav-surface'),
                    color: context.appColors.surface.withValues(
                      alpha: surfaceAlpha,
                    ),
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(radius),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Positioned.fill(
                          child: IgnorePointer(
                            child: RepaintBoundary(
                              child: CustomPaint(
                                key: const ValueKey('nav-reflection'),
                                painter: NavReflectionPainter(
                                  controller: _reflection,
                                  isDark: isDark,
                                  isTablet: isTablet,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Row(
                          children: [
                            for (var i = 0; i < _items.length; i++)
                              Expanded(
                                child: _NavItem(
                                  icon: _items[i].$1,
                                  selectedIcon: _items[i].$2,
                                  label: _items[i].$3,
                                  selected: widget.selectedIndex == i,
                                  isTablet: isTablet,
                                  showUpdateDot: i == 2 && widget.showUpdateDot,
                                  onTap: () => _onTabTap(i),
                                  iconAnchor: _iconKeys[i],
                                  index: i,
                                  impact: _impact,
                                  impactProgress: _impactClock,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                top: -_impactTopPadding,
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: ValueListenableBuilder<_TabImpact?>(
                    valueListenable: _impact,
                    builder: (context, impact, _) {
                      if (impact == null) return const SizedBox.shrink();
                      return RepaintBoundary(
                        child: CustomPaint(
                          key: const ValueKey('nav-tab-shatter'),
                          painter: NavTabShatterPainter(
                            progress: _impactClock,
                            effect: impact.motion,
                            brightness: Theme.of(context).brightness,
                            accent: context.appColors.accent,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.isTablet,
    required this.showUpdateDot,
    required this.onTap,
    required this.iconAnchor,
    required this.index,
    required this.impact,
    required this.impactProgress,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final bool isTablet;
  final bool showUpdateDot;
  final VoidCallback onTap;
  final Key iconAnchor;
  final int index;
  final ValueListenable<_TabImpact?> impact;
  final Animation<double> impactProgress;

  Widget _buildIcon(Color? color) {
    final scaleKey = ValueKey('bottom-nav-icon-scale-$index');
    return SizedBox(
      key: iconAnchor,
      child: ValueListenableBuilder<_TabImpact?>(
        valueListenable: impact,
        child: Icon(
          selected ? selectedIcon : icon,
          color: color,
          size: isTablet ? 26 : 24,
        ),
        builder: (context, active, child) {
          if (active == null || active.target != index) {
            return Transform.scale(key: scaleKey, scale: 1, child: child);
          }
          final motion = active.motion;
          return AnimatedBuilder(
            animation: impactProgress,
            child: child,
            builder: (context, child) => Transform.scale(
              key: scaleKey,
              scale: motion.iconScaleAt(motion.elapsedAt(impactProgress.value)),
              child: child,
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = context.appColors;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Semantics(
      button: true,
      selected: selected,
      label: showUpdateDot ? '$label，有追更更新' : label,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: onTap,
        child: AnimatedContainer(
          key: ValueKey('bottom-nav-item-$label'),
          duration: duration,
          curve: Curves.easeOutCubic,
          margin: isTablet
              ? const EdgeInsets.symmetric(horizontal: 8, vertical: 6)
              : const EdgeInsets.symmetric(horizontal: 5, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? colors.text.withValues(alpha: isDark ? 0.08 : 0.06)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(30),
          ),
          child: TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: selected ? colors.text : colors.secondary),
            duration: duration,
            curve: Curves.easeOutCubic,
            builder: (context, color, _) => Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    _buildIcon(color),
                    if (showUpdateDot)
                      Positioned(
                        right: -5,
                        top: -3,
                        child: Container(
                          key: const ValueKey('bottom-nav-update-dot'),
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                            color: Colors.redAccent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: isTablet ? 13 : 12,
                    color: color,
                    fontWeight: selected
                        ? FontWeight.w600
                        : isTablet
                        ? FontWeight.w500
                        : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

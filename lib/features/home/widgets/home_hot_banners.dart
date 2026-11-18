import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/home_discovery.dart';
import '../../../domain/search_identity.dart';

/// Includes dialogs and bottom sheets as well as full pages.
final homeDiscoveryRouteObserverProvider =
    Provider<RouteObserver<ModalRoute<dynamic>>>(
      (ref) => RouteObserver<ModalRoute<dynamic>>(),
    );

const _dotWidth = 13.0;

class HomeHotBanners extends ConsumerStatefulWidget {
  const HomeHotBanners({
    super.key,
    required this.items,
    required this.active,
    required this.onTap,
    this.immersiveHeight,
    this.compact = false,
  });
  final List<HomeDiscoveryItem> items;
  final bool active;
  final ValueChanged<HomeDiscoveryItem> onTap;
  final double? immersiveHeight;
  final bool compact;
  @override
  ConsumerState<HomeHotBanners> createState() => _HomeHotBannersState();
}

class _HomeHotBannersState extends ConsumerState<HomeHotBanners>
    with WidgetsBindingObserver, RouteAware {
  final _page = PageController(initialPage: 1, keepPage: false);
  final _carouselKey = GlobalKey();
  final _pointers = <int>{};
  late final _BannerImagePreloader _images;
  Timer? _timer;
  ScrollPosition? _scroll;
  RouteObserver<ModalRoute<dynamic>>? _observer;
  PageRoute<dynamic>? _route;
  bool _foreground = true, _covered = false, _visible = false;
  bool _resumeAfterInteraction = false;
  bool _autoplayDue = false;
  bool _measureScheduled = false;
  int _titleRevision = 0;
  bool _animateTitle = false;
  int _itemsRevision = 0;
  int _settledPage = 1;
  int _index = 0;
  @override
  void initState() {
    super.initState();
    _images = _BannerImagePreloader(onChanged: _onImageChanged);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scroll = Scrollable.maybeOf(context)?.position;
    if (_scroll != scroll) {
      _scroll?.removeListener(_scheduleMeasure);
      _scroll = scroll;
      _scroll?.addListener(_scheduleMeasure);
    }
    final route = ModalRoute.of(context);
    if (route is PageRoute && route != _route) {
      _observer?.unsubscribe(this);
      _route = route;
      _observer = ref.read(homeDiscoveryRouteObserverProvider);
      _observer!.subscribe(this, route);
    }
    _scheduleMeasure();
    _sync();
  }

  @override
  void didUpdateWidget(HomeHotBanners oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.active && widget.active) _resumeAfterInteraction = false;
    if (oldWidget.items
            .map((e) => (e.id, e.backdropUrl, e.posterUrl))
            .join(',') !=
        widget.items.map((e) => (e.id, e.backdropUrl, e.posterUrl)).join(',')) {
      _itemsRevision++;
      _index = 0;
      _settledPage = 1;
      _animateTitle = false;
      _autoplayDue = false;
      _images.clear();
      _cancelAutoplay();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _page.hasClients) _page.jumpToPage(1);
      });
    }
    _scheduleMeasure();
    _sync();
  }

  void _scheduleMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (mounted) _measure();
    });
  }

  void _measure() {
    final box = _carouselKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    final rect = box.localToGlobal(Offset.zero) & box.size;
    var viewportRect = viewport is RenderBox
        ? (viewport as RenderBox).localToGlobal(Offset.zero) &
              (viewport as RenderBox).size
        : Offset.zero & MediaQuery.sizeOf(context);
    if (widget.immersiveHeight != null) {
      viewportRect = Rect.fromLTRB(
        viewportRect.left,
        math.max(viewportRect.top, MediaQuery.paddingOf(context).top),
        viewportRect.right,
        viewportRect.bottom,
      );
    }
    _visible =
        rect.overlaps(viewportRect) &&
        rect.overlaps(Offset.zero & MediaQuery.sizeOf(context));
    _sync();
  }

  bool get _canPreload => widget.active && _foreground && !_covered && _visible;

  void _onImageChanged() {
    // Cached images may complete synchronously while a widget is building.
    scheduleMicrotask(() {
      if (!mounted) return;
      setState(() {});
      _sync();
    });
  }

  void _sync() {
    _images.setEnabled(_canPreload);
    final media = MediaQuery.maybeOf(context);
    final run =
        widget.active &&
        _foreground &&
        !_covered &&
        _visible &&
        widget.items.length > 1 &&
        _images.isResolved(_index) &&
        _pointers.isEmpty &&
        _page.hasClients &&
        !_page.position.isScrollingNotifier.value &&
        !(media?.disableAnimations ?? false) &&
        !(media?.accessibleNavigation ?? false);
    if (!run) {
      _cancelAutoplay();
      return;
    }
    if (_autoplayDue) {
      final next = (_index + 1) % widget.items.length;
      if (_images.isResolved(next)) {
        _autoplayDue = false;
        _resumeAfterInteraction = false;
        _page.animateToPage(
          _settledPage + 1,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        );
      }
      return;
    }
    final delay = Duration(seconds: _resumeAfterInteraction ? 10 : 6);
    _timer ??= Timer(delay, () {
      _timer = null;
      _autoplayDue = true;
      _sync();
    });
  }

  void _cancelAutoplay() {
    _timer?.cancel();
    _timer = null;
  }

  void _pauseAfterInteraction() {
    _resumeAfterInteraction = true;
    _autoplayDue = false;
    _cancelAutoplay();
    _sync();
  }

  @override
  void didPushNext() {
    _covered = true;
    _sync();
  }

  @override
  void didPopNext() {
    _covered = false;
    _resumeAfterInteraction = false;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void dispose() {
    _cancelAutoplay();
    _images.dispose();
    _scroll?.removeListener(_scheduleMeasure);
    _observer?.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: widget.immersiveHeight == null
          ? const EdgeInsets.fromLTRB(16, 4, 16, 12)
          : EdgeInsets.zero,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final hasOverview = widget.items.any((item) => item.overview != null);
          final extraTextHeight = hasOverview
              ? (MediaQuery.textScalerOf(context).scale(12) - 12).clamp(
                      0.0,
                      36.0,
                    ) *
                    6
              : 0.0;
          final height =
              widget.immersiveHeight ??
              (constraints.maxWidth * 0.56).clamp(180.0, 280.0) +
                  extraTextHeight;
          final hasMultipleItems = widget.items.length > 1;
          final pixelRatio = MediaQuery.devicePixelRatioOf(context);
          final providers = widget.items
              .map((item) {
                final url = item.backdropUrl ?? item.posterUrl;
                if (url == null) return null;
                final logicalWidth = item.backdropUrl != null
                    ? constraints.maxWidth
                    : math.min(height * 2 / 3, constraints.maxWidth * 0.44);
                final width = (logicalWidth * pixelRatio)
                    .ceil()
                    .clamp(1, 1280)
                    .toInt();
                return ResizeImage.resizeIfNeeded(
                  width,
                  null,
                  CachedNetworkImageProvider(url),
                );
              })
              .toList(growable: false);
          final configuration = createLocalImageConfiguration(context);
          final revision = _itemsRevision;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || revision != _itemsRevision) return;
            _images.configure(providers, configuration, _index);
            _sync();
          });
          return SizedBox(
            key: _carouselKey,
            height: height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (hasMultipleItems)
                  _buildPages(providers)
                else
                  _buildCard(
                    widget.items.single,
                    image: providers.single,
                    indicatorWidth: 0,
                  ),
                if (hasMultipleItems)
                  PositionedDirectional(
                    end: 12,
                    bottom: widget.immersiveHeight == null ? 12 : 20,
                    child: IgnorePointer(
                      child: Semantics(
                        label: '第 ${_index + 1} 张，共 ${widget.items.length} 张',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < widget.items.length; i++)
                              SizedBox(
                                width: _dotWidth,
                                height: 10,
                                child: Center(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: i == _index
                                          ? const Color(0xFFFFDDB5)
                                          : const Color(0xB3FFFFFF),
                                      border: Border.all(color: Colors.black54),
                                      boxShadow: const [
                                        BoxShadow(
                                          color: Colors.black54,
                                          blurRadius: 3,
                                        ),
                                      ],
                                    ),
                                    child: SizedBox.square(
                                      dimension: i == _index ? 9 : 7,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildPages(List<ImageProvider?> providers) {
    final items = widget.items;
    final media = MediaQuery.of(context);
    final reduceMotion = media.disableAnimations || media.accessibleNavigation;
    return Listener(
      onPointerDown: (event) {
        _pointers.add(event.pointer);
        _pauseAfterInteraction();
      },
      onPointerUp: (event) {
        _pointers.remove(event.pointer);
        _sync();
      },
      onPointerCancel: (event) {
        _pointers.remove(event.pointer);
        _sync();
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: _onPageScroll,
        child: PageView.builder(
          controller: _page,
          itemCount: items.length + 2,
          onPageChanged: (page) {
            final index = (page - 1) % items.length;
            if (index != _index) {
              setState(() => _index = index);
              _images.prioritize(index);
            }
          },
          itemBuilder: (context, page) => _buildCard(
            items[(page - 1) % items.length],
            image: providers[(page - 1) % items.length],
            indicatorWidth: items.length * _dotWidth,
            animateTitle:
                !reduceMotion && _animateTitle && page == _settledPage,
          ),
        ),
      ),
    );
  }

  Widget _buildCard(
    HomeDiscoveryItem item, {
    required ImageProvider? image,
    required double indicatorWidth,
    bool animateTitle = false,
  }) => MergeSemantics(
    child: _BannerCard(
      item: item,
      immersive: widget.immersiveHeight != null,
      compact: widget.compact,
      image: image,
      imageFailed: _images.hasFailed(image),
      indicatorWidth: indicatorWidth,
      titleRevision: _titleRevision,
      animateTitle: animateTitle,
      onTap: () {
        _pauseAfterInteraction();
        widget.onTap(item);
      },
    ),
  );

  bool _onPageScroll(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (notification.depth != 0 || metrics is! PageMetrics) return false;
    if (notification is ScrollStartNotification) {
      if (notification.dragDetails != null) _resumeAfterInteraction = true;
      _autoplayDue = false;
      _cancelAutoplay();
    }
    if (notification is! ScrollEndNotification) return false;

    final revision = _itemsRevision;
    final count = widget.items.length;
    final page = metrics.page?.round();
    // Wait until the scroll position has finished changing its activity.
    scheduleMicrotask(() {
      if (!mounted ||
          revision != _itemsRevision ||
          !_page.hasClients ||
          _page.position.isScrollingNotifier.value ||
          _page.page?.round() != page ||
          page == null) {
        return;
      }

      // The end slots duplicate the opposite edge for adjacent swipes.
      final settledPage = page == 0 ? count : (page == count + 1 ? 1 : page);
      if (settledPage != page) _page.jumpToPage(settledPage);
      if (settledPage != _settledPage) {
        setState(() {
          _settledPage = settledPage;
          _animateTitle = true;
          _titleRevision++;
        });
      }
      _sync();
    });
    return false;
  }
}

class _BannerCard extends StatelessWidget {
  const _BannerCard({
    required this.item,
    required this.immersive,
    required this.compact,
    required this.indicatorWidth,
    required this.image,
    required this.imageFailed,
    required this.titleRevision,
    required this.animateTitle,
    required this.onTap,
  });

  final HomeDiscoveryItem item;
  final bool immersive;
  final bool compact;
  final double indicatorWidth;
  final ImageProvider? image;
  final bool imageFailed, animateTitle;
  final int titleRevision;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final title = Text(
      titleWithoutSeasonSuffix(item.title),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        color: Colors.white,
        fontFamily: 'ZCOOL KuaiLe',
        fontSize: 25,
        height: 1.15,
        fontWeight: FontWeight.w400,
      ),
    );
    final description = item.overview;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Flexible(
          child: animateTitle
              ? TweenAnimationBuilder<double>(
                  key: ValueKey(titleRevision),
                  tween: Tween(begin: 0.85, end: 1.0),
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  builder: (context, opacity, child) =>
                      Opacity(opacity: opacity, child: child),
                  child: title,
                )
              : title,
        ),
        if (description != null) ...[
          const SizedBox(height: 6),
          Flexible(
            child: Text(
              item.overviewScope == 'series'
                  ? '系列介绍：$description'
                  : description,
              key: ValueKey('discovery-overview-${item.id}'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Color(0xE6FFFFFF),
                fontSize: immersive && !compact ? 14 : 12,
                height: 1.35,
                shadows: immersive
                    ? const [Shadow(color: Colors.black, blurRadius: 4)]
                    : null,
              ),
            ),
          ),
        ],
      ],
    );
    final backdrop = item.backdropUrl;
    final isPortrait = backdrop == null && image != null;

    return ClipRRect(
      borderRadius: immersive ? BorderRadius.zero : BorderRadius.circular(18),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final posterWidth = isPortrait
              ? (constraints.maxHeight * 2 / 3).clamp(
                  0.0,
                  constraints.maxWidth * 0.44,
                )
              : 0.0;
          const placeholder = Center(
            child: Icon(Icons.image_outlined, color: Colors.white38, size: 36),
          );
          final reduceMotion =
              MediaQuery.disableAnimationsOf(context) ||
              MediaQuery.accessibleNavigationOf(context);
          final narrow = immersive && constraints.maxWidth < 600;
          final separateIndicators = narrow && indicatorWidth > 0;
          final extendArtwork =
              immersive &&
              constraints.maxWidth > constraints.maxHeight * 16 / 9;
          final textScaler = MediaQuery.textScalerOf(context);
          final captionShade =
              ((description == null ? 60 : 94) +
                  (separateIndicators ? 18 : 0) +
                  (textScaler.scale(26) - 26) * 2) /
              constraints.maxHeight;
          final shadeFraction = captionShade.clamp(0.0, 0.45);
          Widget artwork(BoxFit fit) => image == null || imageFailed
              ? placeholder
              : Image(
                  image: image!,
                  fit: fit,
                  alignment: narrow && !isPortrait
                      ? Alignment.center
                      : AlignmentDirectional.centerEnd,
                  excludeFromSemantics: true,
                  frameBuilder: (context, child, frame, synchronouslyLoaded) {
                    if (synchronouslyLoaded || reduceMotion) return child;
                    return AnimatedOpacity(
                      opacity: frame == null ? 0 : 1,
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOut,
                      child: child,
                    );
                  },
                  errorBuilder: (_, _, _) => placeholder,
                );

          return Stack(
            fit: StackFit.expand,
            children: [
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF78644D), Color(0xFF453C32)],
                  ),
                ),
              ),
              if (isPortrait)
                PositionedDirectional(
                  top: 0,
                  bottom: 0,
                  end: 0,
                  width: posterWidth,
                  child: artwork(BoxFit.contain),
                )
              else ...[
                if (extendArtwork && image != null && !imageFailed) ...[
                  ImageFiltered(
                    imageFilter: ImageFilter.blur(
                      sigmaX: 14,
                      sigmaY: 14,
                      tileMode: TileMode.clamp,
                    ),
                    child: artwork(BoxFit.cover),
                  ),
                  Center(
                    child: SizedBox(
                      width: math.min(
                        constraints.maxWidth,
                        constraints.maxHeight * 16 / 9,
                      ),
                      height: constraints.maxHeight,
                      child: ShaderMask(
                        blendMode: BlendMode.dstIn,
                        shaderCallback: (bounds) => const LinearGradient(
                          colors: [
                            Colors.transparent,
                            Colors.white,
                            Colors.white,
                            Colors.transparent,
                          ],
                          stops: [0, 0.10, 0.90, 1],
                        ).createShader(bounds),
                        child: artwork(BoxFit.contain),
                      ),
                    ),
                  ),
                ] else
                  artwork(BoxFit.cover),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: immersive
                          ? const [
                              Colors.transparent,
                              Color(0xA009090B),
                              Color(0xD009090B),
                            ]
                          : const [
                              Colors.transparent,
                              Color(0xCC09090B),
                              Color(0xF509090B),
                            ],
                      stops: immersive
                          ? [1 - shadeFraction, 1 - shadeFraction * 0.4, 1]
                          : const [0.10, 0.70, 1],
                    ),
                  ),
                ),
              ],
              PositionedDirectional(
                top: immersive
                    ? MediaQuery.paddingOf(context).top +
                          math.max(56.0, textScaler.scale(26) * 1.2 + 8)
                    : 12,
                start: 16,
                end: math.max(
                  posterWidth + 16,
                  separateIndicators ? 16 : indicatorWidth + 24,
                ),
                bottom:
                    (separateIndicators ? 32.0 : 14.0) + (immersive ? 8 : 0),
                child: Align(
                  alignment: AlignmentDirectional.bottomStart,
                  child: immersive
                      ? ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 620),
                          child: content,
                        )
                      : content,
                ),
              ),
              Material(
                type: MaterialType.transparency,
                child: Semantics(button: true, child: InkWell(onTap: onTap)),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Shares decoded frames with the cards and retains them through page disposal.
class _BannerImagePreloader {
  _BannerImagePreloader({required this.onChanged});

  final VoidCallback onChanged;
  final Map<ImageProvider, _PreloadedBannerImage> _loads = {};
  List<ImageProvider?> _providers = const [];
  ImageConfiguration _configuration = ImageConfiguration.empty;
  int _index = 0;
  int _firstIndex = 0;
  bool _enabled = false;
  bool _pumping = false;

  void configure(
    List<ImageProvider?> providers,
    ImageConfiguration configuration,
    int index,
  ) {
    if (!listEquals(_providers, providers)) {
      clear();
      _providers = providers;
      _configuration = configuration;
      _firstIndex = index;
    }
    prioritize(index);
  }

  void setEnabled(bool enabled) {
    _enabled = enabled;
    _pump();
  }

  void prioritize(int index) {
    _index = index;
    _pump();
  }

  bool isResolved(int index) {
    if (index < 0 || index >= _providers.length) return false;
    final provider = _providers[index];
    return provider == null || (_loads[provider]?.resolved ?? false);
  }

  bool hasFailed(ImageProvider? provider) =>
      provider != null && (_loads[provider]?.failed ?? false);

  void _pump() {
    if (!_enabled || _pumping || _providers.isEmpty) return;
    _pumping = true;
    try {
      final count = _providers.length;
      final order = isResolved(_firstIndex)
          ? [
              _index,
              (_index + 1) % count,
              (_index - 1) % count,
              for (var offset = 2; offset < count; offset++)
                (_index + offset) % count,
            ]
          : [_firstIndex];
      for (final index in order) {
        if (_loads.values.where((load) => !load.resolved).length >= 2) break;
        final provider = _providers[index];
        if (provider == null || _loads.containsKey(provider)) continue;
        final load = _PreloadedBannerImage(
          onResolved: () {
            _pump();
            onChanged();
          },
        );
        _loads[provider] = load;
        load.start(provider, _configuration);
      }
    } finally {
      _pumping = false;
    }
  }

  void clear() {
    for (final load in _loads.values) {
      load.dispose();
    }
    _loads.clear();
    _providers = const [];
  }

  void dispose() {
    _enabled = false;
    clear();
  }
}

class _PreloadedBannerImage {
  _PreloadedBannerImage({required this.onResolved});

  final VoidCallback onResolved;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  bool resolved = false;
  bool failed = false;
  bool _disposed = false;

  void start(ImageProvider provider, ImageConfiguration configuration) {
    try {
      _stream = provider.resolve(configuration);
      _listener = ImageStreamListener((image, _) {
        image.dispose();
        _finish(failed: false);
      }, onError: (_, _) => _finish(failed: true));
      _stream!.addListener(_listener!);
    } catch (_) {
      _finish(failed: true);
    }
  }

  void _finish({required bool failed}) {
    if (_disposed || resolved) return;
    resolved = true;
    this.failed = failed;
    if (failed) _detach();
    onResolved();
  }

  void _detach() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _listener = null;
    _stream = null;
  }

  void dispose() {
    _disposed = true;
    _detach();
  }
}

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/theme.dart';
import '../../domain/home_discovery.dart';
import '../../data/catalog/home_discovery_repository.dart';
import 'controllers/discovery_feed_controller.dart';
import 'support/discovery_item_opener.dart';
import 'widgets/home_discovery_body.dart';
import 'widgets/home_hot_banners.dart';
import 'widgets/home_immersive_header.dart';
import '../../shared/app_states.dart';
import '../../data/content/category_nav.dart';
import '../../data/content/content_filter_policy.dart';
import '../../data/content/cross_source_search_service.dart';
import '../../data/content/my_channels_store.dart';
import '../../data/catalog/tmdb_catalog_repository.dart';
import '../../data/history_repository.dart';
import '../../data/library_repository.dart';
import '../../data/network/diagnostic_http_client.dart';
import '../../data/playback/trace/playback_trace_config.dart';
import '../../data/recommendation/recommendation_repository.dart';
import '../../data/recommendation/recommendation_client.dart';
import '../../data/video_repository.dart';
import '../../data/vod_source/home_vod_browse_repository.dart';
import '../../data/vod_source/vod_source_customization_provider.dart';
import '../../data/vod_source/vod_source_health_service.dart';
import '../../data/vod_source/vod_source_preferences.dart';
import '../../data/vod_source/vod_source_presentation.dart';
import '../../data/vod_source/vod_source_registry.dart';
import '../../domain/video.dart';
import '../../domain/video_feed.dart';
import '../../domain/video_search_target.dart';
import '../../domain/tmdb_catalog.dart';
import '../../domain/vod_source.dart';
import '../../domain/vod_source_customization.dart';
import '../../shared/app_toast.dart';
import '../../shared/source_selector.dart';
import '../../shared/video_grid.dart';
import '../../shared/video_card.dart';
import '../detail/detail_page.dart';
import '../search/search_launch_request.dart';
import './category_channels_page.dart';
import './widgets/continue_watching_row.dart';
import './controllers/curated_feed_controller.dart';
import './controllers/home_source_recovery.dart';
import './support/curated_vod_search_pool.dart';
import './support/home_scroll_memory.dart';
import './controllers/paged_video_controller.dart';
import './controllers/recommended_feed_controller.dart';
import './widgets/home_back_to_top_button.dart';
import './widgets/home_category_header.dart';
import './widgets/home_curated_body.dart';
import './widgets/home_recommended_body.dart';
import './widgets/home_source_progress.dart';
import './widgets/home_state_scroll_view.dart';
import './widgets/home_unavailable_dialog.dart';

/// App-scoped: rebuilding HomePage must not grant another automatic attempt.
final _homeSessionProvider = Provider((ref) => _HomeSession());

class _HomeSession {
  final firstContent = PlaybackTraceConfig.enabled
      ? (Stopwatch()..start())
      : null;
  bool started = false;
  bool cancelled = false;
  VodSource? temporary;
}

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key, this.active});

  final ValueListenable<bool>? active;
  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  static const _productEnabledFeeds = [
    VideoFeed.updated,
    VideoFeed.doubanPopular,
    VideoFeed.recommended,
    VideoFeed.newReleases,
    VideoFeed.popular,
    VideoFeed.topRated,
  ];

  late final DiscoveryFeedController _discovery;
  DiscoveryItemOpener? _discoveryOpener;
  int _discoveryClick = 0;
  String? _discoveryProgress;
  PagedVideoController? controller;
  CuratedFeedController? curatedController;
  RecommendedFeedController? recommendedController;
  VideoFeed _selectedFeed = VideoFeed.updated;
  TmdbCatalogScope _catalogScope = TmdbCatalogScope.all;

  /// 顶级分类（tab 栏）与按父 id 分组的子分类（横滑栏）。
  /// MacCMS 的内容只挂在叶子分类上，所以两级导航：
  List<VideoCategory>? _roots;
  Map<int, List<VideoCategory>> _children = {};
  int? _selectedRootId;
  int? selectedCategoryId;
  final Map<int, int> _lastSelectedLeafByRoot = {};
  String? categoryError;
  String? _activeSourceFingerprint;
  String? _activeSourceId;

  /// 「我的频道」：主 tab 行展示的根分类 id 及顺序，按源持久化；
  /// null 表示未定制，展示全部根分类。
  List<int>? _myChannelIds;

  /// Feed/榜单分类分别保留滚动位置；切换 VOD 分类或来源时仍回到顶部。
  final _scrollMemory = FeedScrollMemory();
  bool _leafTabsExpanded = false;
  bool _leafTabsHiddenByScroll = false;
  bool _filterSidebarOpen = false;
  final _filmGridKey = GlobalKey();
  final _categoryHeaderKey = GlobalKey();
  final _hotBannersKey = GlobalKey();
  final _filterSidebarLink = LayerLink();
  bool _channelsPageOpen = false;
  bool? _routeIsCurrent;
  late final AppLifecycleListener _lifecycleListener;
  final Map<int, GlobalKey> _leafTabKeys = {};
  final Set<String> _crossSourceSearchingIds = {};
  final CuratedVodSearchPool _curatedSearchPool = CuratedVodSearchPool();
  late final _HomeSession _session;
  HomeSourceRecovery? _recovery;
  OverlayEntry? _progress;
  LocalHistoryEntry? _progressBack;
  int _visibilityEpoch = 0;
  String? _recoveryNote;
  bool _foreground = true;
  ModalRoute<dynamic>? _route;

  bool get _visibleAll =>
      mounted &&
      _foreground &&
      (_route?.isCurrent ?? true) &&
      (widget.active?.value ?? true) &&
      _selectedFeed == VideoFeed.updated &&
      selectedCategoryId == null;

  @override
  void initState() {
    super.initState();
    _session = ref.read(_homeSessionProvider);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    widget.active?.addListener(_handleAppTabVisibility);
    _lifecycleListener = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        if (_foreground) {
          _revalidateVisibleBrowse();
        } else {
          setState(_interrupt);
        }
      },
    );
    _discovery = DiscoveryFeedController(
      ref.read(homeDiscoveryRepositoryProvider),
    )..addListener(_changed);
    unawaited(_discovery.load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    final current = _route?.isCurrent ?? true;
    final returning = _routeIsCurrent == false && current;
    _routeIsCurrent = current;
    if (!current) _interrupt();
    if (returning) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _revalidateVisibleBrowse(),
      );
    }
  }

  void _handleAppTabVisibility() {
    if (!mounted) return;
    if (widget.active?.value == false) {
      _interrupt();
      _discoveryClick++;
      _discoveryProgress = null;
    }
    setState(() {});
    recommendedController?.setViewActive(
      (widget.active?.value ?? true) && _selectedFeed == VideoFeed.recommended,
    );
    _revalidateVisibleBrowse();
  }

  void _revalidateVisibleBrowse() {
    final browse = controller;
    if (!mounted ||
        !_foreground ||
        _recovery != null ||
        _routeIsCurrent == false ||
        widget.active?.value == false ||
        _selectedFeed != VideoFeed.updated ||
        browse == null) {
      return;
    }
    if (!_session.started && _visibleAll) {
      unawaited(_loadBrowse(browse));
    } else if (browse.items.isNotEmpty) {
      unawaited(browse.revalidate());
    }
    unawaited(_loadCategories(browse.source));
  }

  @override
  void dispose() {
    _interrupt();
    widget.active?.removeListener(_handleAppTabVisibility);
    _lifecycleListener.dispose();
    controller?.removeListener(_changed);
    controller?.dispose();
    curatedController?.removeListener(_changed);
    curatedController?.dispose();
    recommendedController?.removeListener(_changed);
    recommendedController?.dispose();
    _discoveryOpener?.cancel();
    _discovery.removeListener(_changed);
    _discovery.dispose();
    _curatedSearchPool.close();
    _scrollMemory.dispose();
    super.dispose();
  }

  void _toggleFilterSidebar() {
    final anchor = _visibleFilmAnchor();
    final position = _scrollMemory.scrollController.hasClients
        ? _scrollMemory.scrollController.position
        : null;
    final opens = !_filterSidebarOpen;
    setState(() => _filterSidebarOpen = opens);

    if (anchor == null || position == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _filterSidebarOpen != opens ||
          !_scrollMemory.scrollController.hasClients ||
          _scrollMemory.scrollController.position != position) {
        return;
      }
      final offset = _offsetForFilm(anchor);
      if (offset == null) return;
      position.jumpTo(
        offset.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    });
  }

  // Keep the film row immediately below the pinned header in view on reflow.
  ({int index, double inset})? _visibleFilmAnchor() {
    final grid = _filmGridKey.currentContext?.findRenderObject();
    final header = _categoryHeaderKey.currentContext?.size;
    if (grid is! RenderSliverGrid ||
        header == null ||
        grid.firstChild == null) {
      return null;
    }
    final constraints = grid.constraints;
    if (constraints.scrollOffset <= 0) return null;
    final layout = grid.gridDelegate.getLayout(constraints);
    final visibleOffset =
        constraints.scrollOffset + header.height + _heroTopInset;
    final index = layout.getMinChildIndexForScrollOffset(visibleOffset);
    final lastChild = grid.lastChild;
    if (lastChild != null && index > grid.indexOf(lastChild)) return null;
    return (
      index: index,
      inset:
          visibleOffset - layout.getGeometryForChildIndex(index).scrollOffset,
    );
  }

  double? _offsetForFilm(
    ({int index, double inset}) anchor, {
    double additionalWidth = 0,
  }) {
    final grid = _filmGridKey.currentContext?.findRenderObject();
    final header = _categoryHeaderKey.currentContext?.size;
    if (grid is! RenderSliverGrid || header == null) return null;
    final constraints = grid.constraints;
    final layout = grid.gridDelegate.getLayout(
      constraints.copyWith(
        crossAxisExtent: constraints.crossAxisExtent + additionalWidth,
      ),
    );
    final tile = layout.getGeometryForChildIndex(anchor.index);
    return constraints.precedingScrollExtent +
        tile.scrollOffset +
        anchor.inset.clamp(0.0, tile.mainAxisExtent) -
        header.height -
        _heroTopInset;
  }

  static const double _sidebarLabelSize = 16;

  double get _sidebarWidth =>
      (MediaQuery.textScalerOf(context).scale(_sidebarLabelSize) * 2 + 16)
          .clamp(56.0, 104.0);

  double get _reservedSidebarWidth => _filterSidebarOpen ? _sidebarWidth : 0;

  Widget _filterSidebar(VodSource source) {
    final colors = context.appColors;
    return CompositedTransformFollower(
      link: _filterSidebarLink,
      showWhenUnlinked: false,
      targetAnchor: Alignment.bottomLeft,
      child: SizedBox(
        width: _sidebarWidth,
        child: Material(
          key: const ValueKey('home-filter-sidebar'),
          color: colors.background,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.48,
            ),
            child: ListView(
              primary: false,
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              children: [
                for (final feed in _visibleFeeds(source))
                  ListTile(
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.all(Radius.circular(8)),
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    title: Text(
                      feed.label,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: _sidebarLabelSize,
                        fontWeight: _selectedFeed == feed
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    selected: _selectedFeed == feed,
                    selectedColor: colors.accentForeground,
                    selectedTileColor: colors.accentForeground.withValues(
                      alpha: 0.14,
                    ),
                    onTap: () => _selectFeed(source, feed),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  double? _fullWidthFeedOffset() {
    if (!_filterSidebarOpen) return null;
    final anchor = _visibleFilmAnchor();
    return anchor == null
        ? null
        : _offsetForFilm(anchor, additionalWidth: _sidebarWidth);
  }

  double _offsetForCurrentWidth(double fullWidthOffset) {
    if (!_filterSidebarOpen) return fullWidthOffset;
    final grid = _filmGridKey.currentContext?.findRenderObject();
    final header = _categoryHeaderKey.currentContext?.size;
    if (grid is! RenderSliverGrid || header == null) return fullWidthOffset;
    final constraints = grid.constraints;
    final gridStart = constraints.precedingScrollExtent;
    if (fullWidthOffset <= gridStart) return fullWidthOffset;
    final fullLayout = grid.gridDelegate.getLayout(
      constraints.copyWith(
        crossAxisExtent: constraints.crossAxisExtent + _sidebarWidth,
      ),
    );
    final visibleOffset =
        fullWidthOffset - gridStart + header.height + _heroTopInset;
    final index = fullLayout.getMinChildIndexForScrollOffset(visibleOffset);
    final inset =
        visibleOffset - fullLayout.getGeometryForChildIndex(index).scrollOffset;
    return _offsetForFilm((index: index, inset: inset)) ?? fullWidthOffset;
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      final effectiveScope = curatedController?.scope;
      if (effectiveScope != null && effectiveScope != _catalogScope) {
        _catalogScope = effectiveScope;
      }
    });
  }

  String _feedScrollKey(VodSource source) => _selectedFeed == VideoFeed.updated
      ? '${source.id}|${_selectedFeed.name}|${selectedCategoryId ?? ''}'
      : _selectedFeed == VideoFeed.recommended
      ? '${source.id}|${_selectedFeed.name}'
      : '${source.id}|${_selectedFeed.name}|${_selectedFeed == VideoFeed.doubanPopular ? _discovery.scope.name : _catalogScope.name}';

  void _ensureController(VodSource source, {VideoPage? firstPage}) {
    final sourceFingerprint = curatedVodSourceFingerprint(source);
    if (controller != null && _activeSourceFingerprint == sourceFingerprint) {
      return;
    }
    _interrupt();
    _recoveryNote = null;
    _discoveryOpener?.cancel();
    _discoveryOpener = null;
    _discoveryClick++;
    _discoveryProgress = null;
    final retainedRecommendation = recommendedController;
    if (!source.search &&
        _selectedFeed != VideoFeed.updated &&
        _selectedFeed != VideoFeed.doubanPopular) {
      retainedRecommendation?.setViewActive(false);
      _selectedFeed = VideoFeed.updated;
    }
    if (_activeSourceId == source.id &&
        _activeSourceFingerprint != null &&
        _activeSourceFingerprint != sourceFingerprint) {
      _curatedSearchPool.evictSource(_activeSourceFingerprint!);
    }
    _scrollMemory.resetAfterBuild();
    _scrollMemory.clear();
    controller?.removeListener(_changed);
    controller?.dispose();
    curatedController?.removeListener(_changed);
    curatedController?.dispose();
    final browse = PagedVideoController(
      ref.read(videoRepositoryProvider),
      source,
      browseRepository: ref.read(homeVodBrowseRepositoryProvider),
    )..addListener(_changed);
    controller = browse;
    curatedController = CuratedFeedController(
      catalogRepository: ref.read(tmdbCatalogRepositoryProvider),
      videoRepository: ref.read(videoRepositoryProvider),
      source: source,
      feed:
          _selectedFeed == VideoFeed.updated ||
              _selectedFeed == VideoFeed.recommended ||
              _selectedFeed == VideoFeed.doubanPopular
          ? VideoFeed.newReleases
          : _selectedFeed,
      scope: _catalogScope,
      searchPool: _curatedSearchPool,
    )..addListener(_changed);
    if (retainedRecommendation == null) {
      recommendedController = RecommendedFeedController(
        recommendationRepository: ref.read(recommendationRepositoryProvider),
        videoRepository: ref.read(videoRepositoryProvider),
        source: source,
        searchPool: _curatedSearchPool,
      )..addListener(_changed);
    } else {
      recommendedController = retainedRecommendation;
      unawaited(
        retainedRecommendation.switchVodSource(source).then((_) {
          if (!mounted ||
              _activeSourceFingerprint != sourceFingerprint ||
              _selectedFeed != VideoFeed.recommended ||
              retainedRecommendation.hasLoadedState) {
            return;
          }
          unawaited(_loadRecommendations());
        }),
      );
    }
    _activeSourceFingerprint = sourceFingerprint;
    _activeSourceId = source.id;
    _roots = null;
    _children = {};
    _selectedRootId = null;
    selectedCategoryId = null;
    _leafTabsExpanded = false;
    _filterSidebarOpen = _isIPad;
    _lastSelectedLeafByRoot.clear();
    _leafTabKeys.clear();
    categoryError = null;
    _myChannelIds = null;
    unawaited(_loadMyChannels(source, browse));
    if (_selectedFeed == VideoFeed.updated) {
      if (!_session.started && !_visibleAll) return;
      if (firstPage != null) {
        browse.installPage(firstPage);
      } else {
        unawaited(_loadBrowse(browse));
      }
      unawaited(_loadCategories(source));
    } else if (_selectedFeed == VideoFeed.recommended) {
      final recommendation = recommendedController!;
      recommendation.setViewActive(widget.active?.value ?? true);
      if (!recommendation.hasLoadedState) _loadRecommendations();
    } else if (_selectedFeed != VideoFeed.doubanPopular) {
      curatedController!.loadInitial();
    }
  }

  Future<void> _loadMyChannels(
    VodSource source,
    PagedVideoController browse,
  ) async {
    try {
      final ids = await MyChannelsStore.load(source.id);
      if (mounted && identical(controller, browse)) {
        setState(() => _myChannelIds = ids);
      }
    } catch (_) {
      // The default channel order stays available if preferences cannot load.
    }
  }

  Future<void> _loadCategories(VodSource source) async {
    final browse = controller;
    if (browse == null ||
        _activeSourceFingerprint != curatedVodSourceFingerprint(source)) {
      return;
    }
    bool isActive() => mounted && identical(controller, browse);
    if (categoryError != null) setState(() => categoryError = null);
    try {
      final result = await ref
          .read(homeVodBrowseRepositoryProvider)
          .categories(
            source,
            onStale: (cached) {
              if (!isActive() || _roots != null) return;
              final nav = buildCategoryNav(
                cached,
                featuredIds: source.featuredCategoryIds,
              );
              setState(() {
                _roots = nav.roots;
                _children = nav.children;
              });
            },
          );
      if (!isActive()) return;
      if (result.fromCache && _roots != null) return;
      final nav = buildCategoryNav(
        result.value,
        featuredIds: source.featuredCategoryIds,
      );
      final selectable = {
        for (final root in nav.roots) root.id,
        for (final kids in nav.children.values)
          for (final child in kids) child.id,
      };
      final selectionGone =
          (_selectedRootId != null &&
              !nav.roots.any((item) => item.id == _selectedRootId)) ||
          (selectedCategoryId != null &&
              !selectable.contains(selectedCategoryId));
      setState(() {
        _roots = nav.roots;
        _children = nav.children;
        if (selectionGone) {
          _leafTabsExpanded = false;
          _selectedRootId = null;
          selectedCategoryId = null;
        }
      });
      if (selectionGone && _selectedFeed == VideoFeed.updated) {
        await browse.loadInitial();
      }
    } catch (e) {
      if (isActive() && _roots == null) {
        setState(() => categoryError = e.toString());
      }
    }
  }

  /// 有子分类时，首次点击恢复上次选择或选中第一项，并展开子分类。
  Future<void> _selectRoot(int? rootId, {bool expandChildren = false}) async {
    _interrupt();
    _recoveryNote = null;
    final children = _children[rootId] ?? const <VideoCategory>[];
    if (rootId != null && children.isNotEmpty) {
      if (expandChildren && _selectedRootId == rootId) {
        setState(() {
          _leafTabsExpanded = !_leafTabsExpanded || _leafTabsHiddenByScroll;
          _leafTabsHiddenByScroll = false;
        });
        final leafId = selectedCategoryId;
        if (_leafTabsExpanded && leafId != null) {
          _revealLeafTab(leafId);
        }
        return;
      }
      final rememberedLeafId = _lastSelectedLeafByRoot[rootId];
      final leafId = children.any((child) => child.id == rememberedLeafId)
          ? rememberedLeafId!
          : children.first.id;
      await _selectRootLeaf(rootId, leafId, expandChildren: expandChildren);
      return;
    }
    _scrollMemory.reset();
    setState(() {
      _leafTabsExpanded = false;
      _selectedRootId = rootId;
      selectedCategoryId = rootId;
    });
    await controller?.loadInitial(
      category: rootId,
      selectedFeed: controller?.feed,
    );
  }

  Future<void> _selectRootLeaf(
    int rootId,
    int leafId, {
    bool expandChildren = false,
  }) async {
    _interrupt();
    _recoveryNote = null;
    _scrollMemory.reset();
    setState(() {
      _leafTabsExpanded = expandChildren;
      _leafTabsHiddenByScroll = false;
      _selectedRootId = rootId;
      selectedCategoryId = leafId;
      _lastSelectedLeafByRoot[rootId] = leafId;
    });
    if (expandChildren) _revealLeafTab(leafId);
    await controller?.loadInitial(
      category: leafId,
      selectedFeed: controller?.feed,
    );
  }

  Future<void> _selectFeed(VodSource source, VideoFeed feed) async {
    if (_selectedFeed == feed) return;
    _interrupt();
    _recoveryNote = null;
    if (feed != VideoFeed.updated &&
        feed != VideoFeed.doubanPopular &&
        !source.search) {
      showAppToast(context, '当前来源不支持榜单资源检索');
      return;
    }
    _scrollMemory.savePosition(
      _feedScrollKey(source),
      offset: _fullWidthFeedOffset(),
    );
    final scrollTransition = _scrollMemory.beginTransition();
    if (_selectedFeed == VideoFeed.recommended) {
      recommendedController?.setViewActive(false);
    }
    setState(() {
      _discoveryClick++;
      _discoveryProgress = null;
      _selectedFeed = feed;
    });
    if (feed == VideoFeed.updated) {
      unawaited(_loadCategories(source));
      await controller?.loadInitial(
        category: selectedCategoryId,
        selectedFeed: VideoFeed.updated,
      );
    } else if (feed == VideoFeed.recommended) {
      final recommendation = recommendedController;
      recommendation?.setViewActive(widget.active?.value ?? true);
      if (!(recommendation?.hasLoadedState ?? false)) {
        await _loadRecommendations();
      }
    } else if (feed == VideoFeed.doubanPopular) {
      await _discovery.load();
    } else {
      await curatedController?.selectFeed(feed);
    }
    if (mounted && _selectedFeed == feed) {
      _scrollMemory.finishTransition(
        scrollTransition,
        currentKey: () => _feedScrollKey(source),
        resolveOffset: _offsetForCurrentWidth,
      );
    }
  }

  void _revealLeafTab(int leafId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tabContext = _leafTabKeys[leafId]?.currentContext;
      if (tabContext == null) return;
      final target = tabContext.findRenderObject();
      if (target == null) return;
      Scrollable.maybeOf(tabContext)?.position.ensureVisible(
        target,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  List<VideoFeed> _visibleFeeds(VodSource source) {
    return [
      for (final feed in _productEnabledFeeds)
        if (feed != VideoFeed.recommended || source.search) feed,
    ];
  }

  Future<void> _loadRecommendations({bool forceRefresh = false}) async {
    final c = recommendedController;
    if (c == null) return;
    await c.loadInitial(
      history: ref.read(watchHistoryProvider).value ?? const [],
      library: ref.read(favoriteControllerProvider).value ?? const [],
      forceRefresh: forceRefresh,
    );
  }

  Future<void> _selectCatalogScope(
    VodSource source,
    TmdbCatalogScope scope,
  ) async {
    if (_catalogScope == scope) return;
    _scrollMemory.savePosition(
      _feedScrollKey(source),
      offset: _fullWidthFeedOffset(),
    );
    final scrollTransition = _scrollMemory.beginTransition();
    setState(() => _catalogScope = scope);
    await curatedController?.selectScope(scope);
    if (mounted && _catalogScope == scope) {
      _scrollMemory.finishTransition(
        scrollTransition,
        currentKey: () => _feedScrollKey(source),
        resolveOffset: _offsetForCurrentWidth,
      );
    }
  }

  /// 打开「全部频道」全屏页面：选择分类、管理我的频道（增删/拖拽排序）。
  Future<void> _openChannelsPage(VodSource source) async {
    final roots = _roots;
    if (roots == null || roots.isEmpty || _channelsPageOpen) return;
    _channelsPageOpen = true;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CategoryChannelsPage(
          roots: roots,
          children: _children,
          myChannelIds: _myChannelIds,
          selectedRootId: _selectedRootId,
          selectedCategoryId: selectedCategoryId,
          onSelectRoot: _selectRoot,
          onSelectLeaf: (rootId, leafId) => _selectRootLeaf(rootId, leafId),
          onAddRoot: (id) => _addMyChannel(source, id),
          onRemoveRoot: (id) => _removeMyChannel(source, id),
          onReorder: (ids) => _reorderMyChannels(source, ids),
          onReset: () => _resetMyChannels(source),
        ),
      ),
    );
    _channelsPageOpen = false;
  }

  /// 当前生效的「我的频道」id 列表（未定制时为全部根分类）。
  List<int> _currentMyChannelIds() =>
      _myChannelIds ??
      [for (final root in _roots ?? <VideoCategory>[]) root.id];

  Future<void> _addMyChannel(VodSource source, int rootId) async {
    final current = _currentMyChannelIds();
    if (current.contains(rootId)) return;
    final next = [...current, rootId];
    setState(() => _myChannelIds = next);
    await MyChannelsStore.save(source.id, next);
  }

  Future<void> _removeMyChannel(VodSource source, int rootId) async {
    final next = _currentMyChannelIds().where((id) => id != rootId).toList();
    setState(() => _myChannelIds = next);
    await MyChannelsStore.save(source.id, next);
    // 移除的正是当前选中分类时回到「最新」。
    if (_selectedRootId == rootId) await _selectRoot(null);
  }

  Future<void> _reorderMyChannels(VodSource source, List<int> ids) async {
    setState(() => _myChannelIds = ids);
    await MyChannelsStore.save(source.id, ids);
  }

  Future<void> _resetMyChannels(VodSource source) async {
    setState(() => _myChannelIds = null);
    await MyChannelsStore.reset(source.id);
  }

  bool _sourceStillEnabled(String id) =>
      mounted &&
      ref.read(vodSourceRegistryProvider).value?.findById(id)?.enabled == true;

  Future<void> _openDiscovery(HomeDiscoveryItem item, VodSource source) async {
    final registry = ref.read(vodSourceRegistryProvider).value;
    if (registry == null) return;
    final service = CrossSourceSearchService(
      repository: ref.read(videoRepositoryProvider),
      registry: registry,
      isEnabled: _sourceStillEnabled,
    );
    final opener = _discoveryOpener ??= DiscoveryItemOpener(service);
    final click = ++_discoveryClick;
    final fingerprint = curatedVodSourceFingerprint(source);
    bool current() {
      if (!mounted ||
          click != _discoveryClick ||
          _activeSourceFingerprint != fingerprint) {
        return false;
      }
      final effective = _effectiveSource();
      return effective != null &&
          curatedVodSourceFingerprint(effective) == fingerprint;
    }

    if (_discoveryProgress != null) setState(() => _discoveryProgress = null);
    final delay = Timer(const Duration(milliseconds: 400), () {
      if (current() && ModalRoute.of(context)?.isCurrent == true) {
        setState(
          () => _discoveryProgress = '正在${source.name}查找《${item.title}》',
        );
      }
    });
    final CrossSourceSearchResult? result;
    try {
      result = await opener.open(item, source);
    } finally {
      delay.cancel();
      if (mounted && click == _discoveryClick && _discoveryProgress != null) {
        setState(() => _discoveryProgress = null);
      }
    }
    if (!mounted ||
        !current() ||
        result == null ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    if (result.status == CrossSourceSearchStatus.matched &&
        result.candidate != null) {
      _open(result.candidate!);
      return;
    }
    final alternatives = service.candidateSources(
      excludedSourceId: source.id,
      limit: 3,
    );
    final action = await showDiscoveryCandidateSheet(
      context,
      item: item,
      result: result,
      alternatives: alternatives,
      onOpen: _open,
      onRetry: () => _openDiscovery(item, source),
      onSearchAll: () {
        final saved = ref.read(selectedVodSourceProvider).value;
        if (saved == null) return;
        ref
            .read(searchLaunchRequestProvider.notifier)
            .launch(keyword: item.title, sourceId: saved.id);
      },
      onSearch: (other) => ref
          .read(searchLaunchRequestProvider.notifier)
          .launch(
            keyword: item.title,
            sourceId: other.id,
            mode: SearchLaunchMode.reviewCurrentSource,
          ),
    );
    if (current()) action?.call();
  }

  void _open(Video video) {
    final current = homeContinueWatchingRecord(
      ref.read(watchHistoryProvider).value ?? [],
    );
    if (current != null && current.video.globalId != video.globalId) {
      ref.read(continueWatchingSessionHiddenProvider.notifier).hide();
    }
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => VideoDetailPage(video: video)));
  }

  /// 跨源查找公共骨架：登记进行中状态 → 逐个解析备用来源的严格匹配 →
  /// 命中即打开，未命中弹“未找到”提示。推荐流在此基础上附带上报事件。
  Future<void> _runCrossSourceSearch({
    required String trackingId,
    required VideoSearchTarget target,
    required VodSource currentSource,
    required String notFoundTitle,
    Future<void> Function()? beforeSearch,
    Future<void> Function()? onResolved,
  }) async {
    if (_crossSourceSearchingIds.contains(trackingId)) return;
    final registry = ref.read(vodSourceRegistryProvider).value;
    if (registry == null) {
      showAppToast(context, '来源列表尚未就绪');
      return;
    }
    setState(() => _crossSourceSearchingIds.add(trackingId));
    await beforeSearch?.call();
    final service = CrossSourceSearchService(
      repository: ref.read(videoRepositoryProvider),
      registry: registry,
      isEnabled: _sourceStillEnabled,
    );
    final results = await service.search(
      target,
      excludedSourceId: currentSource.id,
      limit: 3,
    );
    Video? resolved;
    for (final result in results.where(
      (result) => result.status == CrossSourceSearchStatus.matched,
    )) {
      try {
        final video = await service.resolve(result);
        if (_sourceStillEnabled(video.sourceId)) {
          resolved = video;
          break;
        }
      } catch (_) {
        // 某一来源只有列表数据但无法解析播放时，继续尝试下一候选来源。
      }
    }
    if (!mounted) return;
    setState(() => _crossSourceSearchingIds.remove(trackingId));
    if (resolved != null) {
      await onResolved?.call();
      if (_sourceStillEnabled(resolved.sourceId)) _open(resolved);
      return;
    }
    final failed = results
        .where(
          (result) => result.status == CrossSourceSearchStatus.requestFailed,
        )
        .length;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('未找到可播放资源'),
        content: Text(
          failed == results.length && results.isNotEmpty
              ? '备用来源本次均请求失败，请稍后重试。'
              : '已检索 ${results.length} 个备用来源，暂未找到可解析播放的《$notFoundTitle》。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _findAcrossSources(
    VodSource currentSource,
    TmdbCatalogItem item,
  ) => _runCrossSourceSearch(
    trackingId: item.globalId,
    target: VideoSearchTarget.fromCatalog(item),
    currentSource: currentSource,
    notFoundTitle: item.localizedTitle,
  );

  Future<void> _findRecommendationAcrossSources(
    VodSource currentSource,
    RecommendedCandidateSlot slot,
  ) {
    final candidate = slot.candidate;
    return _runCrossSourceSearch(
      trackingId: candidate.identity,
      target: candidate.searchTarget,
      currentSource: currentSource,
      notFoundTitle: candidate.title,
      beforeSearch: () async => recommendedController?.reportManualEvent(
        slot,
        RecommendationEventType.sourceSwitchOpened,
      ),
      onResolved: () async => recommendedController?.reportManualEvent(
        slot,
        RecommendationEventType.manualPlayableFound,
      ),
    );
  }

  Future<void> _handleUnavailableEntry(
    VodSource currentSource,
    CuratedFeedEntry entry,
  ) async {
    final item = entry.catalogItem;
    final query = entry.query.trim().isEmpty
        ? item.localizedTitle
        : entry.query.trim();
    final hasResults = entry.rawResultCount > 0;
    final candidates = entry.candidateTitles.take(3).join('、');
    final action = await showHomeUnavailableDialog(
      context,
      title: hasResults ? '当前来源有结果但无法确认' : '当前来源无结果',
      message: hasResults
          ? '使用“$query”在 ${currentSource.name} 搜索到 '
                '${entry.rawResultCount} 条结果，但自动匹配无法确认正确影片。'
                '${candidates.isEmpty ? '' : '\n候选：$candidates'}'
          : '使用“$query”在 ${currentSource.name} 未搜索到结果。'
                '你可以进入搜索页调整关键词，或继续查找 3 个备用源。',
      confirmLabel: hasResults ? '查看搜索结果' : '前往搜索页',
    );
    if (!mounted || action == null) return;
    switch (action) {
      case HomeUnavailableAction.reviewCurrentSource:
        ref
            .read(searchLaunchRequestProvider.notifier)
            .launch(
              keyword: query,
              sourceId: currentSource.id,
              mode: SearchLaunchMode.reviewCurrentSource,
            );
        return;
      case HomeUnavailableAction.searchBackups:
        await _findAcrossSources(currentSource, item);
        return;
    }
  }

  Future<void> _handleRecommendedUnavailable(
    VodSource currentSource,
    RecommendedCandidateSlot slot,
  ) async {
    final candidate = slot.candidate;
    final query = slot.query.trim().isEmpty
        ? candidate.title
        : slot.query.trim();
    final hasResults = slot.rawResultCount > 0;
    final searchFailed = slot.status == RecommendedCandidateStatus.failed;
    final candidates = slot.candidateTitles.take(3).join('、');
    final action = await showHomeUnavailableDialog(
      context,
      title: searchFailed
          ? '当前来源搜索失败'
          : hasResults
          ? '当前来源有结果但无法确认'
          : '当前来源无结果',
      message: searchFailed
          ? '使用“$query”搜索 ${currentSource.name} 时请求失败。'
                '你可以进入搜索页重试，或继续查找 3 个备用源。'
          : hasResults
          ? '使用“$query”在 ${currentSource.name} 搜索到 '
                '${slot.rawResultCount} 条结果，但自动匹配无法确认正确影片。'
                '${candidates.isEmpty ? '' : '\n候选：$candidates'}'
          : '使用“$query”在 ${currentSource.name} 未搜索到结果。'
                '你可以进入搜索页调整关键词，或继续查找 3 个备用源。',
      confirmLabel: hasResults && !searchFailed ? '查看搜索结果' : '前往搜索页',
    );
    if (!mounted || action == null) return;
    switch (action) {
      case HomeUnavailableAction.reviewCurrentSource:
        recommendedController?.reportManualEvent(
          slot,
          RecommendationEventType.manualSearchOpened,
        );
        ref
            .read(searchLaunchRequestProvider.notifier)
            .launch(
              keyword: query,
              sourceId: currentSource.id,
              mode: SearchLaunchMode.reviewCurrentSource,
            );
        return;
      case HomeUnavailableAction.searchBackups:
        await _findRecommendationAcrossSources(currentSource, slot);
        return;
    }
  }

  void _handleCuratedSlot(VodSource source, CuratedSearchSlot slot) {
    switch (slot.status) {
      case CuratedSlotStatus.available:
        final video = slot.matchedVideo;
        if (video != null) _open(video);
        return;
      case CuratedSlotStatus.queued:
        curatedController?.prioritizeSlot(slot.slotId);
        return;
      case CuratedSlotStatus.failed:
        curatedController?.retrySlot(slot.slotId);
        return;
      case CuratedSlotStatus.searching:
      case CuratedSlotStatus.unavailable:
      case CuratedSlotStatus.ambiguous:
      case CuratedSlotStatus.duplicate:
        _handleUnavailableEntry(
          source,
          CuratedFeedEntry(
            catalogItem: slot.catalogItem,
            matchedVideo: slot.matchedVideo,
            status: slot.status == CuratedSlotStatus.ambiguous
                ? CuratedMatchStatus.ambiguous
                : CuratedMatchStatus.notFound,
            rawResultCount: slot.rawResultCount,
            query: slot.query,
            candidateTitles: slot.candidateTitles,
          ),
        );
        return;
    }
  }

  /// 主 tab 行实际展示的根分类：按「我的频道」定制过滤并保持顺序；
  /// 未定制或定制全部失效时回退为全部根分类。
  List<VideoCategory>? get _visibleRoots {
    final roots = _roots;
    if (roots == null) return null;
    final ids = _myChannelIds;
    if (ids == null) return roots;
    final byId = {for (final root in roots) root.id: root};
    final mine = [
      for (final id in ids)
        if (byId.containsKey(id)) byId[id]!,
    ];
    return mine.isEmpty ? roots : mine;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(manualSourceSelectionProvider, (_, _) {
      _interrupt();
      setState(() {
        _session.temporary = null;
        _recoveryNote = null;
      });
    });
    ref.listen(vodSourceRegistryProvider, (_, next) {
      if (next.isLoading || next.hasError || _effectiveSource() == null) {
        _interrupt();
      }
    });
    // 内容过滤开关变化：丢弃旧控制器，由 _ensureController 用重建后的
    // repository（含新开关状态）重新加载列表与分类。
    // 首次从 loading 解析出默认值时不算变化，避免启动时双重加载。
    ref.listen(contentFilterEnabledProvider, (previous, next) {
      final before = previous?.value;
      final after = next.value;
      if (before == null || after == null || before == after) return;
      _interrupt();
      _scrollMemory.resetAfterBuild();
      controller?.removeListener(_changed);
      controller?.dispose();
      curatedController?.removeListener(_changed);
      curatedController?.dispose();
      recommendedController?.removeListener(_changed);
      recommendedController?.dispose();
      _curatedSearchPool.clearAll();
      controller = null;
      curatedController = null;
      recommendedController = null;
      _activeSourceFingerprint = null;
      _activeSourceId = null;
      setState(() {});
    });
    final sourceState = ref.watch(selectedVodSourceProvider);
    ref.watch(vodSourceCustomizationsProvider);
    // A saved opt-out must be resolved before the first cache key is chosen.
    if (ref.watch(contentFilterEnabledProvider).isLoading &&
        controller == null) {
      return const AppLoadingView();
    }
    return sourceState.when(
      loading: () => const SafeArea(
        bottom: false,
        child: AppLoadingView(label: '正在加载来源…'),
      ),
      error: (error, _) => SafeArea(
        bottom: false,
        child: AppErrorView(
          message: '$error',
          onRetry: () => ref.invalidate(selectedVodSourceProvider),
        ),
      ),
      data: (saved) {
        final source = _effectiveSource() ?? saved;
        if (source.id == saved.id) _session.temporary = null;
        _ensureController(source);
        // Preserve the bottom inset for the grid beneath the floating navigation.
        return SafeArea(
          top: !_immersiveHero,
          bottom: false,
          child: _buildContent(source),
        );
      },
    );
  }

  bool get _isIPad =>
      !kIsWeb &&
      Theme.of(context).platform == TargetPlatform.iOS &&
      MediaQuery.sizeOf(context).shortestSide >= 600;

  bool get _immersiveHero =>
      _selectedFeed == VideoFeed.updated &&
      (_discovery.view?.banners.any((item) => item.backdropUrl != null) ??
          false) &&
      (_isPhone || (_isIPad && MediaQuery.sizeOf(context).width >= 760));

  bool get _isPhone {
    final platform = Theme.of(context).platform;
    final window = MediaQuery.sizeOf(context);
    if (kIsWeb ||
        (platform != TargetPlatform.iOS &&
            platform != TargetPlatform.android) ||
        window.shortestSide >= 600) {
      return false;
    }
    // The display stays tablet-sized when its app window enters Split View.
    final display = View.of(context).display;
    return display.size.isEmpty ||
        display.size.shortestSide / display.devicePixelRatio < 600;
  }

  double get _heroTopInset =>
      _immersiveHero ? MediaQuery.paddingOf(context).top : 0;

  bool _onContentScroll(ScrollNotification notification) {
    if (_selectedFeed == VideoFeed.updated &&
        _leafTabsExpanded &&
        notification is UserScrollNotification &&
        notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        notification.metrics.maxScrollExtent >
            notification.metrics.minScrollExtent &&
        notification.direction != ScrollDirection.idle) {
      final hideLeafTabs = notification.direction == ScrollDirection.reverse;
      if (_leafTabsHiddenByScroll != hideLeafTabs) {
        setState(() => _leafTabsHiddenByScroll = hideLeafTabs);
      }
    }
    return _scrollMemory.trackLoadingInteraction(notification);
  }

  Widget _buildContent(VodSource source) => Stack(
    children: [
      Positioned.fill(
        child: NotificationListener<ScrollNotification>(
          onNotification: _onContentScroll,
          child: _body(source),
        ),
      ),
      if (_discoveryProgress case final message?)
        Positioned.fill(
          child: IgnorePointer(
            child: Center(
              child: Semantics(
                liveRegion: true,
                child: Chip(
                  label: Text(
                    message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
        ),
      if (_filterSidebarOpen)
        Positioned.fill(
          child: Align(
            alignment: Alignment.topLeft,
            child: _filterSidebar(source),
          ),
        ),
      Positioned(
        right: 16,
        bottom: MediaQuery.paddingOf(context).bottom + 16,
        child: HomeBackToTopButton(
          showBackToTop: _scrollMemory.showBackToTop,
          onTap: _scrollMemory.scrollToTop,
        ),
      ),
    ],
  );

  List<Widget> _homeHeaderSlivers(VodSource source) {
    final immersive = _immersiveHero;
    final compact = immersive && _isPhone;
    final heroHeight = immersive ? _immersiveHeroHeight : null;
    final banners = _selectedFeed == VideoFeed.updated
        ? HomeHotBanners(
            key: _hotBannersKey,
            items: _discovery.view?.banners ?? [],
            active: widget.active?.value ?? true,
            immersiveHeight: heroHeight,
            compact: compact,
            onTap: (item) => _openDiscovery(item, source),
          )
        : null;
    final expandedChildren =
        _selectedFeed == VideoFeed.updated &&
            _leafTabsExpanded &&
            !_leafTabsHiddenByScroll
        ? _children[_selectedRootId] ?? const <VideoCategory>[]
        : const <VideoCategory>[];
    final headerHeight =
        HomeCategoryHeader.rowHeight(context) +
        (expandedChildren.isEmpty
            ? 0
            : HomeCategoryHeader.childRowHeight(context)) +
        1;
    return [
      if (immersive)
        SliverPersistentHeader(
          key: const ValueKey('home-immersive-header'),
          pinned: true,
          delegate: HomeImmersiveHeaderDelegate(
            topInset: _heroTopInset,
            height: heroHeight!,
            surface: context.appColors.background,
            carousel: banners!,
            toolbar: _introHeader(overArtwork: true, compact: compact),
          ),
        )
      else
        SliverToBoxAdapter(child: _introHeader()),
      SliverToBoxAdapter(
        child: ContinueWatchingSection(topPadding: immersive ? 8 : 0),
      ),
      if (!immersive && banners != null) SliverToBoxAdapter(child: banners),
      SliverPersistentHeader(
        pinned: true,
        delegate: HomePinnedHeaderDelegate(
          height: headerHeight,
          child: HomeCategoryHeader(
            opaque: immersive,
            sourceId: source.id,
            selectedFeed: _selectedFeed,
            catalogScope: _catalogScope,
            discoveryScope: _discovery.scope,
            onSelectDiscoveryScope: (scope) {
              _scrollMemory.resetAfterBuild();
              _discovery.selectScope(scope);
            },
            selectedRootId: _selectedRootId,
            selectedCategoryId: selectedCategoryId,
            visibleRoots: _visibleRoots,
            children: _children,
            expandedChildren: expandedChildren,
            leafTabKeys: _leafTabKeys,
            categoryError: categoryError,
            filterSidebarOpen: _filterSidebarOpen,
            onToggleFilterSidebar: _toggleFilterSidebar,
            headerKey: _categoryHeaderKey,
            sidebarLink: _filterSidebarLink,
            onSelectCatalogScope: (scope) => _selectCatalogScope(source, scope),
            onSelectRoot: (rootId) => _selectRoot(rootId, expandChildren: true),
            onSelectRootLeaf: (rootId, leafId) =>
                _selectRootLeaf(rootId, leafId, expandChildren: true),
            onLoadCategories: () => _loadCategories(source),
            onOpenChannelsPage: () => _openChannelsPage(source),
          ),
        ),
      ),
    ];
  }

  double get _immersiveHeroHeight {
    final window = MediaQuery.sizeOf(context);
    final titleSize = MediaQuery.textScalerOf(context).scale(25);
    if (_isIPad) {
      return (window.width * 0.4).clamp(320.0, 360.0) +
          (titleSize - 50).clamp(0.0, 100.0);
    }
    final compactWithHistory =
        window.shortestSide < 600 &&
        !ref.watch(continueWatchingSessionHiddenProvider) &&
        ref.watch(
          watchHistoryProvider.select(
            (history) =>
                homeContinueWatchingRecord(history.value ?? []) != null,
          ),
        );
    final artworkHeight = (window.width * (compactWithHistory ? .48 : .60))
        .clamp(compactWithHistory ? 172.0 : 220.0, 280.0)
        .clamp(0.0, window.height * 0.55);
    return _heroTopInset +
        artworkHeight +
        ((titleSize - 25) * 2).clamp(0.0, 130.0);
  }

  Widget _introHeader({bool overArtwork = false, bool compact = false}) {
    final isiOS = Theme.of(context).platform == TargetPlatform.iOS;
    final foreground = compact ? const Color(0xFFF7F4EE) : Colors.white;
    return Container(
      key: const ValueKey('home-intro-header'),
      color: overArtwork
          ? null
          : context.appColors.background.withValues(alpha: 0.55),
      padding: EdgeInsets.symmetric(horizontal: 8, vertical: compact ? 0 : 4),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                heightFactor: 1,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onLongPress: _confirmToggleContentFilter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: compact && isiOS ? 44 : 48,
                      minWidth: compact ? 48 : 0,
                    ),
                    child: Align(
                      alignment: compact
                          ? AlignmentDirectional.topStart
                          : Alignment.center,
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Padding(
                        padding: EdgeInsets.only(
                          top: compact ? (isiOS ? 2 : 4) : 0,
                        ),
                        child: Text(
                          'Jive',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: overArtwork ? foreground : null,
                            fontSize: compact ? 18 : 26,
                            height: compact ? 28 / 18 : null,
                            fontWeight: compact
                                ? FontWeight.w600
                                : FontWeight.w700,
                            shadows: overArtwork
                                ? [
                                    Shadow(
                                      color: compact
                                          ? Colors.black54
                                          : Colors.black87,
                                      blurRadius: compact ? 3 : 5,
                                      offset: const Offset(0, 1),
                                    ),
                                  ]
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              heightFactor: 1,
              child: SourceIndicatorButton(
                overrideSelectedId: _session.temporary?.id,
                temporaryHome: _session.temporary != null,
                compact: compact,
                style: overArtwork
                    ? TextButton.styleFrom(
                        foregroundColor: foreground,
                        backgroundColor: compact
                            ? Colors.transparent
                            : const Color(0x9909090B),
                      )
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 长按「Jive」标题切换敏感内容过滤（默认开启），选择持久化。
  Future<void> _confirmToggleContentFilter() async {
    final enabled = ref.read(contentFilterEnabledProvider).value ?? true;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(enabled ? '关闭内容过滤？' : '开启内容过滤？'),
        content: Text(
          enabled ? '当前已隐藏伦理、擦边等敏感分类及其内容。关闭后将显示全部分类。' : '开启后将隐藏伦理、擦边等敏感分类及其内容。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(enabled ? '关闭过滤' : '开启过滤'),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    await ref.read(contentFilterEnabledProvider.notifier).setEnabled(!enabled);
  }

  VodSource? _effectiveSource() {
    final saved = ref.read(selectedVodSourceProvider).value;
    final temporary = _session.temporary;
    if (temporary == null || saved == null) return saved;
    final registry = ref.read(vodSourceRegistryProvider).value;
    final live = registry?.findById(temporary.id);
    return live != null &&
            live.enabled &&
            live.isHttps &&
            registry!.adapterFor(live) != null &&
            connectionFingerprint(live) == connectionFingerprint(temporary)
        ? live
        : saved;
  }

  void _interrupt() {
    _visibilityEpoch++;
    _recovery?.cancel();
    _recovery = null;
    _removeProgress();
  }

  Future<void> _showProgress(HomeSourceRecovery round, String reason) {
    final entry = OverlayEntry(
      builder: (_) => HomeSourceProgress(
        reason: reason,
        recovery: round,
        onCancel: _cancelRecovery,
      ),
    );
    _progress = entry;
    _route?.addLocalHistoryEntry(
      _progressBack = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          if (_progressBack != null) _cancelRecovery();
        },
      ),
    );
    Overlay.of(context, rootOverlay: true).insert(entry);
    // The barrier, cancellation and initial progress must paint first.
    return WidgetsBinding.instance.endOfFrame;
  }

  void _removeProgress() {
    final back = _progressBack;
    _progressBack = null;
    back?.remove();
    _progress?.remove();
    _progress?.dispose();
    _progress = null;
  }

  void _cancelRecovery() {
    if (_recovery == null) return;
    _session.cancelled = true;
    _recovery!.cancel(byUser: true);
    setState(_interrupt);
  }

  Future<void> _loadBrowse(
    PagedVideoController browse, {
    bool refresh = false,
  }) async {
    if (_recovery != null || (refresh && browse.loading)) return;
    final epoch = _visibilityEpoch;
    final health = ref.read(sourceHealthServiceProvider);
    final network = health.networkSession;
    final eligible =
        _visibleAll && browse.items.isEmpty && (refresh || !_session.started);
    if (_visibleAll) _session.started = true;
    _recoveryNote = null;
    final load = refresh ? browse.refresh() : browse.loadInitial();
    final generation = browse.generation;
    await load;
    if (!eligible ||
        !_visibleAll ||
        epoch != _visibilityEpoch ||
        !identical(controller, browse) ||
        browse.generation != generation ||
        network != health.networkSession ||
        browse.items.isNotEmpty) {
      return;
    }
    final failure = browse.firstPageFailure;
    if (failure != null &&
        SourceHealthService.classifyError(failure) ==
            SourceFailureReason.cancelled) {
      return;
    }
    final step = failure != null
        ? HomeRecoveryStep.candidates
        : browse.firstPageFromCache
        ? HomeRecoveryStep.recheck
        : browse.hasMore
        ? HomeRecoveryStep.nextPage
        : HomeRecoveryStep.candidates;
    // Manual selection or cancellation protects against crossing sources.
    // An explicit retry may still need page two of the same source.
    final allowAlternatives =
        !_session.cancelled && ref.read(manualSourceSelectionProvider) == 0;
    if (!allowAlternatives &&
        (!refresh || step == HomeRecoveryStep.candidates)) {
      return;
    }
    await _recover(
      browse,
      step,
      manual: false,
      allowAlternatives: allowAlternatives,
    );
  }

  Future<void> _recover(
    PagedVideoController browse,
    HomeRecoveryStep step, {
    required bool manual,
    bool allowAlternatives = true,
  }) async {
    final health = ref.read(sourceHealthServiceProvider);
    if (!_visibleAll ||
        _recovery != null ||
        browse.loading ||
        browse.items.isNotEmpty ||
        ref.read(vodSourceRegistryProvider).value == null) {
      return;
    }
    if (health.isOffline) return;
    final generation = browse.generation;
    final epoch = _visibilityEpoch;
    final filter = ref.read(contentFilterEnabledProvider).value ?? true;
    bool current() {
      if (!_visibleAll ||
          _visibilityEpoch != epoch ||
          !identical(controller, browse) ||
          browse.generation != generation ||
          (ref.read(contentFilterEnabledProvider).value ?? true) != filter) {
        return false;
      }
      final source = _effectiveSource();
      return source != null &&
          source.enabled &&
          curatedVodSourceFingerprint(source) == _activeSourceFingerprint;
    }

    final settings =
        ref.read(vodSourceCustomizationsProvider).value ??
        VodSourceCustomizations();
    final round = HomeSourceRecovery(
      source: browse.source,
      browse: ref.read(homeVodBrowseRepositoryProvider),
      registry: () => ref.read(vodSourceRegistryProvider).value,
      health: health,
      settings: settings,
      allowAlternatives: allowAlternatives,
      isCurrent: current,
    );
    final failure = browse.firstPageFailure;
    final failureReason = failure == null
        ? null
        : SourceHealthService.classifyError(failure);
    final cooling =
        PlaybackTraceConfig.enabled &&
        failureReason == SourceFailureReason.unknown &&
        health.stateFor(browse.source, SourceCapability.list).status ==
            SourceHealthStatus.cooling;
    final reason = failure == null
        ? '当前来源暂无可展示的影片'
        : failureReason == SourceFailureReason.timeout
        ? '当前来源响应超时'
        : '当前来源暂时无法加载';
    final defaultId = ref.read(selectedVodSourceProvider).value?.id;
    final elapsed = PlaybackTraceConfig.enabled ? Stopwatch() : null;
    var outcome = 'interrupted';
    String? winner;
    setState(() {
      _recovery = round;
      _recoveryNote = null;
    });
    try {
      final match = await round.run(
        start: step,
        beforeProbe: () async {
          if (!current()) return;
          elapsed?.start();
          await _showProgress(round, reason);
        },
      );
      if (!mounted || !current() || round.cancelled) return;
      if (match == null) {
        if (!allowAlternatives) {
          outcome = 'currentEmpty';
          return;
        }
        outcome = round.total == 0 ? 'noCandidates' : 'exhausted';
        _recoveryNote = round.total == 0 ? '暂无可探测的备用来源' : '本次未找到可展示影片的来源';
        return;
      }
      if (!round.canCommit(match.source)) return;
      winner = match.source.id;
      outcome = round.step.name;
      if (!match.fromCache) {
        unawaited(round.browse.rememberPage(match.source, match.page));
      }
      if (match.source.id == browse.source.id) {
        browse.installPage(match.page);
      } else {
        _useMatch(match, settings);
      }
    } finally {
      if (PlaybackTraceConfig.enabled) {
        writeDiagnostic('JIVE_HOME_RECOVERY', {
          'sourceId': browse.source.id,
          'defaultId': defaultId,
          'manual': manual,
          'reason': cooling ? 'cooling' : failureReason?.name ?? 'empty',
          'outcome': round.cancelledByUser ? 'cancelled' : outcome,
          'winner': winner,
          'elapsedMs': elapsed?.elapsedMilliseconds,
          'batches': round.batch,
          'requests': round.networkRequests,
          'cacheHits': round.cacheHits,
          'completed': round.completed,
          'total': round.total,
        });
      }
      if (identical(_recovery, round)) {
        _removeProgress();
        setState(() => _recovery = null);
      }
      round.dispose();
    }
  }

  void _useMatch(HomeSourceMatch match, VodSourceCustomizations settings) {
    final saved = ref.read(selectedVodSourceProvider).requireValue;
    _session.temporary = saved.id == match.source.id ? null : match.source;
    _ensureController(match.source, firstPage: match.page);
    final name = vodSourceDisplayName(match.source, settings);
    if (_session.temporary == null) {
      showAppToast(context, '首页已切回$name');
      return;
    }
    showAppToast(
      context,
      '首页已临时切换到$name',
      actionLabel: '切回${vodSourceDisplayName(saved, settings)}',
      onAction: () async {
        if (!mounted ||
            !identical(_session.temporary, match.source) ||
            ref.read(selectedVodSourceProvider).value?.id != saved.id) {
          return;
        }
        try {
          await ref.read(selectedVodSourceProvider.notifier).select(saved);
        } catch (_) {
          if (mounted) showAppToast(context, '来源切换失败，请重试');
        }
      },
    );
  }

  Future<void> _refreshBrowse(PagedVideoController browse) async {
    await Future.wait([
      _loadBrowse(browse, refresh: true),
      _discovery.load(forceRefresh: true),
    ]);
    final error = browse.error;
    if (mounted &&
        identical(controller, browse) &&
        _selectedFeed == VideoFeed.updated &&
        browse.items.isNotEmpty &&
        error != null) {
      showAppToast(context, error);
    }
  }

  Widget _body(VodSource source) {
    if (_selectedFeed == VideoFeed.doubanPopular) {
      return HomeDiscoveryBody(
        controller: _discovery,
        gridKey: _filmGridKey,
        sidebarWidth: _reservedSidebarWidth,
        headerSlivers: _homeHeaderSlivers(source),
        scrollController: _scrollMemory.scrollController,
        onTap: (item) => _openDiscovery(item, source),
      );
    }
    if (_selectedFeed == VideoFeed.recommended) {
      return _recommendedBody(source);
    }
    if (_selectedFeed != VideoFeed.updated) return _curatedBody(source);
    final unreadUpdates = ref.watch(unreadFollowUpdatesByGlobalIdProvider);
    final c = controller;
    if (c == null) {
      return _loadingStateView(source);
    }
    if (c.items.isEmpty && (c.loading || _recovery != null)) {
      return _loadingStateView(source);
    }
    if (c.items.isEmpty) {
      return RefreshIndicator(
        edgeOffset: _heroTopInset,
        onRefresh: () => _refreshBrowse(c),
        child: homeStateScrollView(
          headerSlivers: _homeHeaderSlivers(source),
          sidebarWidth: _reservedSidebarWidth,
          controller: _scrollMemory.scrollController,
          state: HomeBrowseUnavailable(
            health: ref.watch(sourceHealthServiceProvider),
            error: c.error,
            note: _recoveryNote,
            onRetry: () => _loadBrowse(c, refresh: true),
            onFind: selectedCategoryId == null
                ? () => _recover(c, HomeRecoveryStep.candidates, manual: true)
                : null,
            onViewAll: () => _selectRoot(null),
            onSelectSource: () => SourceSelectorSheet.show(
              context,
              selectedId: source.id,
              temporaryHome: _session.temporary != null,
            ),
          ),
        ),
      );
    }
    final firstContent = _session.firstContent;
    if (firstContent != null && firstContent.isRunning && _visibleAll) {
      firstContent.stop();
      writeDiagnostic('JIVE_HOME_FIRST_CONTENT', {
        'sourceId': source.id,
        'elapsedMs': firstContent.elapsedMilliseconds,
      });
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (event) {
        // 分类栏内的横向 ListView 也会上报滚动通知，只处理主网格。
        if (event.depth != 0 || event.metrics.axis != Axis.vertical) {
          return false;
        }
        // 滚动超过约一屏后显示"返回顶部"悬浮按钮。
        final showTop = event.metrics.pixels > 600;
        if (showTop != _scrollMemory.showBackToTop.value) {
          _scrollMemory.showBackToTop.value = showTop;
        }
        final towardEnd = switch (event) {
          ScrollUpdateNotification() =>
            (event.scrollDelta ?? 0) > 0 &&
                event.metrics.pixels > event.metrics.minScrollExtent,
          OverscrollNotification() => event.overscroll > 0,
          _ => false,
        };
        if (towardEnd && event.metrics.extentAfter < 400) c.loadMore();
        return false;
      },
      child: RefreshIndicator(
        edgeOffset: _heroTopInset,
        onRefresh: () => _refreshBrowse(c),
        child: VideoGrid(
          videos: c.items,
          gridKey: _filmGridKey,
          onTap: (video) {
            _open(video);
          },
          overlayBuilder: (video) {
            final added = unreadUpdates[video.globalId];
            return added == null
                ? null
                : VideoCardOverlay(badgeLabel: '新增$added集');
          },
          topPadding: 8,
          bottomPadding: MediaQuery.paddingOf(context).bottom + 16,
          controller: _scrollMemory.scrollController,
          physics: AlwaysScrollableScrollPhysics(),
          headerSlivers: _homeHeaderSlivers(source),
          sidebarWidth: _reservedSidebarWidth,
          footer: c.loading
              ? Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : (!c.hasMore
                    ? Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: Text(
                            '没有更多了',
                            style: TextStyle(
                              color: context.appColors.tertiary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      )
                    : null),
        ),
      ),
    );
  }

  Widget _loadingStateView(VodSource source) => homeStateScrollView(
    headerSlivers: _homeHeaderSlivers(source),
    sidebarWidth: _reservedSidebarWidth,
    controller: _scrollMemory.scrollController,
    state: AppLoadingView(),
  );

  Widget _recommendedBody(VodSource source) {
    final c = recommendedController;
    if (c == null) return _loadingStateView(source);
    return HomeRecommendedBody(
      controller: c,
      source: source,
      headerSlivers: _homeHeaderSlivers(source),
      sidebarWidth: _reservedSidebarWidth,
      gridKey: _filmGridKey,
      scrollController: _scrollMemory.scrollController,
      showBackToTop: _scrollMemory.showBackToTop,
      searchingIds: _crossSourceSearchingIds,
      onOpen: _open,
      onRefresh: () => _loadRecommendations(forceRefresh: true),
      onSlotUnavailable: (slot) => _handleRecommendedUnavailable(source, slot),
    );
  }

  Widget _curatedBody(VodSource source) {
    final c = curatedController;
    if (c == null) return _loadingStateView(source);
    return HomeCuratedBody(
      controller: c,
      source: source,
      headerSlivers: _homeHeaderSlivers(source),
      sidebarWidth: _reservedSidebarWidth,
      gridKey: _filmGridKey,
      scrollController: _scrollMemory.scrollController,
      showBackToTop: _scrollMemory.showBackToTop,
      onOpen: _open,
      onRefresh: c.refresh,
      onSlotTap: (slot) => _handleCuratedSlot(source, slot),
    );
  }
}

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/theme.dart';
import '../../shared/app_states.dart';
import '../../data/search_history_store.dart';
import '../../data/library_repository.dart';
import '../../data/video_repository.dart';
import '../../data/vod_source/recent_playback_source.dart';
import '../../data/vod_source/vod_source_preferences.dart';
import '../../data/vod_source/vod_source_registry.dart';
import '../../data/vod_source/vod_source_customization_provider.dart';
import '../../data/vod_source/vod_source_presentation.dart';
import '../../domain/video.dart';
import '../../domain/vod_source.dart';
import '../../domain/vod_source_customization.dart';
import '../../shared/video_grid.dart';
import '../../shared/video_card.dart';
import '../detail/detail_page.dart';
import '../settings/source_management_page.dart';
import './multi_source_search_controller.dart';
import './search_launch_request.dart';
import 'search_group.dart';
import 'search_compact_bar.dart';
import 'search_sources_sheet.dart';
import 'search_mode_preferences.dart';
import '../../data/vod_source/vod_source_health_service.dart';

double _bottomContentPadding(BuildContext context) =>
    (MediaQuery.paddingOf(context).bottom + 16).clamp(96.0, double.infinity);

class SearchPage extends ConsumerStatefulWidget {
  /// 外部传入的焦点节点：搜索页在 IndexedStack 中预建但默认隐藏，
  /// 不能用 autofocus（会在启动时抢焦点弹键盘），由 AppShell 在
  /// 切换到搜索 tab 后延时 requestFocus。
  const SearchPage({super.key, this.focusNode});

  final FocusNode? focusNode;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final input = TextEditingController();
  MultiSourceSearchController? controller;
  String? _globalSourceId;
  ProviderSubscription<AsyncValue<VodSource>>? _globalSourceSub;
  ProviderSubscription<SearchLaunchRequest?>? _searchLaunchSub;
  SearchLaunchRequest? _pendingLaunch;
  int _lastHandledLaunchId = 0;
  bool _reviewCurrentSource = false;
  SearchViewMode? _normalMode;
  SearchViewMode get _mode => _reviewCurrentSource
      ? SearchViewMode.source
      : (_normalMode ?? SearchViewMode.aggregated);
  bool get _hasSubmittedResults {
    final keyword = controller?.state.keyword ?? '';
    return keyword.isNotEmpty && input.text.trim() == keyword;
  }

  bool _toolsCollapsed = false;
  bool? _pendingToolsCollapsed;
  bool _headerChangeScheduled = false;
  double _headerTravel = 0;
  int _headerDirection = 0;
  int? _headerGeneration;
  final _toolsLayoutKey = GlobalKey();
  final _aggregateScroll = ScrollController();
  final _sourceScroll = ScrollController();
  final _sourceTabsScroll = ScrollController();
  final _sourceTabsViewport = GlobalKey();
  final _sourceTabKeys = <String, GlobalKey>{};
  Set<String> _hiddenSourceTabs = {};
  PageStorageBucket _sourceStorage = PageStorageBucket();
  void _resetSearchTools() {
    _pendingToolsCollapsed = false;
    _headerTravel = 0;
    _headerDirection = 0;
    if (_toolsCollapsed && mounted) setState(() => _toolsCollapsed = false);
  }

  void _scheduleSearchTools(bool collapsed) {
    if ((_pendingToolsCollapsed ?? _toolsCollapsed) == collapsed) return;
    _pendingToolsCollapsed = collapsed;
    _headerTravel = 0;
    _headerDirection = 0;
    if (_headerChangeScheduled) return;
    _headerChangeScheduled = true;
    // Scroll notifications arrive after layout; resize on the following frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _headerChangeScheduled = false;
      final value = _pendingToolsCollapsed;
      _pendingToolsCollapsed = null;
      if (mounted && value != null && value != _toolsCollapsed) {
        setState(() => _toolsCollapsed = value);
      }
    });
  }

  bool _trackSearchTools(ScrollNotification event) {
    if (event.depth != 0 ||
        event.metrics.axis != Axis.vertical ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    if (event.metrics.pixels <= 8 && event.metrics.pixels >= 0) {
      _scheduleSearchTools(false);
      _headerTravel = 0;
      _headerDirection = 0;
      return false;
    }
    if (event is ScrollStartNotification && event.dragDetails != null) {
      _headerTravel = 0;
      _headerDirection = 0;
    }
    if (event is! ScrollUpdateNotification ||
        event.dragDetails == null ||
        event.metrics.maxScrollExtent <= 0 ||
        event.metrics.outOfRange) {
      return false;
    }
    final delta = event.scrollDelta ?? 0;
    if (delta == 0) return false;
    final direction = delta > 0 ? 1 : -1;
    if (_headerDirection != direction) {
      _headerDirection = direction;
      _headerTravel = 0;
    }
    _headerTravel += delta.abs();
    if (direction > 0 && event.metrics.pixels > 64 && _headerTravel >= 32) {
      final height = _toolsLayoutKey.currentContext?.size?.height;
      if (height == null) return false;
      final reclaimedHeight = (height - SearchCompactBar.height).clamp(
        0.0,
        double.infinity,
      );
      // Keep short lists from losing all their scroll range as the viewport
      // grows. Measure the real toolbar, including large text/review hints.
      if (!_toolsCollapsed &&
          event.metrics.maxScrollExtent <= reclaimedHeight + 8) {
        return false;
      }
      _scheduleSearchTools(true);
    } else if (direction < 0 && _headerTravel >= 24) {
      _scheduleSearchTools(false);
    }
    return false;
  }

  Future<void> _changeMode(SearchViewMode mode) async {
    _resetSearchTools();
    setState(() {
      _reviewCurrentSource = false;
      _normalMode = mode;
    });
    controller?.setSourceView(mode == SearchViewMode.source);
    final saved = await ref.read(searchModePreferencesProvider).save(mode);
    if (!saved && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('显示方式未保存，将仅用于本次搜索')));
    }
  }

  @override
  void initState() {
    super.initState();
    ref.read(searchModePreferencesProvider).load().then((mode) {
      if (mounted && _normalMode == null) setState(() => _normalMode = mode);
    });
    // 在 listener 中同步全局切源，避免在 build 期间 notifyListeners
    // 触发 "setState() called during build"。
    _globalSourceSub = ref.listenManual(selectedVodSourceProvider, (
      previous,
      next,
    ) {
      final source = next.maybeWhen(data: (s) => s, orElse: () => null);
      if (source == null) return;
      _onGlobalSourceChanged(source);
    });
    ref.listenManual(vodSourceRegistryProvider, (previous, next) {
      final registry = next.asData?.value;
      if (registry == null || identical(previous?.value, registry)) return;
      controller?.replaceSources(_orderedSearchSources(registry));
    });
    _searchLaunchSub = ref.listenManual(searchLaunchRequestProvider, (
      _,
      request,
    ) {
      if (request == null || request.id <= _lastHandledLaunchId) return;
      _pendingLaunch = request;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _applyPendingLaunch();
      });
    });
  }

  @override
  void dispose() {
    _globalSourceSub?.close();
    _searchLaunchSub?.close();
    _aggregateScroll.dispose();
    _sourceScroll.dispose();
    _sourceTabsScroll.dispose();
    input.dispose();
    controller?.dispose();
    super.dispose();
  }

  void _ensureController() {
    if (controller != null) return;
    final registry = ref
        .read(vodSourceRegistryProvider)
        .maybeWhen(data: (r) => r, orElse: () => null);
    if (registry == null) return;
    final globalSource = ref
        .read(selectedVodSourceProvider)
        .maybeWhen(data: (s) => s, orElse: () => null);
    if (globalSource == null) return;
    controller = MultiSourceSearchController(
      repository: ref.read(videoRepositoryProvider),
      globalSource: globalSource,
      allSources: _orderedSearchSources(registry),
      sourceOrder: () => _orderedSearchSources(
        ref.read(vodSourceRegistryProvider).value ?? registry,
      ),
      health: ref.read(sourceHealthServiceProvider),
    )..addListener(_onChanged);
  }

  List<VodSource> _orderedSearchSources(VodSourceRegistry registry) =>
      presentVodSources(
        registry.searchableSources,
        ref.read(vodSourceCustomizationsProvider).value ??
            VodSourceCustomizations(),
      ).map((item) => item.source).toList();

  void _onGlobalSourceChanged(VodSource source) {
    if (_globalSourceId == source.id) return;
    _globalSourceId = source.id;
    final current = controller;
    if (current == null) return;
    final oldId = current.globalSource.id;
    current.onGlobalSourceChanged(source);
    final prior = ref.read(vodSourceRegistryProvider).value?.findById(oldId);
    if (prior?.enabled == true) current.resetToGlobalSource();
  }

  void _onChanged() {
    final state = controller?.state;
    final generation = state?.generation;
    final hidden = {
      if (state != null)
        for (final entry in state.sources.entries)
          if (entry.value.hideTab) entry.key,
    };
    if (_headerGeneration != generation) {
      _headerGeneration = generation;
      _sourceStorage = PageStorageBucket();
      _resetSearchTools();
    } else if (!setEquals(_hiddenSourceTabs, hidden)) {
      _preserveSourceTabsScroll();
    }
    _hiddenSourceTabs = hidden;
    if (mounted) {
      ref
          .read(searchHealthKeywordProvider.notifier)
          .update(controller?.state.keyword ?? '');
    }
    if (mounted) setState(() {});
  }

  void _preserveSourceTabsScroll() {
    final viewport = _sourceTabsViewport.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return;
    final direction = Directionality.of(context);
    final leadingEdge = direction == TextDirection.ltr
        ? 0.0
        : viewport.size.width;
    double? leftOf(GlobalKey key) {
      final tab = key.currentContext?.findRenderObject();
      if (tab is! RenderBox || !tab.hasSize) return null;
      return tab.localToGlobal(Offset.zero, ancestor: viewport).dx;
    }

    final visibleOffsets = <String, double>{};
    for (final entry in _sourceTabKeys.entries) {
      final tab = entry.value.currentContext?.findRenderObject();
      final left = leftOf(entry.value);
      if (tab is RenderBox &&
          left != null &&
          left < viewport.size.width &&
          left + tab.size.width > 0) {
        visibleOffsets[entry.key] = left;
      }
    }
    if (visibleOffsets.isEmpty) return;
    final candidates = visibleOffsets.keys.toList()
      ..sort(
        (a, b) => (visibleOffsets[a]! - leadingEdge).abs().compareTo(
          (visibleOffsets[b]! - leadingEdge).abs(),
        ),
      );
    final generation = _headerGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _headerGeneration != generation ||
          !_sourceTabsScroll.hasClients ||
          _sourceTabsViewport.currentContext?.findRenderObject() != viewport) {
        return;
      }
      final position = _sourceTabsScroll.position;
      if (position.isScrollingNotifier.value) return;
      for (final id in candidates) {
        if (_hiddenSourceTabs.contains(id)) continue;
        final left = leftOf(_sourceTabKeys[id]!);
        if (left == null) continue;
        final delta =
            (left - visibleOffsets[id]!) *
            (direction == TextDirection.ltr ? 1 : -1);
        final offset = (position.pixels + delta).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((offset - position.pixels).abs() > .5) position.jumpTo(offset);
        break;
      }
    });
  }

  void _onInputChanged(String value) {
    _resetSearchTools();
    if (value.trim().isEmpty) {
      _reviewCurrentSource = false;
      final current = controller;
      if (current != null && current.state.keyword.isNotEmpty) current.clear();
    }
    setState(() {});
  }

  void _submit(String value) {
    final trimmed = value.trim();
    final current = controller;
    if (trimmed.isEmpty || current == null) return;
    FocusScope.of(context).unfocus();
    _resetSearchTools();
    _reviewCurrentSource = false;
    unawaited(ref.read(searchHistoryProvider.notifier).add(trimmed));
    unawaited(
      current.search(
        trimmed,
        sourceView: _mode == SearchViewMode.source,
        recentSourceId: ref.read(recentPlaybackSourceProvider).value,
      ),
    );
  }

  void _clear() {
    input.clear();
    _onInputChanged('');
  }

  void _applyHistoryKeyword(String keyword) {
    input
      ..text = keyword
      ..selection = TextSelection.collapsed(offset: keyword.length);
    _submit(keyword);
  }

  void _applyPendingLaunch() {
    final request = _pendingLaunch;
    if (request == null || request.id <= _lastHandledLaunchId) return;
    final review = request.mode == SearchLaunchMode.reviewCurrentSource;
    final recent = ref.read(recentPlaybackSourceProvider);
    if (!review && (_normalMode == null || recent.isLoading)) return;
    _ensureController();
    final current = controller;
    if (current == null) return;
    _pendingLaunch = null;
    _lastHandledLaunchId = request.id;
    input
      ..text = request.keyword
      ..selection = TextSelection.collapsed(offset: request.keyword.length);
    _resetSearchTools();
    setState(() => _reviewCurrentSource = review);
    unawaited(ref.read(searchHistoryProvider.notifier).add(request.keyword));
    unawaited(
      current.searchFromSource(
        request.keyword,
        sourceId: request.sourceId,
        currentSourceOnly: review,
        sourceView: _mode == SearchViewMode.source,
        recentSourceId: recent.value,
      ),
    );
  }

  void _open(Video video) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => VideoDetailPage(video: video)));
  }

  @override
  Widget build(BuildContext context) {
    final sourceState = ref.watch(selectedVodSourceProvider);
    final recent = ref.watch(recentPlaybackSourceProvider);
    return SafeArea(
      // bottom: false：让结果网格延伸到底部毛玻璃导航栏下方透出。
      bottom: false,
      child: sourceState.when(
        loading: () => AppLoadingView(label: '正在加载来源…'),
        error: (error, _) => AppErrorView(
          message: '$error',
          onRetry: () => ref.invalidate(selectedVodSourceProvider),
        ),
        data: (source) {
          // 初始值同步：后续全局切源由 initState 中的 listener 处理。
          _globalSourceId ??= source.id;
          _ensureController();
          if (controller == null) return AppLoadingView();
          if (controller!.allSources.isEmpty) {
            return AppEmptyView(
              message: '当前开启的来源均不支持搜索',
              actionLabel: '管理来源',
              onAction: () => SourceManagementPage.show(context),
            );
          }
          if (_pendingLaunch != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _applyPendingLaunch();
            });
          }
          if (_normalMode == null ||
              (recent.isLoading && !_reviewCurrentSource)) {
            return AppLoadingView(label: '正在加载搜索设置…');
          }
          return PageStorage(bucket: _sourceStorage, child: _buildContent());
        },
      ),
    );
  }

  Widget _buildContent() => Padding(
    padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: input,
          focusNode: widget.focusNode,
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          onChanged: _onInputChanged,
          onSubmitted: _submit,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: '搜索视频',
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (input.text.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: '清空',
                    onPressed: _clear,
                  ),
                IconButton(
                  icon: const Icon(Icons.search),
                  tooltip: '提交搜索',
                  onPressed: input.text.trim().isEmpty
                      ? null
                      : () => _submit(input.text),
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: 8),
        _searchTools(),
        SizedBox(height: 4),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: _trackSearchTools,
            child: _body(),
          ),
        ),
      ],
    ),
  );

  Widget _searchTools() => AnimatedSize(
    key: _toolsLayoutKey,
    duration: const Duration(milliseconds: 200),
    alignment: Alignment.topCenter,
    curve: Curves.easeOutCubic,
    child: AnimatedSwitcher(
      duration: const Duration(milliseconds: 200),
      // Only the current toolbar participates in layout and hit testing.
      layoutBuilder: (current, previous) => current ?? const SizedBox.shrink(),
      child: _toolsCollapsed && _hasSubmittedResults
          ? _compactSearchTools()
          : Column(
              key: const ValueKey('search-expanded-header'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedButton<SearchViewMode>(
                  showSelectedIcon: false,
                  style: ButtonStyle(
                    textStyle: WidgetStateProperty.resolveWith(
                      (states) => TextStyle(
                        fontSize: 14,
                        fontWeight: states.contains(WidgetState.selected)
                            ? FontWeight.w700
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                  segments: const [
                    ButtonSegment(
                      value: SearchViewMode.aggregated,
                      label: Text('综合'),
                    ),
                    ButtonSegment(
                      value: SearchViewMode.source,
                      label: Text('按来源'),
                    ),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (value) => _changeMode(value.single),
                ),
                if (_hasSubmittedResults)
                  if (_mode == SearchViewMode.source)
                    _sourceLabelBar()
                  else
                    _aggregateProgress(),
                if (_hasSubmittedResults && _reviewCurrentSource)
                  Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text(
                      '当前仅展示所选来源的原始标题搜索结果，可手动切换或查找更多来源。',
                      style: TextStyle(
                        color: context.appColors.secondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
            ),
    ),
  );

  Widget _compactSearchTools() {
    final current = controller!;
    final state = current.state;
    final settings =
        ref.watch(vodSourceCustomizationsProvider).value ??
        VodSourceCustomizations();
    final source = ref
        .watch(vodSourceRegistryProvider)
        .value
        ?.findById(state.activeSourceId);
    final aggregated = _mode == SearchViewMode.aggregated;
    final title = aggregated
        ? '综合'
        : source == null
        ? state.activeSourceId
        : vodSourceDisplayName(source, settings);
    final states = aggregated
        ? state.sources.values
        : [if (state.sources[state.activeSourceId] case final active?) active];
    final queried = state.sources.values
        .where((s) => s.queried && !s.loading)
        .length;
    final summary = aggregated
        ? '$title · ${current.groups.length} 部 · $queried 源'
        : '$title · ${state.sources[state.activeSourceId]?.items.length ?? 0} 条';
    return SearchCompactBar(
      key: const ValueKey('search-compact-header'),
      title: title,
      summary: summary,
      horizontalInset: aggregated ? 4 : 16,
      loading: states.any((s) => s.pending),
      problemButton: _searchProblemsButton(),
      onExpand: _resetSearchTools,
      onSources: _showMoreSources,
    );
  }

  Widget _sourceLabelBar() {
    final current = controller!;
    final state = current.state;
    final settings =
        ref.watch(vodSourceCustomizationsProvider).value ??
        VodSourceCustomizations();
    final registry = ref
        .read(vodSourceRegistryProvider)
        .maybeWhen(data: (r) => r, orElse: () => null);
    if (registry == null) return SizedBox.shrink();
    String nameFor(String id) {
      final source = registry.findById(id);
      return source == null ? id : vodSourceDisplayName(source, settings);
    }

    final activeId = state.activeSourceId;
    final range = current.sourceRangeIds;
    final fixedTabs = range.isNotEmpty;
    final ids = fixedTabs
        ? current.sourceTabIds
        : {
            activeId,
            for (final item in presentVodSources(
              registry.searchableSources,
              settings,
            ))
              if (item.pinned || state.sources[item.source.id]?.queried == true)
                item.source.id,
          };
    final labels = [
      for (final id in ids)
        if (state.sources[id]?.hideTab != true)
          _sourceChip(
            id: id,
            name: id == state.recentSourceId
                ? '${nameFor(id)} · 上次观看'
                : nameFor(id),
            pinned: settings.isPinned(id),
            state: state.sources[id],
            isActive: id == activeId,
            onTap: () {
              if (id == activeId) return;
              setState(() => _reviewCurrentSource = false);
              unawaited(current.switchSource(id));
            },
          ),
      Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ActionChip(
          label: const Text('更多 ▾'),
          onPressed: _showMoreSources,
        ),
      ),
    ];

    return SizedBox(
      key: const ValueKey('search-source-tabs'),
      height: 40,
      child: KeyedSubtree(
        key: _sourceTabsViewport,
        child: SingleChildScrollView(
          key: PageStorageKey('search-source-tabs:${state.generation}'),
          controller: _sourceTabsScroll,
          scrollDirection: Axis.horizontal,
          child: Row(children: labels),
        ),
      ),
    );
  }

  Widget _sourceChip({
    required String id,
    required String name,
    required bool pinned,
    required SourceSearchState? state,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    final count = formatSourceCount(state);
    final isEmpty = count == '0';
    final hasError = state?.error != null;
    final status = switch (state) {
      SourceSearchState(queued: true) => '排队中',
      SourceSearchState(loading: true, items: []) => '搜索中',
      SourceSearchState(error: final String _) => '失败',
      SourceSearchState(queried: true) when isEmpty => '0 条',
      SourceSearchState(queried: true) => count,
      _ => '未搜索',
    };
    final color = hasError
        ? context.appColors.error
        : isEmpty
        ? context.appColors.tertiary
        : context.appColors.secondary;
    return Padding(
      key: _sourceTabKeys.putIfAbsent(id, GlobalKey.new),
      padding: const EdgeInsets.only(right: 6),
      child: FilterChip(
        showCheckmark: false,
        avatarBoxConstraints: pinned
            ? const BoxConstraints.tightFor(width: 14, height: 14)
            : null,
        labelPadding: pinned
            ? const EdgeInsetsDirectional.only(start: 4, end: 8)
            : null,
        avatar: pinned
            ? Icon(
                Icons.push_pin,
                size: 14,
                color: isActive
                    ? context.appColors.onAccent
                    : context.appColors.accentForeground,
                semanticLabel: '已置顶',
              )
            : null,
        label: Text(
          '$name $status',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            color: isActive ? context.appColors.onAccent : color,
          ),
        ),
        selected: isActive,
        onSelected: (_) => onTap(),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  void _showMoreSources({bool showProblems = false}) {
    final current = controller;
    if (current == null) return;
    final registry = ref
        .read(vodSourceRegistryProvider)
        .maybeWhen(data: (r) => r, orElse: () => null);
    if (registry == null) return;
    showModalBottomSheet<void>(
      context: context,
      // 宽屏（电视/平板横屏）下收敛宽度居中。
      isScrollControlled: true,
      constraints: BoxConstraints(maxWidth: 600),
      builder: (sheetContext) => AnimatedBuilder(
        animation: current,
        builder: (_, _) {
          final state = current.state;
          return SearchSourcesSheet(
            key: ValueKey(state.generation),
            initialFilter: showProblems
                ? SearchSourcesFilter.problems
                : SearchSourcesFilter.all,
            deferred: current.deferred,
            sources: current.allSources,
            states: state.sources,
            activeSourceId:
                _mode == SearchViewMode.aggregated ||
                    state.sources[state.activeSourceId]?.hideTab == true
                ? ''
                : state.activeSourceId,
            onSearchSelected: (ids) => _submitSelectedSources(
              current,
              sheetContext,
              state.generation,
              ids,
            ),
            onViewResults: (sourceId) {
              Navigator.pop(sheetContext);
              unawaited(_changeMode(SearchViewMode.source));
              unawaited(current.switchSource(sourceId));
            },
            onRetry: _mode == SearchViewMode.source
                ? (id) => unawaited(current.retrySource(id))
                : null,
          );
        },
      ),
    );
  }

  Future<bool> _submitSelectedSources(
    MultiSourceSearchController current,
    BuildContext sheetContext,
    int generation,
    Set<String> ids,
  ) async {
    if (!mounted ||
        !sheetContext.mounted ||
        current.state.generation != generation) {
      return false;
    }
    final selected = current.selectableSourceIds(ids);
    final count = selected.length;
    if (count == 0) return false;
    if (count > 6) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('搜索所选来源'),
          content: Text('将向所选 $count 个来源发起请求，可能产生额外流量。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('继续'),
            ),
          ],
        ),
      );
      if (ok != true) return false;
    }
    if (!mounted ||
        !sheetContext.mounted ||
        current.state.generation != generation) {
      return false;
    }
    final pending = current.selectableSourceIds(selected);
    if (pending.isEmpty) return false;
    Navigator.pop(sheetContext);
    unawaited(_changeMode(SearchViewMode.aggregated));
    unawaited(current.searchSelectedSources(pending));
    return true;
  }

  Widget _aggregateProgress() {
    final current = controller!;
    final states = current.state.sources.values;
    final queried = states.where((s) => s.queried && !s.loading).length;
    final loading = states.where((s) => s.pending).length;
    final problemButton = _searchProblemsButton();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Expanded(
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: Text('已查 $queried 个来源')),
                    if (problemButton != null) problemButton,
                  ],
                ),
                if (loading > 0)
                  Text.rich(
                    TextSpan(
                      children: [
                        const WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: Padding(
                            padding: EdgeInsets.only(right: 6),
                            child: SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        ),
                        TextSpan(text: '$loading 个查询中'),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _showMoreSources,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 44),
              backgroundColor: context.appColors.accent.withValues(alpha: .12),
              foregroundColor: context.appColors.accentForeground,
              side: BorderSide(color: context.appColors.accentForeground),
            ),
            icon: const Icon(Icons.expand_more),
            label: const Text('搜索来源'),
          ),
        ],
      ),
    );
  }

  Widget? _searchProblemsButton() {
    final current = controller!;
    final states = current.state.sources.values;
    final failed = states.where((s) => s.error != null && !s.loading).length;
    final deferred = current.deferred.where((id) {
      final state = current.state.sources[id];
      return state?.pending != true && state?.error == null;
    }).length;
    final problemSummary = [
      if (failed > 0) '$failed 个搜索失败',
      if (deferred > 0) '$deferred 个已暂缓',
    ].join('，');
    if (problemSummary.isEmpty) return null;
    return IconButton(
      key: const ValueKey('search-source-problems'),
      tooltip: '$problemSummary，点击查看',
      onPressed: () => _showMoreSources(showProblems: true),
      color: context.appColors.accentForeground,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      icon: const Icon(Icons.info_outline, size: 20),
    );
  }

  Widget _retryFooter() {
    final current = controller!;
    final ids = {
      ...current.state.sources.entries
          .where((e) => e.value.error != null)
          .map((e) => e.key),
      ...current.deferred,
    };
    if (_mode == SearchViewMode.source) {
      ids.removeWhere((id) => id != current.state.activeSourceId);
    }
    final registry = ref.watch(vodSourceRegistryProvider).value;
    final settings =
        ref.watch(vodSourceCustomizationsProvider).value ??
        VodSourceCustomizations();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final id in ids)
          TextButton(
            onPressed: () => current.retrySource(id),
            child: Text(
              '${registry?.findById(id) == null ? id : vodSourceDisplayName(registry!.findById(id)!, settings)}：重试本页',
            ),
          ),
        if (current.paginationNotice != null) Text(current.paginationNotice!),
      ],
    );
  }

  Future<void> _refreshAggregate() async {
    _resetSearchTools();
    if (_aggregateScroll.hasClients) _aggregateScroll.jumpTo(0);
    await controller!.refreshAggregated();
  }

  Widget _aggregatedBody() {
    final current = controller!;
    final groups = current.groups;
    final states = current.state.sources.values;
    final loading = states.any((s) => s.pending);
    final incomplete =
        states.any((s) => s.error != null) || current.deferred.isNotEmpty;
    final allFailed = states.isNotEmpty && states.every((s) => s.error != null);
    final settings =
        ref.watch(vodSourceCustomizationsProvider).value ??
        VodSourceCustomizations();
    final registry = ref.watch(vodSourceRegistryProvider).value;
    final updates = ref.watch(unreadFollowUpdatesByGlobalIdProvider);
    final favorites = ref.watch(favoriteControllerProvider).value ?? [];
    return NotificationListener<ScrollNotification>(
      onNotification: (event) {
        if (event is ScrollUpdateNotification &&
            event.metrics.extentAfter < 400 &&
            TickerMode.valuesOf(context).enabled &&
            ModalRoute.of(context)?.isCurrent == true) {
          current.loadMoreAggregated();
        }
        return false;
      },
      child: RefreshIndicator(
        onRefresh: _refreshAggregate,
        child: ListView(
          key: const PageStorageKey('aggregated-search'),
          controller: _aggregateScroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(bottom: _bottomContentPadding(context)),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text('已展示 ${groups.length} 部影片'),
            ),
            if (groups.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Text(
                  loading
                      ? '正在搜索…'
                      : allFailed
                      ? '搜索失败，请重试'
                      : incomplete
                      ? '当前未找到，部分来源未完成'
                      : '未找到相关影片，试试其他关键词',
                ),
              ),
            for (final group in groups)
              Builder(
                builder: (context) {
                  final video = group.displayMember;
                  final source = registry?.findById(video.sourceId);
                  final name = source == null
                      ? video.sourceId
                      : vodSourceDisplayName(source, settings);
                  final sourceNames = group.members
                      .map((member) => member.sourceId)
                      .toSet()
                      .map((id) {
                        final source = registry?.findById(id);
                        return source == null
                            ? id
                            : vodSourceDisplayName(source, settings);
                      })
                      .join('、');
                  final followed = group.members.any(
                    (v) => updates.containsKey(v.globalId),
                  );
                  final saved = group.members.any(
                    (v) => favorites.any((f) => f.video.globalId == v.globalId),
                  );
                  return Card(
                    key: ValueKey(group.groupId),
                    child: ListTile(
                      minVerticalPadding: 12,
                      leading: SizedBox(
                        width: 56,
                        height: 76,
                        child: video.posterUrl.isEmpty
                            ? const Icon(Icons.movie_outlined)
                            : Image.network(
                                video.posterUrl,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) =>
                                    const Icon(Icons.movie_outlined),
                              ),
                      ),
                      title: Text(video.title),
                      subtitle: Text(
                        [
                          '${video.year} · ${video.category}',
                          '已找到 ${group.sourceCount} 个来源：$sourceNames${group.members.length > group.sourceCount ? ' · 共 ${group.members.length} 个版本' : ''}',
                          if (video.remarks.isNotEmpty)
                            '$name：${video.remarks}',
                          if (followed)
                            group.members.length > 1 ? '有追更更新' : '有新增剧集',
                          if (saved)
                            group.members.length > 1 ? '部分版本已收藏' : '已收藏',
                        ].join('\n'),
                      ),
                      isThreeLine: true,
                      onTap: () => group.members.length == 1
                          ? _openAvailable(video)
                          : _showVersions(group),
                    ),
                  );
                },
              ),
            if (loading)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: CircularProgressIndicator()),
              ),
            _retryFooter(),
            if (allFailed)
              TextButton(
                onPressed: _refreshAggregate,
                child: const Text('重试当前范围'),
              ),
          ],
        ),
      ),
    );
  }

  void _openAvailable(Video video) {
    final source = ref
        .read(vodSourceRegistryProvider)
        .value
        ?.findById(video.sourceId);
    if (source != null && source.enabled && source.search) _open(video);
  }

  void _showVersions(SearchGroup group) {
    final current = controller!;
    final generation = current.state.generation;
    final recentSourceId = current.state.recentSourceId;
    final settings =
        ref.read(vodSourceCustomizationsProvider).value ??
        VodSourceCustomizations();
    final order = presentVodSources(
      ref.read(vodSourceRegistryProvider).value?.searchableSources ?? [],
      settings,
    ).map((s) => s.source.id).toList();
    if (recentSourceId != null && order.remove(recentSourceId)) {
      order.insert(0, recentSourceId);
    }
    final members = group.members.toList()
      ..sort((a, b) {
        final compare = order
            .indexOf(a.sourceId)
            .compareTo(order.indexOf(b.sourceId));
        return compare != 0 ? compare : a.globalId.compareTo(b.globalId);
      });
    var closing = false;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (sheetContext) => Consumer(
        builder: (context, ref, _) {
          final registry = ref.watch(vodSourceRegistryProvider).value;
          final settings =
              ref.watch(vodSourceCustomizationsProvider).value ??
              VodSourceCustomizations();
          return AnimatedBuilder(
            animation: current,
            builder: (context, _) {
              final known = members.map((video) => video.globalId).toSet();
              final added = group.members
                  .where((video) => known.add(video.globalId))
                  .toList();
              final recentCount = members
                  .takeWhile((video) => video.sourceId == recentSourceId)
                  .length;
              members.insertAll(
                recentCount,
                added.where((video) => video.sourceId == recentSourceId),
              );
              members.addAll(
                added.where((video) => video.sourceId != recentSourceId),
              );
              if (generation != current.state.generation && !closing) {
                closing = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (sheetContext.mounted) {
                    final route = ModalRoute.of(sheetContext);
                    if (route != null) {
                      Navigator.of(sheetContext).removeRoute(route);
                    }
                  }
                });
              }
              return SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * .8,
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      ListTile(
                        title: const Text('选择来源 / 版本'),
                        trailing: IconButton(
                          tooltip: '关闭',
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(sheetContext),
                        ),
                      ),
                      for (final video in members)
                        Builder(
                          builder: (context) {
                            final source = registry?.findById(video.sourceId);
                            final available =
                                source?.enabled == true &&
                                source?.search == true;
                            final selected =
                                video.globalId == group.displayMemberId;
                            return ListTile(
                              key: ValueKey(video.globalId),
                              selected: selected,
                              selectedColor: context.appColors.text,
                              selectedTileColor: context.appColors.accent
                                  .withValues(alpha: .08),
                              enabled: available,
                              titleTextStyle: TextStyle(
                                fontSize: 16,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: available
                                    ? context.appColors.text
                                    : context.appColors.tertiary,
                              ),
                              subtitleTextStyle: TextStyle(
                                fontSize: 14,
                                height: 1.45,
                                color: available
                                    ? context.appColors.secondary
                                    : context.appColors.tertiary,
                              ),
                              title: Text(
                                source == null
                                    ? '${video.sourceId}（不可用）'
                                    : vodSourceDisplayName(source, settings),
                              ),
                              subtitle: Text(
                                '${video.title} · ${video.year} · ${video.category}\n${video.remarks}',
                              ),
                              onTap: available
                                  ? () {
                                      Navigator.pop(sheetContext);
                                      _openAvailable(video);
                                    }
                                  : null,
                            );
                          },
                        ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _body() {
    final unreadUpdates = ref.watch(unreadFollowUpdatesByGlobalIdProvider);
    final current = controller!;
    final state = current.state;
    if (!_hasSubmittedResults) {
      return _SearchIdleView(
        onSelect: _applyHistoryKeyword,
        hasDraft: input.text.trim().isNotEmpty,
      );
    }
    if (_mode == SearchViewMode.aggregated) return _aggregatedBody();
    final tabIds = current.sourceTabIds;
    if (tabIds.isNotEmpty &&
        tabIds.every((id) => state.sources[id]?.hideTab == true)) {
      if (state.sources.values.any((source) => source.pending)) {
        return const AppLoadingView(label: '正在重试…');
      }
      return AppErrorView(
        message: '本次搜索未完成',
        retryLabel: '重试失败来源',
        onRetry: current.retryFailedSources,
      );
    }
    final activeState = state.sources[state.activeSourceId];
    if (activeState == null ||
        (activeState.items.isEmpty && activeState.pending)) {
      return AppLoadingView(
        label: activeState?.queued == true ? '等待搜索…' : '正在搜索…',
      );
    }
    if (activeState.items.isEmpty && activeState.error != null) {
      return AppErrorView(
        message: activeState.error!,
        onRetry: controller!.refresh,
      );
    }
    if (activeState.items.isEmpty) {
      final range = current.sourceRangeIds;
      final allEmpty =
          range.isNotEmpty &&
          range.every((id) {
            final source = state.sources[id];
            return source?.queried == true &&
                source?.pending == false &&
                source?.error == null &&
                source?.items.isEmpty == true;
          });
      return AppEmptyView(
        icon: Icons.search_off,
        message: activeState.limitReached
            ? '暴风资源前 3 页未找到匹配'
            : allEmpty
            ? '${range.length} 个来源均未找到结果'
            : '该来源未找到结果',
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (event) {
        if (event is ScrollUpdateNotification &&
            event.metrics.extentAfter < 400 &&
            TickerMode.valuesOf(context).enabled &&
            ModalRoute.of(context)?.isCurrent == true) {
          controller!.loadMore();
        }
        return false;
      },
      child: RefreshIndicator(
        onRefresh: controller!.refresh,
        child: VideoGrid(
          key: PageStorageKey(
            'source-search:${state.generation}:${state.activeSourceId}',
          ),
          controller: _sourceScroll,
          footer: Column(
            children: [
              if (activeState.limitReached) const Text('已搜索暴风资源前 3 页（最多 30 条）'),
              if (activeState.limitedSearch &&
                  activeState.hasMore &&
                  !activeState.pending &&
                  activeState.error == null)
                TextButton(
                  onPressed: current.loadMore,
                  child: const Text('继续查找'),
                ),
              _retryFooter(),
            ],
          ),
          videos: activeState.items,
          onTap: _open,
          overlayBuilder: (video) {
            final added = unreadUpdates[video.globalId];
            return added == null
                ? null
                : VideoCardOverlay(badgeLabel: '新增$added集');
          },
          bottomPadding:
              _bottomContentPadding(context) + (activeState.loading ? 72 : 0),
        ),
      ),
    );
  }
}

class _SearchIdleView extends ConsumerWidget {
  const _SearchIdleView({required this.onSelect, required this.hasDraft});

  final ValueChanged<String> onSelect;
  final bool hasDraft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(searchHistoryProvider).value ?? <String>[];
    if (history.isEmpty) {
      return AppEmptyView(
        icon: Icons.search,
        message: hasDraft ? '点击搜索或按键盘上的搜索键' : '输入片名开始搜索',
      );
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(0, 8, 0, _bottomContentPadding(context)),
      children: [
        Row(
          children: [
            Text(
              '最近搜索',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            Spacer(),
            TextButton(
              onPressed: () => ref.read(searchHistoryProvider.notifier).clear(),
              child: Text('清空'),
            ),
          ],
        ),
        SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final keyword in history)
              InputChip(
                key: ValueKey('search-history-$keyword'),
                label: Text(keyword),
                onPressed: () => onSelect(keyword),
                onDeleted: () =>
                    ref.read(searchHistoryProvider.notifier).remove(keyword),
                deleteIcon: Icon(Icons.close, size: 16),
              ),
          ],
        ),
      ],
    );
  }
}

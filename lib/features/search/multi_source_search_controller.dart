import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../domain/vod_settings.dart';
import '../../data/video_repository.dart';
import '../../domain/video.dart';
import '../../domain/vod_source.dart';
import '../../data/vod_source/vod_source_health_service.dart';
import 'search_group.dart';

class SourceSearchState {
  const SourceSearchState({
    this.items = const [],
    this.nextPage = 1,
    this.total,
    this.hasMore = true,
    this.loading = false,
    this.queued = false,
    this.queried = false,
    this.error,
    this.limitedSearch = false,
    this.limitReached = false,
  });

  final List<Video> items;
  final int nextPage;
  final int? total;
  final bool hasMore;
  final bool loading;
  final bool queued;
  bool get pending => queued || loading;
  final bool queried;
  final String? error;
  final bool limitedSearch;
  final bool limitReached;
  bool get hideTab => error != null && items.isEmpty;

  SourceSearchState copyWith({
    List<Video>? items,
    int? nextPage,
    int? total,
    bool? hasMore,
    bool? loading,
    bool? queued,
    bool? queried,
    String? error,
    bool clearError = false,
  }) => SourceSearchState(
    items: items ?? this.items,
    nextPage: nextPage ?? this.nextPage,
    total: total ?? this.total,
    hasMore: hasMore ?? this.hasMore,
    loading: loading ?? this.loading,
    queued: queued ?? this.queued,
    queried: queried ?? this.queried,
    error: clearError ? null : (error ?? this.error),
    limitedSearch: limitedSearch,
    limitReached: limitReached,
  );
}

class SearchSessionState {
  const SearchSessionState({
    this.keyword = '',
    this.activeSourceId = '',
    this.recentSourceId,
    this.sources = const {},
    this.generation = 0,
  });

  final String keyword;
  final String activeSourceId;
  final String? recentSourceId;
  final Map<String, SourceSearchState> sources;
  final int generation;

  SearchSessionState copyWith({
    String? keyword,
    String? activeSourceId,
    Map<String, SourceSearchState>? sources,
    int? generation,
  }) => SearchSessionState(
    keyword: keyword ?? this.keyword,
    activeSourceId: activeSourceId ?? this.activeSourceId,
    recentSourceId: recentSourceId,
    sources: sources ?? this.sources,
    generation: generation ?? this.generation,
  );
}

/// Completed results are retained; only missing/failed/deferred work is selectable.
bool canSupplementSearchSource(
  SourceSearchState? state, {
  required bool deferred,
}) =>
    state?.pending != true &&
    (state?.queried != true || state?.error != null || deferred);

/// 数量降级展示：接口提供准确 total 时显示数字；只能从分页推断还有更多时
/// 显示 N+；无 total 且分页也无法推断时显示“有结果”，不得用第一页条数冒充总数。
String formatSourceCount(SourceSearchState? state) {
  if (state == null || !state.queried) return '';
  if (state.limitedSearch && state.items.isNotEmpty) {
    return '${state.items.length} 条';
  }
  if (state.error != null) return '!';
  if (state.total != null) return '${state.total}';
  if (state.items.isEmpty) return '0';
  if (state.hasMore) return '${state.items.length}+';
  return '有结果';
}

class _CacheEntry {
  _CacheEntry(this.page, this.fetchedAt);
  final VideoPage page;
  final DateTime fetchedAt;
  bool get expired =>
      DateTime.now().difference(fetchedAt) > const Duration(minutes: 7);
}

class MultiSourceSearchController extends ChangeNotifier {
  static const _limitedPageSize = 10;
  static const _limitedPageLimit = 3;
  static final _titleWhitespace = RegExp(r'\s+');

  MultiSourceSearchController({
    required this.repository,
    required this.globalSource,
    required this.allSources,
    this.sourceOrder,
    this.health,
    @visibleForTesting Duration? requestTimeout,
  }) : _requestTimeout = requestTimeout ?? const Duration(seconds: 8),
       _state = SearchSessionState(activeSourceId: globalSource.id);
  final VideoRepository repository;
  VodSource globalSource;
  List<VodSource> allSources;
  final List<VodSource> Function()? sourceOrder;
  final SourceHealthService? health;
  final Duration _requestTimeout;
  SearchSessionState _state;
  SearchSessionState get state => _state;
  final SearchGroupIndex _groups = SearchGroupIndex();
  List<SearchGroup> get groups => _groups.groups;
  final _cache = <(String, String, String, int), _CacheEntry>{};
  final Map<String, int> _seq = {};
  final Set<Completer<void>> _slots = {};
  Completer<void> _abort = Completer<void>();
  int _searchGeneration = 0;
  bool _disposed = false, _paging = false;
  String _anchor = '';
  List<VodSource> _initialSources = [];
  bool _sourceViewRequested = false;
  bool _currentSourceOnly = false;
  List<String> get sourceRangeIds => _currentSourceOnly
      ? const []
      : _initialSources.map((source) => source.id).toList();
  Set<String> get sourceTabIds => {
    ...sourceRangeIds,
    ..._state.sources.keys,
    if (_state.activeSourceId.isNotEmpty) _state.activeSourceId,
  };
  final Set<String> deferred = {};
  String? paginationNotice;
  List<VodSource> get _searchable =>
      allSources.where((s) => s.enabled && s.search).toList();
  bool _allowed(VodSource s) =>
      health?.canAutoRequest(s, SourceCapability.search) ?? true;
  List<VodSource> _limitAutomaticTrials(List<VodSource> sources) {
    final candidates = sources.where(_allowed).toList();
    bool isTrial(VodSource source) =>
        health?.stateFor(source, SourceCapability.search).status ==
        SourceHealthStatus.trial;
    final trials = candidates.where(isTrial).toList()
      ..sort((a, b) {
        final aUntil = health!
            .stateFor(a, SourceCapability.search)
            .cooldownUntil;
        final bUntil = health!
            .stateFor(b, SourceCapability.search)
            .cooldownUntil;
        if (aUntil != bUntil) {
          if (aUntil == null) return 1;
          if (bUntil == null) return -1;
          return aUntil.compareTo(bUntil);
        }
        return candidates.indexOf(a).compareTo(candidates.indexOf(b));
      });
    final selected = candidates
        .where((source) => !isTrial(source) || source == trials.firstOrNull)
        .toList();
    final selectedIds = selected.map((source) => source.id).toSet();
    deferred.addAll(
      sources
          .where((source) => !selectedIds.contains(source.id))
          .map((source) => source.id),
    );
    _notify();
    return selected;
  }

  /// Restart the submitted query against updated source access.
  void replaceSources(List<VodSource> sources) {
    allSources = sources;
    if (_state.keyword.isEmpty) {
      _notify();
      return;
    }
    unawaited(
      _start(
        _state.keyword,
        _state.activeSourceId,
        recentSourceId: _state.recentSourceId,
      ),
    );
  }

  void onGlobalSourceChanged(VodSource source) {
    globalSource = source;
  }

  void _cancel() {
    if (!_abort.isCompleted) _abort.complete();
    _abort = Completer<void>();
    _searchGeneration++;
    _paging = false;
  }

  void resetToGlobalSource() => _reset(globalSource.id);

  void clear() => _reset(_state.activeSourceId);

  void _reset(String activeSourceId) {
    _initialSources = [];
    _resetResults('', activeSourceId);
    _notify();
  }

  void _resetResults(
    String keyword,
    String activeSourceId, {
    String? recentSourceId,
  }) {
    _cancel();
    _groups.clear();
    deferred.clear();
    paginationNotice = null;
    _state = SearchSessionState(
      keyword: keyword,
      activeSourceId: activeSourceId,
      recentSourceId: recentSourceId,
      generation: _searchGeneration,
    );
  }

  Future<void> search(
    String keyword, {
    bool sourceView = false,
    String? recentSourceId,
  }) => searchFromSource(
    keyword,
    sourceId: globalSource.id,
    sourceView: sourceView,
    recentSourceId: recentSourceId,
  );

  Future<void> searchFromSource(
    String keyword, {
    required String sourceId,
    bool currentSourceOnly = false,
    bool sourceView = false,
    String? recentSourceId,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) {
      clear();
      return;
    }
    _sourceViewRequested = sourceView;
    _currentSourceOnly = currentSourceOnly;
    _cache.removeWhere((_, entry) => entry.expired);
    await _start(
      trimmed,
      sourceId,
      recentSourceId: currentSourceOnly ? null : recentSourceId,
      preferRecent: true,
    );
  }

  void setSourceView(bool enabled) {
    _sourceViewRequested = enabled;
    _notify();
  }

  Future<void> _start(
    String keyword,
    String preferredSourceId, {
    String? recentSourceId,
    bool preferRecent = false,
  }) {
    final searchable = {for (final source in _searchable) source.id: source};
    final recent = searchable.remove(recentSourceId);
    final ordered = [
      if (recent != null) recent,
      if (sourceOrder case final order?)
        for (final source in order())
          if (searchable.remove(source.id) case final available?) available,
      ...searchable.values,
    ];
    final anchor =
        (preferRecent ? recent : null) ??
        ordered.where((source) => source.id == preferredSourceId).firstOrNull ??
        ordered.where((source) => source.id == globalSource.id).firstOrNull ??
        ordered.firstOrNull;
    _anchor = anchor?.id ?? '';
    _initialSources = _currentSourceOnly
        ? [if (anchor != null) anchor]
        : ordered;
    return _runInitialBatch(keyword, _anchor, recentSourceId: recent?.id);
  }

  Future<void> _runInitialBatch(
    String keyword,
    String activeSourceId, {
    String? recentSourceId,
  }) {
    _resetResults(keyword, activeSourceId, recentSourceId: recentSourceId);
    final generation = _searchGeneration;
    _state = _state.copyWith(
      sources: {
        for (final source in _initialSources)
          source.id: const SourceSearchState(queued: true),
      },
    );
    _notify();
    return _pool(
      [
        ..._initialSources.where((source) => source.id == activeSourceId),
        ..._initialSources.where((source) => source.id != activeSourceId),
      ],
      (source) => _request(source, 1, generation, manual: true),
      generation,
    );
  }

  Future<void> _pool(
    List<VodSource> sources,
    Future<void> Function(VodSource) run,
    int gen,
  ) async {
    var index = 0;
    Future<void> worker() async {
      while (index < sources.length && gen == _searchGeneration && !_disposed) {
        await run(sources[index++]);
      }
    }

    await Future.wait(
      List.generate(sources.length.clamp(0, 2), (_) => worker()),
    );
  }

  Future<VideoPage> _fetchSearchPage(
    VodSource source,
    int page,
    int gen, {
    required bool manual,
    int? pageSize,
  }) async {
    final keyword = _state.keyword;
    final key = (source.id, connectionFingerprint(source), keyword, page);
    final cached = _cache[key];
    if (cached != null && !cached.expired) return cached.page;
    final abort = _abort.future;
    final repo = repository;
    final result = repo is HealthAwareVideoRepository
        ? await (repo as HealthAwareVideoRepository).fetchPageWithHealth(
            source,
            page: page,
            keyword: keyword,
            pageSize: pageSize,
            timeout: _requestTimeout,
            abortTrigger: abort,
            automatic: !manual,
          )
        : await Future.any<VideoPage>([
            repo
                .fetchPage(source, page: page, keyword: keyword)
                .timeout(_requestTimeout),
            abort.then<VideoPage>((_) => throw StateError('Search cancelled')),
          ]);
    if (gen == _searchGeneration && !_disposed) {
      _cache[key] = _CacheEntry(result, DateTime.now());
    }
    return result;
  }

  String _searchTitle(String value) =>
      value.toLowerCase().replaceAll(_titleWhitespace, '');

  Future<void> _request(
    VodSource source,
    int page,
    int gen, {
    bool manual = false,
  }) async {
    if (_disposed ||
        gen != _searchGeneration ||
        _state.sources[source.id]?.loading == true) {
      return;
    }
    if (!manual &&
        (!_allowed(source) ||
            !(health?.tryAcquireTrial(source, SourceCapability.search) ??
                true))) {
      deferred.add(source.id);
      _notify();
      return;
    }
    deferred.remove(source.id);
    final seq = (_seq[source.id] ?? 0) + 1;
    _seq[source.id] = seq;
    final before = _state.sources[source.id] ?? const SourceSearchState();
    _update(
      source.id,
      before.copyWith(
        queued: false,
        loading: true,
        queried: true,
        clearError: !before.hideTab,
      ),
    );
    final abort = _abort.future;
    final limitedSearch = source.id == VodSettings.current.limitedSearchId;
    var requestedPage = page;
    Completer<void>? slot;
    try {
      while (_slots.length >= 2) {
        await Future.any([..._slots.map((slot) => slot.future), abort]);
        if (gen != _searchGeneration || _disposed) return;
      }
      slot = Completer<void>();
      _slots.add(slot);
      final keyword = limitedSearch ? _searchTitle(_state.keyword) : '';
      VideoPage result;
      List<Video> matches;
      final known = <String>{
        if (page > 1) ...before.items.map((video) => video.globalId),
      };
      while (true) {
        result = await _fetchSearchPage(
          source,
          requestedPage,
          gen,
          manual: manual,
          pageSize: limitedSearch ? _limitedPageSize : null,
        );
        if (gen != _searchGeneration || _disposed || _seq[source.id] != seq) {
          return;
        }
        matches = limitedSearch
            ? result.items
                  .take(_limitedPageSize)
                  .where((video) => _searchTitle(video.title).contains(keyword))
                  .where((video) => known.add(video.globalId))
                  .toList()
            : result.items;
        if (!limitedSearch ||
            matches.isNotEmpty ||
            !result.hasMore ||
            requestedPage >= _limitedPageLimit) {
          break;
        }
        requestedPage++;
      }
      final seen = <String>{};
      final items = [
        if (page > 1) ...before.items,
        ...matches,
      ].where((v) => seen.add(v.globalId)).toList();
      final limitReached =
          limitedSearch && requestedPage >= _limitedPageLimit && result.hasMore;
      _groups.add(matches);
      _update(
        source.id,
        SourceSearchState(
          items: items,
          nextPage: requestedPage + 1,
          total: limitedSearch ? items.length : result.total ?? before.total,
          hasMore: result.hasMore && !limitReached,
          limitedSearch: limitedSearch,
          limitReached: limitReached,
          queried: true,
        ),
      );
    } catch (e) {
      if (gen != _searchGeneration || _disposed || _seq[source.id] != seq) {
        return;
      }
      _update(
        source.id,
        before.copyWith(
          queued: false,
          loading: false,
          queried: true,
          nextPage: requestedPage,
          error: e.toString(),
        ),
      );
    } finally {
      if (slot != null) {
        _slots.remove(slot);
        slot.complete();
      }
      if (!manual) health?.releaseTrial(source, SourceCapability.search);
    }
  }

  Future<void> switchSource(String id) async {
    if (!_searchable.any((source) => source.id == id)) return;
    _state = _state.copyWith(activeSourceId: id);
    _notify();
    final s = _state.sources[id];
    if (s?.pending == true ||
        (s?.queried == true && (!_currentSourceOnly || s?.error == null))) {
      return;
    }
    await searchSingleSource(id);
  }

  Future<void> searchSingleSource(String id) async {
    if (_state.keyword.isEmpty) return;
    final s = _searchable.where((s) => s.id == id).firstOrNull;
    if (s == null) return;
    final current = _state.sources[id];
    if (current?.queued == true) return;
    await _request(
      s,
      current?.error != null ? current!.nextPage : 1,
      _searchGeneration,
      manual: true,
    );
  }

  List<String> selectableSourceIds(Iterable<String> ids) {
    final selected = ids.toSet();
    return _searchable
        .where(
          (source) =>
              selected.contains(source.id) &&
              canSupplementSearchSource(
                _state.sources[source.id],
                deferred: deferred.contains(source.id),
              ),
        )
        .map((source) => source.id)
        .toList();
  }

  Future<void> searchSelectedSources(Iterable<String> ids) async {
    if (_state.keyword.isEmpty) return;
    final gen = _searchGeneration;
    final selected = selectableSourceIds(ids).toSet();
    await _pool(
      _searchable.where((source) => selected.contains(source.id)).toList(),
      (source) async {
        // An automatic request may finish while this task waits in the pool.
        if (!canSupplementSearchSource(
          _state.sources[source.id],
          deferred: deferred.contains(source.id),
        )) {
          return;
        }
        await retrySource(source.id);
      },
      gen,
    );
  }

  Future<void> retrySource(String id) async {
    if (_state.keyword.isEmpty) return;
    if (_state.sources[id]?.queued == true) return;
    final source = _searchable.where((source) => source.id == id).firstOrNull;
    if (source == null) return;
    await _request(
      source,
      _state.sources[id]?.nextPage ?? 1,
      _searchGeneration,
      manual: true,
    );
  }

  Future<void> retryFailedSources() => searchSelectedSources(
    _state.sources.entries
        .where((entry) => entry.value.error != null)
        .map((entry) => entry.key),
  );

  Future<void> loadMore() async {
    final s = _searchable
        .where((s) => s.id == _state.activeSourceId)
        .firstOrNull;
    if (s != null) await _next(s, _searchGeneration);
  }

  bool _canLoadNext(VodSource source) {
    final state = _state.sources[source.id];
    return state != null &&
        state.queried &&
        !state.pending &&
        state.hasMore &&
        state.error == null;
  }

  Future<void> _next(VodSource source, int gen) async {
    if (!_canLoadNext(source)) return;
    await _request(source, _state.sources[source.id]!.nextPage, gen);
  }

  Future<void> loadMoreAggregated() async {
    if (_paging ||
        _state.keyword.isEmpty ||
        _state.sources.values.any(
          (source) => source.pending && !source.queried,
        )) {
      return;
    }
    _paging = true;
    final gen = _searchGeneration;
    final count = groups.length;
    final memberCount = groups.fold<int>(
      0,
      (count, group) => count + group.members.length,
    );
    final candidates = _searchable.where(_canLoadNext).toList();
    final sources = [
      ...candidates.where((source) => source.id == _anchor),
      ...candidates.where((source) => source.id != _anchor),
    ];
    if (sources.isEmpty) {
      _paging = false;
      return;
    }
    try {
      await _pool(_limitAutomaticTrials(sources), (s) => _next(s, gen), gen);
      if (gen == _searchGeneration && count == groups.length) {
        final members = groups.fold<int>(
          0,
          (count, group) => count + group.members.length,
        );
        paginationNotice = members > memberCount
            ? '本轮补充了来源，可继续加载'
            : _state.sources.values.any((s) => s.hasMore)
            ? '本轮未新增影片，可继续加载'
            : null;
        _notify();
      }
    } finally {
      if (gen == _searchGeneration) _paging = false;
    }
  }

  Future<void> refresh() async {
    if (_state.keyword.isEmpty) return;
    final id = _state.activeSourceId;
    if (_state.sources[id]?.pending == true) return;
    _cache.removeWhere((key, _) => key.$1 == id && key.$3 == _state.keyword);
    _seq[id] = (_seq[id] ?? 0) + 1;
    _groups.removeSource(id);
    _update(id, const SourceSearchState());
    final s = _searchable.where((s) => s.id == id).firstOrNull;
    if (s != null) await _request(s, 1, _searchGeneration, manual: true);
  }

  Future<void> refreshAggregated() {
    final keyword = _state.keyword;
    if (keyword.isEmpty) return Future.value();
    final ids = _initialSources.map((source) => source.id).toSet();
    _cache.removeWhere((key, _) => ids.contains(key.$1) && key.$3 == keyword);
    return _runInitialBatch(
      keyword,
      _state.activeSourceId,
      recentSourceId: _state.recentSourceId,
    );
  }

  void _update(String id, SourceSearchState value) {
    _state = _state.copyWith(sources: {..._state.sources, id: value});
    _notify();
  }

  void _notify() {
    if (_disposed) return;
    if (_sourceViewRequested &&
        _state.sources[_state.activeSourceId]?.hideTab == true) {
      final ids = sourceTabIds.toList();
      final index = ids.indexOf(_state.activeSourceId);
      final replacement = [
        ...ids.skip(index + 1),
        ...ids.take(index).toList().reversed,
      ].where((id) => _state.sources[id]?.hideTab != true).firstOrNull;
      if (replacement != null) {
        _state = _state.copyWith(activeSourceId: replacement);
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _cancel();
    _disposed = true;
    super.dispose();
  }
}

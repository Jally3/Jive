import 'dart:async';
import 'package:flutter/foundation.dart';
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
    this.queried = false,
    this.error,
  });

  final List<Video> items;
  final int nextPage;
  final int? total;
  final bool hasMore;
  final bool loading;
  final bool queried;
  final String? error;

  SourceSearchState copyWith({
    List<Video>? items,
    int? nextPage,
    int? total,
    bool? hasMore,
    bool? loading,
    bool? queried,
    String? error,
    bool clearError = false,
  }) => SourceSearchState(
    items: items ?? this.items,
    nextPage: nextPage ?? this.nextPage,
    total: total ?? this.total,
    hasMore: hasMore ?? this.hasMore,
    loading: loading ?? this.loading,
    queried: queried ?? this.queried,
    error: clearError ? null : (error ?? this.error),
  );
}

class SearchSessionState {
  const SearchSessionState({
    this.keyword = '',
    this.activeSourceId = '',
    this.sources = const {},
    this.generation = 0,
  });

  final String keyword;
  final String activeSourceId;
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
    sources: sources ?? this.sources,
    generation: generation ?? this.generation,
  );
}

/// Completed results are retained; only missing/failed/deferred work is selectable.
bool canSupplementSearchSource(
  SourceSearchState? state, {
  required bool deferred,
}) =>
    state?.loading != true &&
    (state?.queried != true || state?.error != null || deferred);

/// 数量降级展示：接口提供准确 total 时显示数字；只能从分页推断还有更多时
/// 显示 N+；无 total 且分页也无法推断时显示“有结果”，不得用第一页条数冒充总数。
String formatSourceCount(SourceSearchState? state) {
  if (state == null || !state.queried) return '';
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
  MultiSourceSearchController({
    required this.repository,
    required this.globalSource,
    required this.allSources,
    this.health,
    @visibleForTesting Duration? requestTimeout,
  }) : _requestTimeout = requestTimeout ?? const Duration(seconds: 8),
       _state = SearchSessionState(activeSourceId: globalSource.id);
  final VideoRepository repository;
  VodSource globalSource;
  final List<VodSource> allSources;
  final SourceHealthService? health;
  final Duration _requestTimeout;
  SearchSessionState _state;
  SearchSessionState get state => _state;
  final SearchGroupIndex _groups = SearchGroupIndex();
  List<SearchGroup> get groups => _groups.groups;
  final Map<String, _CacheEntry> _cache = {};
  final Map<String, int> _seq = {};
  final Set<Completer<void>> _slots = {};
  Timer? _debounce, _backupDelay;
  Completer<void> _abort = Completer<void>();
  int _searchGeneration = 0;
  bool _disposed = false, _paging = false;
  String _anchor = '';
  List<VodSource> _automatic = [];
  final Set<String> deferred = {};
  final Set<String> _scope = {};
  String? paginationNotice;
  List<VodSource> get _searchable =>
      allSources.where((s) => s.enabled && s.search).toList();
  bool _allowed(VodSource s) =>
      health?.canAutoRequest(s, SourceCapability.search) ?? true;
  List<VodSource> get _backups {
    final result = _searchable.where((s) => s.id != _anchor).toList();
    if (health != null) {
      int rank(VodSource s) =>
          switch (health!.stateFor(s, SourceCapability.search).status) {
            SourceHealthStatus.healthy => 0,
            SourceHealthStatus.unknown || SourceHealthStatus.trial => 1,
            SourceHealthStatus.degraded => 2,
            SourceHealthStatus.cooling => 3,
          };
      result.sort((a, b) {
        final byHealth = rank(a).compareTo(rank(b));
        if (byHealth != 0) return byHealth;
        final au = health!.stateFor(a, SourceCapability.search).lastManualUse;
        final bu = health!.stateFor(b, SourceCapability.search).lastManualUse;
        if (au != bu) {
          if (au == null) return 1;
          if (bu == null) return -1;
          return bu.compareTo(au);
        }
        final priority = a.priority.compareTo(b.priority);
        return priority != 0 ? priority : a.id.compareTo(b.id);
      });
    }
    return result;
  }

  List<VodSource> get _automaticBackups =>
      _limitAutomaticTrials(_backups, limit: 3);

  List<VodSource> _limitAutomaticTrials(
    List<VodSource> sources, {
    int? limit,
    bool markDeferred = false,
  }) {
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
    // A single oldest recovery probe shares the existing automatic budget.
    // The remaining sources retain the caller's fixed scheduling order.
    final regularBudget =
        (limit ?? candidates.length) - (trials.isEmpty ? 0 : 1);
    final selected = [
      ...candidates.where((source) => !isTrial(source)).take(regularBudget),
      if (trials.isNotEmpty) trials.first,
    ];
    final selectedIds = selected.map((source) => source.id).toSet();
    if (markDeferred) {
      deferred.addAll(
        sources
            .where((source) => !selectedIds.contains(source.id))
            .map((source) => source.id),
      );
      _notify();
    }
    return candidates
        .where((source) => selectedIds.contains(source.id))
        .toList();
  }

  void onGlobalSourceChanged(VodSource s) {
    globalSource = s;
  }

  void _cancel() {
    _debounce?.cancel();
    _backupDelay?.cancel();
    if (!_abort.isCompleted) _abort.complete();
    _abort = Completer<void>();
    _searchGeneration++;
    _paging = false;
  }

  void resetToGlobalSource() {
    _cancel();
    _groups.clear();
    deferred.clear();
    _scope.clear();
    _state = SearchSessionState(activeSourceId: globalSource.id);
    _notify();
  }

  void clear() {
    _cancel();
    _groups.clear();
    deferred.clear();
    _scope.clear();
    _state = SearchSessionState(activeSourceId: _state.activeSourceId);
    _notify();
  }

  void search(
    String keyword, {
    bool immediate = false,
    bool includeBackups = true,
  }) {
    _debounce?.cancel();
    _backupDelay?.cancel();
    if (keyword.trim().isEmpty) {
      clear();
      return;
    }
    if (immediate) {
      _start(keyword.trim(), includeBackups);
    } else {
      _debounce = Timer(
        const Duration(milliseconds: 600),
        () => _start(keyword.trim(), includeBackups),
      );
    }
  }

  void searchFromSource(
    String keyword, {
    required String sourceId,
    bool includeBackups = true,
  }) {
    final id = _searchable.any((s) => s.id == sourceId)
        ? sourceId
        : globalSource.id;
    _state = _state.copyWith(activeSourceId: id);
    search(keyword, immediate: true, includeBackups: includeBackups);
  }

  Future<void> _start(String keyword, bool backups) async {
    _cancel();
    final generation = _searchGeneration;
    await health?.ready;
    if (_disposed || generation != _searchGeneration) return;
    _groups.clear();
    _scope.clear();
    deferred.clear();
    paginationNotice = null;
    _anchor = _state.activeSourceId;
    _automatic = [
      if (_searchable.where((s) => s.id == _anchor).firstOrNull case final s?)
        s,
      if (backups && keyword.length >= 2) ..._automaticBackups,
    ];
    if (backups && keyword.length >= 2) {
      final automaticIds = _automatic.map((source) => source.id).toSet();
      deferred.addAll(
        _backups
            .where(
              (source) =>
                  !automaticIds.contains(source.id) &&
                  (!_allowed(source) ||
                      health
                              ?.stateFor(source, SourceCapability.search)
                              .status ==
                          SourceHealthStatus.trial),
            )
            .map((source) => source.id),
      );
    }
    _state = SearchSessionState(
      keyword: keyword,
      activeSourceId: _anchor,
      generation: _searchGeneration,
    );
    _notify();
    if (_automatic.isEmpty) return;
    final gen = _searchGeneration;
    if (_automatic.length > 1) {
      _backupDelay = Timer(
        const Duration(milliseconds: 300),
        () => _probe(gen),
      );
    }
    unawaited(
      _request(_automatic.first, 1, gen, manual: true).then((_) {
        if (gen != _searchGeneration) return;
        final s = _state.sources[_anchor];
        if ((s?.items.isEmpty ?? true) && _backupDelay?.isActive == true) {
          _backupDelay!.cancel();
          unawaited(_probe(gen));
        }
      }),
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

  Future<void> _probe(int gen) => _pool(_automatic.skip(1).toList(), (s) async {
    if (_state.sources[s.id]?.queried != true) await _request(s, 1, gen);
  }, gen);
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
      before.copyWith(loading: true, queried: true, clearError: true),
    );
    final abort = _abort.future;
    Completer<void>? slot;
    try {
      while (_slots.length >= 2) {
        await Future.any([..._slots.map((slot) => slot.future), abort]);
        if (gen != _searchGeneration || _disposed) return;
      }
      slot = Completer<void>();
      _slots.add(slot);
      final key = '${source.id}:${_state.keyword}:$page';
      final cached = _cache[key];
      VideoPage result;
      if (cached != null && !cached.expired) {
        result = cached.page;
      } else {
        final repo = repository;
        result = repo is HealthAwareVideoRepository
            ? await (repo as HealthAwareVideoRepository).fetchPageWithHealth(
                source,
                page: page,
                keyword: _state.keyword,
                timeout: _requestTimeout,
                abortTrigger: _abort.future,
                automatic: !manual,
              )
            : await Future.any<VideoPage>([
                repo
                    .fetchPage(source, page: page, keyword: _state.keyword)
                    .timeout(_requestTimeout),
                abort.then<VideoPage>(
                  (_) => throw StateError('Search cancelled'),
                ),
              ]);
        if (gen != _searchGeneration || _disposed) return;
        _cache[key] = _CacheEntry(result, DateTime.now());
      }
      if (gen != _searchGeneration || _disposed || _seq[source.id] != seq) {
        return;
      }
      final known = <String>{};
      final items = [
        if (page > 1) ...before.items,
        ...result.items,
      ].where((v) => known.add(v.globalId)).toList();
      _scope.add(source.id);
      _groups.add(result.items);
      _update(
        source.id,
        SourceSearchState(
          items: items,
          nextPage: page + 1,
          total: result.total ?? before.total,
          hasMore: result.hasMore,
          queried: true,
        ),
      );
    } catch (e) {
      if (gen != _searchGeneration || _disposed || _seq[source.id] != seq) {
        return;
      }
      _update(
        source.id,
        before.copyWith(loading: false, queried: true, error: e.toString()),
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
    _state = _state.copyWith(activeSourceId: id);
    _notify();
    final s = _state.sources[id];
    if (s?.loading == true || (s?.queried == true && s?.error == null)) return;
    await searchSingleSource(id);
  }

  Future<void> searchSingleSource(String id) async {
    if (_state.keyword.isEmpty) return;
    final s = _searchable.where((s) => s.id == id).firstOrNull;
    if (s == null) return;
    _scope.add(id);
    final current = _state.sources[id];
    await _request(
      s,
      current?.error != null ? current!.nextPage : 1,
      _searchGeneration,
      manual: true,
    );
  }

  List<VodSource> get _remainingSources => _searchable.where((source) {
    final state = _state.sources[source.id];
    return state?.queried != true && state?.loading != true;
  }).toList();

  int get remainingSourceCount => _remainingSources.length;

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

  Future<void> searchRemainingSources() async {
    final gen = _searchGeneration;
    await _pool(_remainingSources, (source) async {
      // A source may have started while waiting for a request slot.
      final state = _state.sources[source.id];
      if (state?.queried == true || state?.loading == true) return;
      await searchSingleSource(source.id);
    }, gen);
  }

  Future<void> searchAllSources() async {
    final gen = _searchGeneration;
    await _pool(
      _searchable.where((s) {
        final state = _state.sources[s.id];
        return state?.queried != true || state?.error != null;
      }).toList(),
      (s) => searchSingleSource(s.id),
      gen,
    );
  }

  Future<void> retrySource(String id) async {
    if (_state.keyword.isEmpty) return;
    final source = _searchable.where((source) => source.id == id).firstOrNull;
    if (source == null) return;
    _scope.add(id);
    await _request(
      source,
      _state.sources[id]?.nextPage ?? 1,
      _searchGeneration,
      manual: true,
    );
  }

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
        !state.loading &&
        state.hasMore &&
        state.error == null;
  }

  Future<void> _next(VodSource source, int gen) async {
    if (!_canLoadNext(source)) return;
    await _request(source, _state.sources[source.id]!.nextPage, gen);
  }

  Future<void> loadMoreAggregated() async {
    if (_paging || _state.keyword.isEmpty) return;
    _paging = true;
    final gen = _searchGeneration;
    final count = groups.length;
    final memberCount = groups.fold<int>(
      0,
      (count, group) => count + group.members.length,
    );
    final sources = _searchable
        .where((s) => _scope.contains(s.id) && _canLoadNext(s))
        .toList();
    sources.sort(
      (a, b) => a.id == _anchor
          ? -1
          : b.id == _anchor
          ? 1
          : allSources.indexOf(a).compareTo(allSources.indexOf(b)),
    );
    try {
      await _pool(
        _limitAutomaticTrials(sources, markDeferred: true),
        (s) => _next(s, gen),
        gen,
      );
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
    _cache.removeWhere((k, _) => k.startsWith('$id:${_state.keyword}:'));
    _seq[id] = (_seq[id] ?? 0) + 1;
    _groups.removeSource(id);
    _update(id, const SourceSearchState());
    final s = _searchable.where((s) => s.id == id).firstOrNull;
    if (s != null) await _request(s, 1, _searchGeneration, manual: true);
  }

  Future<void> refreshAggregated() async {
    if (_state.keyword.isEmpty) return;
    final keyword = _state.keyword;
    final active = _state.activeSourceId;
    final fixed = List<VodSource>.of(_automatic);
    _cancel();
    _groups.clear();
    _scope.clear();
    deferred.clear();
    for (final s in fixed) {
      _cache.removeWhere((k, _) => k.startsWith('${s.id}:$keyword:'));
    }
    _state = SearchSessionState(
      keyword: keyword,
      activeSourceId: active,
      generation: _searchGeneration,
    );
    paginationNotice = '刷新当前范围，其他来源可补查';
    _notify();
    final gen = _searchGeneration;
    await _pool(
      [
        ...fixed.where((source) => source.id == _anchor),
        ..._limitAutomaticTrials(
          fixed.where((source) => source.id != _anchor).toList(),
          markDeferred: true,
        ),
      ],
      (s) => _request(s, 1, gen, manual: s.id == _anchor),
      gen,
    );
  }

  void _update(String id, SourceSearchState value) {
    _state = _state.copyWith(sources: {..._state.sources, id: value});
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _cancel();
    _disposed = true;
    super.dispose();
  }
}

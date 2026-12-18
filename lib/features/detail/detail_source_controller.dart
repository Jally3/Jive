import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../data/content/cross_source_search_service.dart';
import '../../data/video_repository.dart';
import '../../data/vod_source/vod_source_registry.dart';
import '../../domain/video.dart';
import '../../domain/search_identity.dart';
import '../../domain/source_switch_failure.dart';
import '../../domain/video_search_target.dart';
import '../../domain/vod_source.dart';

enum DetailSourceStatus {
  notDetected,
  detecting,
  hasResource,
  noResult,
  ambiguous,
  missingEpisode,
  failed,
  loaded,
}

class DetailSourceState {
  const DetailSourceState({
    required this.source,
    this.status = DetailSourceStatus.notDetected,
    this.candidates = const [],
    this.detail,
    this.error,
  });

  final VodSource source;
  final DetailSourceStatus status;
  final List<Video> candidates;
  final Video? detail;
  final String? error;

  int? get episodeCount => detail?.episodes.length;

  DetailSourceState copyWith({
    DetailSourceStatus? status,
    List<Video>? candidates,
    Video? detail,
    String? error,
    bool clearDetail = false,
  }) => DetailSourceState(
    source: source,
    status: status ?? this.status,
    candidates: candidates ?? this.candidates,
    detail: clearDetail ? null : (detail ?? this.detail),
    error: error,
  );
}

class DetailSourceController extends ChangeNotifier {
  DetailSourceController({
    required this.repository,
    required VodSourceRegistry registry,
    this.currentRegistry,
    required Video initialVideo,
    this.prepareSwitch,
  }) : _registry = registry,
       activeVideo = initialVideo {
    _shortcuts.add(initialVideo.sourceId);
    _sourceStates = [
      if (registry.findById(initialVideo.sourceId) case final source?)
        DetailSourceState(source: source),
    ];
  }

  final VideoRepository repository;
  final Future<void> Function(Video video)? prepareSwitch;
  final unavailableSourceIds = ValueNotifier<List<String>>(const []);
  final switchMessage = ValueNotifier<String>('切换中…');
  final VodSourceRegistry _registry;
  final VodSourceRegistry Function()? currentRegistry;
  VodSourceRegistry get registry => currentRegistry?.call() ?? _registry;

  List<VodSource> get switchSources => [
    if (registry.findById(activeSourceId) case final active?
        when active.enabled)
      active,
    ..._crossSourceSearch.candidateSources(
      excludedSourceId: activeSourceId,
      limit: null,
    ),
  ];
  Video activeVideo;
  List<DetailSourceState> _sourceStates = [];
  final switchTarget = ValueNotifier<String?>(null);
  String? get switchingSourceId => switchTarget.value;
  set switchingSourceId(String? id) => switchTarget.value = id;
  bool get switching => switchingSourceId != null;
  int _switchGeneration = 0;
  int _generation = 0;
  Future<bool>? _switchFuture;
  final _searches = <String, Future<CrossSourceSearchResult>>{};
  final _resolutions = <String, Future<Video>>{};
  final _sourceSignals = <String, ValueNotifier<DetailSourceState?>>{};
  final _shortcuts = <String>[];
  final detectionProgress =
      ValueNotifier<({bool running, int completed, int total})>((
        running: false,
        completed: 0,
        total: 0,
      ));

  ValueListenable<DetailSourceState?> sourceListenable(String id) =>
      _sourceSignals.putIfAbsent(id, () => ValueNotifier(stateFor(id)));

  List<DetailSourceState> get shortcutStates => [
    if (stateFor(activeSourceId) case final active?) active,
    for (final id in _shortcuts.where((id) => id != activeSourceId).take(3))
      if (stateFor(id) case final state?) state,
  ];

  Future<CrossSourceSearchResult> _search(
    VodSource source,
    VideoSearchTarget target,
  ) => _searches.putIfAbsent(
    source.id,
    () => _crossSourceSearch.searchSource(source, target).whenComplete(() {
      _searches.remove(source.id);
    }),
  );
  bool _disposed = false;

  List<DetailSourceState> get sourceStates => List.unmodifiable(_sourceStates);
  String get activeSourceId => activeVideo.sourceId;

  CrossSourceSearchService get _crossSourceSearch => CrossSourceSearchService(
    repository: repository,
    registry: registry,
    isEnabled: (id) => !_disposed && _lookupSource(id)?.enabled == true,
  );

  VodSource? _lookupSource(String id) => registry.findById(id);

  List<VodSource> get _backupCandidates {
    final activeId = activeVideo.sourceId;
    return _crossSourceSearch.candidateSources(excludedSourceId: activeId);
  }

  DetailSourceState? stateFor(String sourceId) {
    for (final s in _sourceStates) {
      if (s.source.id == sourceId) return s;
    }
    return null;
  }

  Future<void> detectOtherSources({bool all = false}) async {
    if (_disposed || switching || detectionProgress.value.running) return;
    final generation = ++_generation;
    final target = VideoSearchTarget.fromVideo(activeVideo);
    final candidates = (all ? switchSources : _backupCandidates)
        .where((source) => source.id != activeSourceId)
        .toList();
    final pending = candidates.where((source) {
      final status = stateFor(source.id)?.status;
      return status == null ||
          status == DetailSourceStatus.notDetected ||
          status == DetailSourceStatus.failed;
    }).toList();
    var completed = candidates.length - pending.length;
    detectionProgress.value = (
      running: pending.isNotEmpty,
      completed: completed,
      total: candidates.length,
    );
    var cursor = 0;
    Future<void> runOne() async {
      while (cursor < pending.length && _isCurrent(generation)) {
        final source = pending[cursor++];
        if (_lookupSource(source.id)?.enabled == true) {
          _updateState(
            source.id,
            (s) => s.copyWith(status: DetailSourceStatus.detecting),
          );
          final result = await _search(source, target);
          if (!_isCurrent(generation)) return;
          if (_lookupSource(source.id)?.enabled == true) {
            _applySearchResult(result);
          } else {
            _updateState(
              source.id,
              (s) => s.copyWith(status: DetailSourceStatus.notDetected),
            );
          }
        }
        completed++;
        detectionProgress.value = (
          running: completed < candidates.length,
          completed: completed,
          total: candidates.length,
        );
      }
    }

    await Future.wait([
      for (var i = 0; i < 3 && i < pending.length; i++) runOne(),
    ]);
  }

  void stopDetection() {
    if (_disposed) return;
    _generation++;
    _resetStaleDetections();
    final progress = detectionProgress.value;
    detectionProgress.value = (
      running: false,
      completed: progress.completed,
      total: progress.total,
    );
  }

  void _applySearchResult(CrossSourceSearchResult result) {
    _updateState(
      result.source.id,
      (s) => s.copyWith(
        status: _detailStatus(result.status),
        candidates: result.candidate == null ? const [] : [result.candidate!],
        error: result.status == CrossSourceSearchStatus.ambiguous
            ? '无法确认是同一影片，请尝试其他来源'
            : result.error,
      ),
    );
  }

  Future<Video> _resolve(VodSource source, Video candidate) {
    final ref = candidate.ref;
    return _resolutions.putIfAbsent(
      ref.globalId,
      () => repository.resolvePlayback(source, ref).whenComplete(() {
        _resolutions.remove(ref.globalId);
      }),
    );
  }

  /// Automatic recovery cannot use the manual picker's season fallback.
  /// Keep confirmed search hits available if the user takes over.
  Future<Video?> recoveryCandidate(
    VodSource source, {
    required bool Function() current,
    required Future<void> abort,
  }) async {
    final original = activeVideo;
    bool valid() =>
        !_disposed &&
        current() &&
        activeVideo == original &&
        _lookupSource(source.id)?.enabled == true;
    bool matches(Video v) =>
        v.sourceId == source.id && sameRecoveryVideo(original, v);
    if (!valid() || original.title.trim().isEmpty) return null;
    final state = stateFor(source.id);
    Video? hit = state?.detail;
    if (hit == null &&
        state?.status == DetailSourceStatus.hasResource &&
        state!.candidates.length == 1) {
      hit = state.candidates.single;
    }
    if (hit == null || !matches(hit)) {
      final keyword = original.title.trim();
      final page = await switch (repository) {
        HealthAwareVideoRepository repo => repo.fetchPageWithHealth(
          source,
          keyword: keyword,
          automatic: true,
          abortTrigger: abort,
        ),
        CancellableVideoRepository repo => repo.fetchPageCancellable(
          source,
          keyword: keyword,
          abortTrigger: abort,
        ),
        _ => repository.fetchPage(source, keyword: keyword),
      };
      if (!valid()) return null;
      final hits = {
        for (final item in page.items.where(matches)) item.globalId: item,
      };
      if (hits.length != 1) return null;
      final match = hits.values.single;
      hit = match;
      _updateState(
        source.id,
        (s) => s.copyWith(
          status: DetailSourceStatus.hasResource,
          candidates: [match],
          clearDetail: true,
        ),
      );
    }
    if (!valid()) return null;
    final detail = await _resolve(source, hit);
    return valid() && detail.ref == hit.ref && matches(detail) ? detail : null;
  }

  /// Same source shares the operation; a different source supersedes it.
  Future<bool> switchSource(String sourceId, {Video? candidate}) {
    if (_disposed) return Future.value(false);
    final source = _lookupSource(sourceId);
    if (source == null ||
        !source.enabled ||
        (sourceId != activeSourceId && !source.search && candidate == null)) {
      return Future.value(false);
    }
    if (switchingSourceId == sourceId && _switchFuture != null) {
      return _switchFuture!;
    }
    final generation = ++_switchGeneration;
    stopDetection();
    if (sourceId == activeSourceId) {
      switchingSourceId = null;
      notifyListeners();
      return Future.value(true);
    }
    ensureSourceState(source);
    switchMessage.value = '正在查找同一影片…';
    switchingSourceId = sourceId;
    notifyListeners();
    return _switchFuture = _performSwitch(source, generation, candidate);
  }

  Future<bool> _performSwitch(
    VodSource source,
    int generation,
    Video? candidate,
  ) async {
    bool current() => !_disposed && generation == _switchGeneration;
    try {
      final existing = stateFor(source.id)!;
      candidate ??= existing.detail;
      if (candidate == null &&
          existing.candidates.length == 1 &&
          existing.status != DetailSourceStatus.failed) {
        candidate = existing.candidates.single;
      }
      if (candidate == null) {
        _updateState(
          source.id,
          (s) => s.copyWith(status: DetailSourceStatus.detecting),
        );
        final result = await _search(
          source,
          VideoSearchTarget.fromVideo(activeVideo),
        );
        if (!current() || _lookupSource(source.id)?.enabled != true) {
          return false;
        }
        _applySearchResult(result);
        candidate = result.candidate;
        if (candidate == null) return false;
      }
      switchMessage.value = '正在校验播放信息…';
      // Repository validates playable URLs and owns detail cache validity.
      final detail = await _resolve(source, candidate);
      if (!current() || _lookupSource(source.id)?.enabled != true) return false;
      await prepareSwitch?.call(detail);
      if (!current() || _lookupSource(source.id)?.enabled != true) return false;
      activeVideo = detail;
      _updateState(
        source.id,
        (s) => s.copyWith(
          status: DetailSourceStatus.loaded,
          detail: detail,
          candidates: [candidate!],
        ),
      );
      return true;
    } catch (error) {
      if (current()) {
        _updateState(
          source.id,
          (s) => s.copyWith(
            status: error is SourceSwitchFailure
                ? (error.reason == SourceSwitchFailureReason.missingEpisode
                      ? DetailSourceStatus.missingEpisode
                      : DetailSourceStatus.ambiguous)
                : DetailSourceStatus.failed,
            error: '$error',
            clearDetail: true,
          ),
        );
      }
      return false;
    } finally {
      if (current()) {
        switchingSourceId = null;
        _switchFuture = null;
        notifyListeners();
      }
    }
  }

  void cancelSwitch() {
    if (_disposed) return;
    _switchGeneration++;
    _switchFuture = null;
    switchingSourceId = null;
    stopDetection();
    notifyListeners();
  }

  Future<void> loadCandidateDetail(String sourceId, Video candidate) async {
    await switchSource(sourceId, candidate: candidate);
  }

  Future<void> retryDetection(String sourceId) async {
    if (_disposed || switching) return;
    stopDetection();
    final generation = _generation;
    final source = _lookupSource(sourceId);
    if (source == null || !source.enabled || !source.search) return;
    _updateState(
      source.id,
      (s) =>
          s.copyWith(status: DetailSourceStatus.detecting, clearDetail: true),
    );
    // Explicit retries replace older rounds rather than sharing their result.
    final result = await _crossSourceSearch.searchSource(
      source,
      VideoSearchTarget.fromVideo(activeVideo),
    );
    if (_isCurrent(generation)) _applySearchResult(result);
  }

  DetailSourceStatus _detailStatus(CrossSourceSearchStatus status) =>
      switch (status) {
        CrossSourceSearchStatus.matched => DetailSourceStatus.hasResource,
        CrossSourceSearchStatus.notFound => DetailSourceStatus.noResult,
        CrossSourceSearchStatus.ambiguous => DetailSourceStatus.ambiguous,
        CrossSourceSearchStatus.requestFailed => DetailSourceStatus.failed,
      };

  /// 新一轮操作会使旧的检测失效（generation 已变），把还停留在
  /// “检测中”的来源复位为“未检测”，避免界面上永久转圈。
  void _resetStaleDetections() {
    var changed = false;
    for (var i = 0; i < _sourceStates.length; i++) {
      final s = _sourceStates[i];
      if (s.status == DetailSourceStatus.detecting) {
        _sourceStates[i] = s.copyWith(status: DetailSourceStatus.notDetected);
        _sourceSignals[s.source.id]?.value = _sourceStates[i];
        changed = true;
      }
    }
    if (changed && !_disposed) notifyListeners();
  }

  int? findEpisodeByName(String? name) {
    if (name == null || name.isEmpty) return null;
    final episodes = activeVideo.episodes;
    for (var i = 0; i < episodes.length; i++) {
      if (episodes[i].name == name) return i;
    }
    final targetNum = _parseEpisodeNumber(name);
    if (targetNum != null) {
      for (var i = 0; i < episodes.length; i++) {
        if (_parseEpisodeNumber(episodes[i].name) == targetNum) return i;
      }
    }
    return null;
  }

  int? _parseEpisodeNumber(String name) {
    final match = RegExp(r'(\d+)').firstMatch(name);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  void _updateState(
    String sourceId,
    DetailSourceState Function(DetailSourceState) updater,
  ) {
    final index = _sourceStates.indexWhere((s) => s.source.id == sourceId);
    if (index < 0) {
      final source = _lookupSource(sourceId);
      if (source == null) return;
      _sourceStates.add(updater(DetailSourceState(source: source)));
    } else {
      _sourceStates[index] = updater(_sourceStates[index]);
    }
    if (!_disposed) {
      final status = stateFor(sourceId)!.status;
      final tail = [...unavailableSourceIds.value];
      if (status == DetailSourceStatus.noResult ||
          status == DetailSourceStatus.missingEpisode ||
          status == DetailSourceStatus.ambiguous ||
          status == DetailSourceStatus.failed) {
        if (!tail.contains(sourceId)) tail.add(sourceId);
      } else if (status != DetailSourceStatus.detecting) {
        tail.remove(sourceId);
      }
      if (!listEquals(tail, unavailableSourceIds.value)) {
        unavailableSourceIds.value = List.unmodifiable(tail);
      }
      _sourceSignals[sourceId]?.value = stateFor(sourceId);
      notifyListeners();
    }
  }

  /// A missing/ambiguous episode says nothing about another selected episode.
  void resetEpisodeFailures() {
    if (_disposed) return;
    for (final state in _sourceStates.toList()) {
      if (state.status == DetailSourceStatus.missingEpisode ||
          (state.status == DetailSourceStatus.ambiguous &&
              state.candidates.isNotEmpty)) {
        _updateState(
          state.source.id,
          (s) => s.copyWith(
            status: s.candidates.isNotEmpty
                ? DetailSourceStatus.hasResource
                : DetailSourceStatus.notDetected,
          ),
        );
      }
    }
  }

  void ensureSourceState(VodSource source) {
    _shortcuts.remove(source.id);
    _shortcuts.insert(0, source.id);
    if (stateFor(source.id) == null) {
      _sourceStates.add(DetailSourceState(source: source));
      if (!_disposed) notifyListeners();
    }
  }

  void markActiveLoaded(Video detail) {
    activeVideo = detail;
    _updateState(
      detail.sourceId,
      (s) => s.copyWith(status: DetailSourceStatus.loaded, detail: detail),
    );
  }

  bool _isCurrent(int generation) => !_disposed && generation == _generation;

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _switchGeneration++;
    detectionProgress.dispose();
    switchTarget.dispose();
    switchMessage.dispose();
    unavailableSourceIds.dispose();
    for (final signal in _sourceSignals.values) {
      signal.dispose();
    }
    super.dispose();
  }
}

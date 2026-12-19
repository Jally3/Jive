import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/vod_source/home_vod_browse_repository.dart';
import '../../../data/vod_source/vod_source_adapter.dart';
import '../../../data/vod_source/vod_source_health_service.dart';
import '../../../data/vod_source/vod_source_presentation.dart';
import '../../../data/vod_source/vod_source_registry.dart';
import '../../../domain/video.dart';
import '../../../domain/video_feed.dart';
import '../../../domain/vod_source.dart';
import '../../../domain/vod_source_customization.dart';

enum HomeRecoveryStep { recheck, nextPage, candidates }

typedef HomeSourceMatch = ({VodSource source, VideoPage page, bool fromCache});

/// One recovery attempt, shared by its progress UI and the home page.
class HomeSourceRecovery extends ChangeNotifier {
  HomeSourceRecovery({
    required this.source,
    required this.browse,
    required this.registry,
    required this.health,
    required this.settings,
    this.allowAlternatives = true,
    this.isCurrent,
  }) : _session = health.networkSession;

  static const _limit = Duration(seconds: 3);
  static const _batchSize = 3;
  final VodSource source;
  final HomeVodBrowseRepository browse;
  final VodSourceRegistry? Function() registry;
  final SourceHealthService health;
  final VodSourceCustomizations settings;
  final bool allowAlternatives;
  final bool Function()? isCurrent;
  final String _session;
  final _cancel = Completer<void>();
  Future<HomeSourceMatch?>? _running;
  HomeRecoveryStep step = HomeRecoveryStep.candidates;
  int completed = 0;
  int total = 0;
  int batch = 0;
  int networkRequests = 0;
  int cacheHits = 0;
  bool cancelledByUser = false;
  bool get cancelled => _cancel.isCompleted;

  bool get _active =>
      !cancelled &&
      !health.isOffline &&
      _session == health.networkSession &&
      (isCurrent?.call() ?? true);

  bool canCommit(VodSource candidate) => _active && _available(candidate);

  bool _available(VodSource candidate) {
    final directory = registry();
    final current = directory?.findById(candidate.id);
    if (current == null ||
        !current.enabled ||
        !current.isHttps ||
        connectionFingerprint(current) != connectionFingerprint(candidate) ||
        (source.search && !current.search)) {
      return false;
    }
    final adapter = directory!.adapterFor(current);
    return adapter != null &&
        (adapter is! VideoFeedSourceAdapter ||
            (adapter as VideoFeedSourceAdapter)
                .supportedFeeds(current)
                .contains(VideoFeed.updated));
  }

  List<VodSource> _candidates() {
    final groups = [<VodSource>[], <VodSource>[], <VodSource>[]];
    final seen = {source.id};
    final sources = registry()?.enabledSources ?? const <VodSource>[];
    for (final item in presentVodSources(sources, settings)) {
      final next = item.source;
      if (!seen.add(next.id) ||
          !_available(next) ||
          !health.canAutoRequest(next, SourceCapability.list)) {
        continue;
      }
      final status = health.stateFor(next, SourceCapability.list).status;
      final group = switch (status) {
        SourceHealthStatus.healthy => 0,
        SourceHealthStatus.degraded => 2,
        _ => 1,
      };
      groups[group].add(next);
    }
    return groups.expand((group) => group).toList();
  }

  Future<HomeSourceMatch?> run({
    HomeRecoveryStep start = HomeRecoveryStep.candidates,
    Future<void> Function()? beforeProbe,
  }) => _running ??= _run(start, beforeProbe);

  void _networkChanged() {
    if (!_active) cancel();
  }

  Future<HomeSourceMatch?> _run(
    HomeRecoveryStep start,
    Future<void> Function()? beforeProbe,
  ) async {
    health.addListener(_networkChanged);
    try {
      await Future.any([health.ready, _cancel.future]);
      if (!_active) return null;
      final candidates = allowAlternatives
          ? _candidates()
          : const <VodSource>[];
      total = candidates.length;
      step = start;
      if (total == 0 && step == HomeRecoveryStep.candidates) return null;
      if (step == HomeRecoveryStep.candidates) batch = 1;
      if (beforeProbe != null) {
        await Future.any([beforeProbe(), _cancel.future]);
      }
      if (!_active) return null;
      if (step == HomeRecoveryStep.recheck) {
        notifyListeners();
        final checked = await _trySource(source, recheck: true);
        if (checked != null && checked.page.items.isNotEmpty) return checked;
        if (checked?.page.hasMore == true) step = HomeRecoveryStep.nextPage;
      }
      if (_active && step == HomeRecoveryStep.nextPage) {
        notifyListeners();
        final extra = await _trySource(source, page: 2);
        if (extra != null && extra.page.items.isNotEmpty) return extra;
      }
      if (!allowAlternatives) return null;
      step = HomeRecoveryStep.candidates;
      for (var offset = 0; offset < total && _active; offset += _batchSize) {
        batch = offset ~/ _batchSize + 1;
        notifyListeners();
        final group = candidates.skip(offset).take(_batchSize).toList();
        final result = await _race(group);
        if (result != null) return result;
      }
      return null;
    } finally {
      health.removeListener(_networkChanged);
    }
  }

  Future<HomeSourceMatch?> _race(List<VodSource> group) {
    final winner = Completer<HomeSourceMatch?>();
    var remaining = group.length;
    for (final candidate in group) {
      _trySource(candidate, winner: winner).then((result) {
        if (winner.isCompleted) return;
        if (!_active) {
          winner.complete(null);
          return;
        }
        completed++;
        if (result != null && result.page.items.isNotEmpty) {
          winner.complete(result);
        } else if (--remaining == 0) {
          winner.complete(null);
        }
        notifyListeners();
      });
    }
    return winner.future;
  }

  Future<HomeSourceMatch?> _trySource(
    VodSource candidate, {
    int page = 1,
    bool recheck = false,
    Completer<HomeSourceMatch?>? winner,
  }) async {
    final stop = Completer<SourceFailureReason>();
    bool valid() =>
        !stop.isCompleted &&
        winner?.isCompleted != true &&
        _active &&
        _available(candidate);
    if (!valid() || !health.canAutoRequest(candidate, SourceCapability.list)) {
      return null;
    }
    void abort([SourceFailureReason reason = SourceFailureReason.cancelled]) {
      if (!stop.isCompleted) stop.complete(reason);
    }

    final timer = Timer(
      _limit,
      () => abort(
        valid() ? SourceFailureReason.timeout : SourceFailureReason.cancelled,
      ),
    );
    _cancel.future.then((_) => abort());
    winner?.future.then((_) => abort());
    try {
      final result = await Future.any<HomeVodBrowseResult<VideoPage>?>([
        browse.probe(
          candidate,
          page: page,
          active: valid,
          stop: stop.future,
          recheck: recheck,
          onRequest: () => networkRequests++,
        ),
        stop.future.then((_) => null),
      ]);
      if (result == null || !valid()) return null;
      if (result.fromCache) cacheHits++;
      return (
        source: candidate,
        page: result.value,
        fromCache: result.fromCache,
      );
    } catch (_) {
      // One empty or failed source must not terminate the batch.
      return null;
    } finally {
      timer.cancel();
    }
  }

  void cancel({bool byUser = false}) {
    if (cancelled) return;
    cancelledByUser = byUser;
    _cancel.complete();
  }

  @override
  void dispose() {
    cancel();
    super.dispose();
  }
}

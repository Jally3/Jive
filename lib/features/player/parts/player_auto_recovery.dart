part of '../player_page.dart';

/// One failed episode owns the deadline. Individual candidates can fail
/// without restarting the clock or taking another five seconds off the seek.
class _RecoveryRound {
  _RecoveryRound(this.episode);

  final Episode episode;
  final done = Completer<void>();
  late final Timer deadline;
  String sourceName = '';
  int attempts = 0;
  bool lookupFailed = false;
}

mixin PlayerAutoRecovery on PlayerSourceSwitch {
  static const _failedRecovery = '暂时无法恢复播放，已保留原进度';
  static const _offlineRecovery = '网络已断开，请检查网络后重试';
  static const _lookupCapabilities = [
    SourceCapability.search,
    SourceCapability.detail,
    SourceCapability.resolve,
  ];

  @override
  void _recoverAfterFailure() {
    if (_recoveryUsed ||
        _pendingVideo != null ||
        _recovery != null ||
        _savedBeforePop ||
        !_isAppForeground ||
        !_playbackDesired ||
        isSeeking ||
        seekCommitting.value ||
        widget.offlineOnly ||
        playbackStatus.mode == PlaybackMode.cachePlayback) {
      return;
    }
    if (_sourceHealthService.isOffline) {
      setState(() => _recoveryError = _offlineRecovery);
      return;
    }
    final registry = ref.read(vodSourceRegistryProvider).value;
    if (registry == null) return;
    final round = _RecoveryRound(episode);
    _recoveryUsed = true;
    setState(() => _recovery = round);
    round.deadline = Timer(const Duration(seconds: 20), () {
      if (_recovery == round) _stopRecovery(message: _failedRecovery);
    });
    _sourceHealthService.addListener(_checkRecoveryNetwork);
    unawaited(_tryBackups(round, _sourcesFor(registry)));
  }

  void _checkRecoveryNetwork() {
    if (_sourceHealthService.isOffline) {
      _stopRecovery(message: _offlineRecovery);
    }
  }

  @override
  void _stopRecovery({bool rebuild = true, String? message}) {
    final round = _recovery;
    if (round == null) return;
    _recovery = null;
    round.deadline.cancel();
    round.done.complete();
    _sourceHealthService.removeListener(_checkRecoveryNetwork);
    _cancelSourceAttempt(rebuild);
    _recoveryError = message == _failedRecovery && round.attempts > 0
        ? '已尝试 ${round.attempts} 个来源，仍未恢复播放。已保留原进度'
        : message;
    if (mounted && rebuild) setState(() {});
  }

  bool _available(VodSource source) {
    final latest = ref
        .read(vodSourceRegistryProvider)
        .value
        ?.findById(source.id);
    return latest != null &&
        latest.enabled &&
        latest.search &&
        latest.baseUri == source.baseUri &&
        !_sourceHealthService.isOffline;
  }

  Future<Video?> _lookupBackup(
    _RecoveryRound round,
    DetailSourceController sources,
    VodSource source,
  ) async {
    final trials = <SourceCapability>[];
    final abort = Completer<void>();
    bool current() =>
        !abort.isCompleted &&
        mounted &&
        _recovery == round &&
        _available(source);
    try {
      if (!current()) return null;
      for (final capability in _lookupCapabilities) {
        if (!_sourceHealthService.tryAcquireTrial(source, capability)) {
          return null;
        }
        trials.add(capability);
      }
      return await Future.any<Video?>([
        sources.recoveryCandidate(
          source,
          current: current,
          abort: abort.future,
        ),
        round.done.future.then((_) => null),
      ]).timeout(const Duration(seconds: 5));
    } catch (_) {
      round.lookupFailed = true;
      return null;
    } finally {
      abort.complete();
      for (final capability in trials) {
        _sourceHealthService.releaseTrial(source, capability);
      }
    }
  }

  Future<void> _tryBackups(
    _RecoveryRound round,
    DetailSourceController sources,
  ) async {
    try {
      final settings = await ref
          .read(vodSourceCustomizationsProvider.future)
          .onError((_, _) => VodSourceCustomizations());
      if (_recovery != round) return;
      int rank(VodSource source) {
        final state = sources.stateFor(source.id);
        if (state?.detail != null ||
            state?.status == DetailSourceStatus.hasResource) {
          return 0;
        }
        if (settings.isPinned(source.id)) return 1;
        final health = _sourceHealthService.stateFor(
          source,
          SourceCapability.playback,
        );
        if (health.status == SourceHealthStatus.healthy &&
            health.lastResult?.outcome == SourceHealthOutcome.success) {
          return 2;
        }
        return 3;
      }

      final backups =
          [
            for (final (index, source) in sources.switchSources.indexed)
              if (source.id != sources.activeSourceId &&
                  _lookupCapabilities.every(
                    (c) => _sourceHealthService.canAutoRequest(source, c),
                  ) &&
                  _sourceHealthService.canAutoRequest(
                    source,
                    SourceCapability.playback,
                  ))
                (source: source, priority: rank(source), index: index),
          ]..sort((a, b) {
            final order = a.priority.compareTo(b.priority);
            return order == 0 ? a.index.compareTo(b.index) : order;
          });

      // Refill failed slots without waiting for the other lookups. Keep
      // already-started requests while trying one matched episode at a time.
      final queue = backups.iterator;
      final pending = <String, Future<(VodSource, Video?)>>{};
      while (_recovery == round) {
        while (pending.length < 3 && queue.moveNext()) {
          final source = queue.current.source;
          pending[source.id] = _lookupBackup(
            round,
            sources,
            source,
          ).then((v) => (source, v));
        }
        if (pending.isEmpty) break;
        final (source, video) = await Future.any(pending.values);
        pending.remove(source.id);
        if (_recovery != round) return;
        if (video == null || !_available(source)) continue;
        final target = matchSourceSwitchEpisode(round.episode, video.episodes);
        if (target == null || selectionFor(video, target) == null) continue;
        if (!_sourceHealthService.tryAcquireTrial(
          source,
          SourceCapability.playback,
        )) {
          continue;
        }
        final alias = settings.forSource(source.id).displayName;
        setState(() {
          round.sourceName = alias.isEmpty ? source.name : alias;
          round.attempts++;
        });
        try {
          await Future.any<void>([
            _prepareSourceSwitch(video, automaticSource: source),
            round.done.future,
          ]).timeout(const Duration(seconds: 10));
          return;
        } on TimeoutException {
          if (_recovery != round) return;
          _finishPlaybackHealth(failed: true);
          _cancelSourceAttempt(true);
        } catch (_) {
          // The shared switch transaction restored the original episode.
          if (_recovery != round) return;
        } finally {
          _sourceHealthService.releaseTrial(source, SourceCapability.playback);
        }
        if (_recovery == round) setState(() => round.sourceName = '');
      }
      if (_recovery == round) {
        _stopRecovery(
          message: round.attempts == 0 && !round.lookupFailed
              ? '未找到可确认的同一集，请手动选择来源'
              : _failedRecovery,
        );
      }
    } catch (_) {
      if (_recovery == round) _stopRecovery(message: _failedRecovery);
    } finally {
      if (_recovery == round) _stopRecovery();
    }
  }

  Widget _recoveryView() {
    final round = _recovery!;
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
          const SizedBox(height: 12),
          Text(
            round.sourceName.isEmpty
                ? '正在为「${round.episode.name}」查找其他来源…'
                : '正在尝试「${round.sourceName}」· 第 ${round.attempts} 次尝试',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            children: [
              FilledButton.icon(
                onPressed: _showSourceSheet,
                icon: const Icon(Icons.swap_horiz),
                label: const Text('手动选源'),
              ),
              TextButton(
                onPressed: () => _stopRecovery(),
                child: const Text('停止'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

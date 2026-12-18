part of '../player_page.dart';

class _SourceSwitchSnapshot {
  const _SourceSwitchSnapshot(
    this.episode,
    this.selection,
    this.position,
    this.error,
    this.compatibilityCandidate,
  );
  final Episode episode;
  final PlaybackSelection? selection;
  final Duration position;
  final String error;
  final bool compatibilityCandidate;
}

/// Prepare a different source without publishing its identity/history until it starts.
mixin PlayerSourceSwitch on PlayerStateBase {
  @override
  Duration get _sourcePosition {
    final current = controller;
    if (current == null ||
        !current.value.isInitialized ||
        current.value.hasError) {
      return _lastSourcePosition;
    }
    final position = current.value.position;
    return _activeSession?.timelineMapping?.filteredToSource(position) ??
        position;
  }

  void _watchSkipPolicy(String globalId) {
    _skipPolicySubscription?.close();
    _skipPolicy =
        ref.read(skipPolicyProvider(globalId)).value ?? const SkipPolicy();
    _skipPolicySubscription = ref.listenManual(skipPolicyProvider(globalId), (
      previous,
      next,
    ) {
      final policy = next.value;
      if (!mounted || policy == null || policy == _skipPolicy) return;
      setState(() => _skipPolicy = policy);
      if (previous?.value == null) return;
      _cancelOutro();
      _introSkipped = true;
      _introSuppressed.add(_currentSkipIdentity);
    });
  }

  DetailSourceController _sourcesFor(VodSourceRegistry registry) =>
      _sourceController ??= DetailSourceController(
        repository: ref.read(videoRepositoryProvider),
        registry: registry,
        currentRegistry: () =>
            ref.read(vodSourceRegistryProvider).value ?? registry,
        initialVideo: _activeVideo,
        prepareSwitch: _prepareSourceSwitch,
      )..markActiveLoaded(_activeVideo);

  Future<void> _showSourceSheet() async {
    if (widget.offlineOnly) return;
    _stopRecovery();
    final registry = ref.read(vodSourceRegistryProvider).value;
    if (registry == null) {
      showAppToast(context, '来源列表尚未加载，请稍后重试');
      return;
    }
    final sources = _sourcesFor(registry);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (sheetContext) => DetailMoreSourcesSheet(
        controller: sources,
        hint: '为${episode.name}查找来源',
        onDetectAll: () => sources.detectOtherSources(all: true),
        onSourceTap: (id) async {
          if (sources.switchingSourceId == id) return;
          _cancelSourceAttempt(true);
          final intent = _sourceSwitchIntent;
          final success = await sources.switchSource(id);
          if (mounted &&
              intent == _sourceSwitchIntent &&
              success &&
              sheetContext.mounted &&
              ModalRoute.of(sheetContext)?.isCurrent == true) {
            Navigator.pop(sheetContext);
          }
        },
      ),
    );
    if (!mounted) return;
    sources.cancelSwitch();
    _cancelSourceAttempt(true);
  }

  Future<void> _prepareSourceSwitch(
    Video candidate, {
    VodSource? automaticSource,
  }) async {
    final intent = _sourceSwitchIntent;
    bool current() => mounted && intent == _sourceSwitchIntent;
    final priorEpisode = episode;
    _sourceController!.switchMessage.value = '正在校验${priorEpisode.name}…';
    final match = matchSourceSwitchEpisodeResult(
      priorEpisode,
      candidate.episodes,
    );
    final target = match.episode;
    if (target == null) {
      final missing = match.outcome == SourceEpisodeMatchOutcome.missing;
      throw SourceSwitchFailure(
        missing
            ? SourceSwitchFailureReason.missingEpisode
            : SourceSwitchFailureReason.ambiguousEpisode,
        missing ? '缺少当前集，请尝试其他来源' : '集号不明确，请尝试其他来源',
      );
    }
    final selection = selectionFor(candidate, target);
    if (selection == null) throw const VideoDataException('当前集没有可用播放信息');
    final originalPosition = _sourcePosition;
    await _save().catchError((_) {});
    if (!current() || !_isAppForeground) {
      throw const VideoDataException('已取消切换');
    }
    _sourceSnapshot = _SourceSwitchSnapshot(
      priorEpisode,
      _selection,
      originalPosition,
      errorMessage,
      _compatibilityCandidate,
    );
    final detached = _detachPlayback();
    unawaited(_disposeDetachedPlayback(detached));
    _pendingVideo = candidate;
    episode = selection.episode;
    _selection = selection;
    _watchSkipPolicy(candidate.globalId);
    final ready = Completer<bool>();
    _sourceStart = ready;
    _sourceStartPosition = null;
    _sourceController!.switchMessage.value = '正在准备${priorEpisode.name}播放…';
    try {
      await _setup(sourceSwitchResume(originalPosition));
      if (!current()) throw const VideoDataException('已取消切换');
      final next = controller;
      if (failed || next == null || !next.value.isInitialized) {
        throw const VideoDataException('目标来源播放失败，请尝试其他来源');
      }
      _sourceStartPosition = next.value.position;
      final resumePoint = _sourcePosition;
      _sourceController!.switchMessage.value = '正在确认${priorEpisode.name}起播…';
      final started = await ready.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => false,
      );
      if (!current()) throw const VideoDataException('已取消切换');
      if (!started ||
          failed ||
          !_isAppForeground ||
          next.value.hasError ||
          next.value.isCompleted) {
        if (_isAppForeground && !failed) _finishPlaybackHealth(failed: true);
        throw const VideoDataException('目标来源播放失败或起播超时，请尝试其他来源');
      }
      final source = ref
          .read(vodSourceRegistryProvider)
          .value
          ?.findById(candidate.sourceId);
      if (source == null ||
          !source.enabled ||
          (automaticSource != null &&
              (_sourceHealthService.isOffline ||
                  !source.search ||
                  source.baseUri != automaticSource.baseUri))) {
        throw const VideoDataException('来源已不可用');
      }
      setState(() {
        _activeVideo = candidate;
        _sourceToRemember = automaticSource == null ? candidate.sourceId : null;
        _recoveryUsed = true;
        _recoveryError = null;
        _pendingVideo = null;
        _sourceSnapshot = null;
        _sourceStart = null;
        _sourceStartPosition = null;
      });
      _lastSourcePosition = _sourcePosition;
      _startPlaybackTimer();
      _scheduleControlsHide();
      unawaited(_save().catchError((_) {}));
      if (mounted && automaticSource != null) {
        _sourceController!.markActiveLoaded(candidate);
        final resumeText = resumePoint > Duration.zero
            ? '，已从 ${formatPlaybackTime(resumePoint)} 继续播放'
            : '';
        showAppToast(context, '已切换至${_recovery!.sourceName}$resumeText');
      } else if (mounted && originalPosition > Duration.zero) {
        showAppToast(context, '已切换来源，已尝试恢复原进度');
      }
    } catch (_) {
      if (current()) _cancelSourceAttempt(true);
      rethrow;
    }
  }

  @override
  void _cancelSourceAttempt(bool rebuild) {
    _sourceSwitchIntent++;
    final snapshot = _sourceSnapshot;
    if (_sourceStart?.isCompleted == false) _sourceStart!.complete(false);
    _sourceStart = null;
    _sourceStartPosition = null;
    if (snapshot == null) return;
    setupGeneration++;
    _startupWatchdog?.cancel();
    _startupTrace?.cancel();
    final detached = _detachPlayback();
    unawaited(_disposeDetachedPlayback(detached));
    _pendingVideo = null;
    _sourceSnapshot = null;
    episode = snapshot.episode;
    _selection = snapshot.selection;
    _lastSourcePosition = snapshot.position;
    failed = true;
    initializing = false;
    errorMessage = snapshot.error;
    _compatibilityCandidate = snapshot.compatibilityCandidate;
    if (mounted && rebuild) {
      _watchSkipPolicy(_activeVideo.globalId);
      setState(() {});
      unawaited(_syncWakelock());
    }
  }
}

part of '../player_page.dart';

/// 进度记忆与前台/后台生命周期：定时保存观看进度（含离线进度）、
/// 前后台切换时暂停/恢复播放、wakelock 同步与心跳。
mixin PlayerProgressPersistence on PlayerStateBase implements RouteAware {
  late final _pageObserver = ref.read(screenAwakeRouteObserverProvider);
  PageRoute<dynamic>? _observedPage;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 小窗与播放页之间会迁移同一个 State，每次换路由都要重新订阅。
    final route = ModalRoute.of(context);
    final page = route is PageRoute<dynamic> ? route : null;
    if (_observedPage == page) return;
    if (_observedPage != null) _pageObserver.unsubscribe(this);
    _observedPage = page;
    if (page != null) _pageObserver.subscribe(this, page);
  }

  @override
  void dispose() {
    if (_observedPage != null) _pageObserver.unsubscribe(this);
    super.dispose();
  }

  @override
  void didPush() {
    // 在播放器首帧前就可能收到通知，此时不能假定刚订阅的页面位于栈顶。
    final observer = _pageObserver;
    _pageVisible = observer is AppPageObserver && observer.currentPage != null
        ? observer.currentPage == _observedPage
        : _observedPage!.isCurrent;
    _syncPageVisibility();
  }

  @override
  void didPopNext() {
    _pageVisible = true;
    if (_inSmallWindow) return;
    PlayerWindows._prepareForPlayer(Navigator.of(context));
    // RouteObserver 先通知底页 didPopNext，再通知顶页 didPop。等顶页发出
    // pause 后再恢复，同时重新检查同一轮导航是否又盖住了当前页。
    scheduleMicrotask(_syncPageVisibility);
  }

  @override
  void didPushNext() {
    _pageVisible = false;
    _syncPageVisibility();
  }

  @override
  void didPop() => didPushNext();

  void _syncPageVisibility() {
    if (!mounted || _inSmallWindow) return;
    final state =
        _appLifecycle ??
        WidgetsBinding.instance.lifecycleState ??
        AppLifecycleState.resumed;
    if (_isAppForeground !=
        (_pageVisible && state == AppLifecycleState.resumed)) {
      _applyPlaybackLifecycle(state);
    }
  }

  /// 播放期定时任务：每 15 秒保存观看进度，并按当前播放位置重锚定预取窗口，
  /// 让预取始终维持在播放点前方一个窗口（seek 后也会在下一拍跟上）。
  @override
  void _startPlaybackTimer() {
    saveTimer?.cancel();
    if (!_isAppForeground || controller?.value.isPlaying != true) return;
    saveTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _onPlaybackTick(),
    );
  }

  void _onPlaybackTick() {
    if (!_isAppForeground || controller?.value.isPlaying != true) return;
    unawaited(_save());
    final current = controller;
    if (current != null && current.value.isInitialized) {
      _activeSession?.prefetcher?.updatePosition(current.value.position);
    }
  }

  @override
  Future<void> _save() async {
    final current = controller;
    if (_pendingVideo != null || current == null || isSeeking) {
      return;
    }
    // Native error events may clear position and duration before we can
    // persist the last valid frame. Never replace a resume record with 0/0.
    final interrupted = current.value.hasError;
    if (interrupted
        ? _observedDuration <= Duration.zero
        : !current.value.isInitialized) {
      return;
    }
    final positionMs = _sourcePosition.inMilliseconds;
    final durationMs =
        _activeSession?.originalDurationMs ??
        (interrupted ? _observedDuration : current.value.duration)
            .inMilliseconds;
    final progress = PlaybackProgress.normalize(
      positionMs: positionMs,
      durationMs: durationMs,
    );
    final record = WatchRecord(
      video: _video.copyWith(episodes: const []),
      episodeId: episode.id,
      episodeName: episode.name,
      positionMs: progress.positionMs,
      durationMs: progress.durationMs,
      updatedAt: DateTime.now(),
      completed: progress.completed,
      playbackLineIdentity: _selection?.playbackLineIdentity ?? '',
      episodeIdentity: _selection?.episodeIdentity ?? '',
      filterVersion: _activeSession?.filterVersion ?? 0,
      timelineVersion: _activeSession?.timelineVersion ?? 0,
      manifestFingerprint: _activeSession?.manifestFingerprint,
    );
    await historyRepository.save(record);
    final key = offlineProgressKey(
      sourceId: record.video.sourceId,
      sourceVideoId: record.video.sourceVideoId,
      playbackLineIdentity: record.playbackLineIdentity,
      episodeIdentity: record.episodeIdentity,
    );
    if (widget.offlineOnly ||
        _downloadedEpisodes[key]?.matchesWatchRecord(record) == true) {
      await offlineProgressRepository.saveWatchRecord(record);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appLifecycle = state;
    // Android 画中画仍可见时是 inactive，iOS 则会进入 paused。
    if (_systemPip &&
        state != AppLifecycleState.detached &&
        (defaultTargetPlatform == TargetPlatform.iOS ||
            state == AppLifecycleState.inactive ||
            state == AppLifecycleState.resumed)) {
      if (!_isAppForeground) _applyPlaybackLifecycle(AppLifecycleState.resumed);
      return;
    }
    _applyPlaybackLifecycle(state);
  }

  @override
  void _applyPlaybackLifecycle(AppLifecycleState state) {
    if (_pipSuspended ||
        state != AppLifecycleState.resumed ||
        (!_inSmallWindow && !_pageVisible)) {
      if (!_isAppForeground) return;
      _isAppForeground = false;
      _stopRecovery();
      _sourceController?.cancelSwitch();
      _cancelSourceAttempt(true);
      _suspendSkipForBackground();
      final generation = ++_lifecycleGeneration;
      // play 已发给平台但倍速设置尚未返回时，控制器还没有正式安装。
      final current = controller ?? _startingController;
      _stopSpeedBoost(current);
      saveTimer?.cancel();
      saveTimer = null;
      controlsTimer?.cancel();
      _activeSession?.prefetcher?.pause();
      // 缓冲时 isPlaying 可能为 false，仍需撤销原生播放器的待播放请求。
      if (current != null && current.value.isInitialized) {
        unawaited(() async {
          try {
            await current.pause();
          } catch (_) {}
          if (!mounted || !identical(controller, current)) return;
          if (generation != _lifecycleGeneration &&
              _isAppForeground &&
              _playbackDesired) {
            await _resumePlayback(current);
          } else {
            await _syncWakelock();
          }
        }());
      } else {
        unawaited(_syncWakelock());
      }
      unawaited(_save());
    } else {
      _isAppForeground = true;
      _lifecycleGeneration++;
      final prefetcher = _activeSession?.prefetcher;
      final current = controller;
      if (_playbackDesired && prefetcher != null && current != null) {
        prefetcher.resume();
        unawaited(prefetcher.updatePosition(current.value.position));
      } else {
        prefetcher?.pause();
      }
      if (_playbackDesired &&
          current != null &&
          current.value.isInitialized &&
          !current.value.isCompleted) {
        unawaited(_resumePlayback(current));
      } else {
        // The OS can release a wakelock while the app is inactive.
        unawaited(_syncWakelock());
      }
    }
  }

  /// Keeps the screen awake only while this page is actively playing.
  /// Wakelocks may be released by the OS, so this is called at playback and
  /// lifecycle transitions instead of only during setup.
  @override
  Future<void> _syncWakelock() async {
    final shouldKeepAwake =
        mounted &&
        _isAppForeground &&
        !failed &&
        _playbackDesired &&
        controller?.value.isInitialized == true &&
        controller?.value.isCompleted != true;
    await screenAwakeController.setRequested(screenAwakeOwner, shouldKeepAwake);
  }
}

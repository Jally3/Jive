part of '../player_page.dart';

/// 路由与 OverlayEntry 在同一帧交接带 GlobalKey 的子树，保留整个播放会话。
class _PlayerRoute extends MaterialPageRoute<PlayerExitResult> {
  _PlayerRoute(this.player) : super(builder: (_) => player.child);

  final KeyedSubtree player;
  final released = ValueNotifier(false);

  @override
  Duration get reverseTransitionDuration =>
      released.value ? Duration.zero : super.reverseTransitionDuration;

  @override
  Widget buildContent(BuildContext context) => ValueListenableBuilder(
    valueListenable: released,
    builder: (_, detached, _) => detached ? const SizedBox.shrink() : player,
  );

  @override
  void dispose() {
    released.dispose();
    super.dispose();
  }
}

final _floatingPlayers = Expando<PlayerWindows>();

enum _WindowMode { mini, system }

mixin PlayerWindows on PlayerControlsState, PlayerScreenGestures {
  static const _pipChannel = MethodChannel('jive/picture_in_picture');
  static PlayerWindows? _pipOwner;
  static bool _enteringPip = false;

  // 新点播和返回已有播放页都要先交接。系统画中画仍由原会话处理 exit，
  // 不能在此 stop 或移除通道回调。
  static void _prepareForPlayer(NavigatorState navigator) {
    _floatingPlayers[navigator]?._closeMini();
    final pip = _pipOwner;
    if (pip == null || pip._pipSuspended) return;
    pip._pipSuspended = true;
    pip._applyPlaybackLifecycle(AppLifecycleState.paused);
    pip._syncPipAction();
  }

  @override
  bool get _systemPip => identical(_pipOwner, this);

  final _surfaceKey = GlobalKey();
  OverlayEntry? _miniEntry;
  NavigatorState? _miniNavigator;
  KeyedSubtree? _miniContent;
  final _miniPlacement = MiniPlayerPlacement();
  bool _shrinking = false;

  @override
  bool get _inSmallWindow => _systemPip || _miniEntry != null;

  bool get _canWindow =>
      !_isTv &&
      !initializing &&
      !failed &&
      _pendingVideo == null &&
      _recovery == null &&
      controller?.value.isInitialized == true;

  Widget _windowMenu() => PopupMenuButton<_WindowMode>(
    tooltip: '小窗播放',
    icon: const Icon(Icons.picture_in_picture_alt_outlined),
    onOpened: () => controlsTimer?.cancel(),
    onCanceled: _scheduleControlsHide,
    onSelected: (mode) {
      if (!_canWindow ||
          _savedBeforePop ||
          _systemPip ||
          _shrinking ||
          isSeeking ||
          seekCommitting.value ||
          _outroSecondsLeft != null ||
          _outroAwaitingDecision ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      _stopSpeedBoost(controller);
      switch (mode) {
        case _WindowMode.mini:
          unawaited(_minimize());
        case _WindowMode.system:
          unawaited(_startPip());
      }
    },
    itemBuilder: (_) => [
      if (ModalRoute.of(context) is _PlayerRoute)
        const PopupMenuItem(value: _WindowMode.mini, child: Text('应用内小窗')),
      const PopupMenuItem(value: _WindowMode.system, child: Text('系统画中画')),
    ],
  );

  Future<void> _minimize() async {
    final route = ModalRoute.of(context);
    if (route is! _PlayerRoute || _fullScreenTransitionInFlight) return;
    _shrinking = true;
    if (fullScreen) await _toggleFullScreen();
    _shrinking = false;
    if (!mounted ||
        !route.isCurrent ||
        _savedBeforePop ||
        _outroSecondsLeft != null ||
        _outroAwaitingDecision ||
        fullScreen ||
        !_canWindow) {
      return;
    }
    final navigator = Navigator.of(context);
    _floatingPlayers[navigator]?._closeMini();
    unawaited(_save().catchError((_) {}));
    unawaited(_resetScreenBrightness());
    final content = route.player;
    _miniContent = content;
    _miniNavigator = navigator;
    _floatingPlayers[navigator] = this;
    final entry = OverlayEntry(builder: (_) => content);
    setState(() => _miniEntry = entry);
    // 弹出菜单的退场动画可能让旧路由多保留几帧，先明确移走它的子树。
    route.released.value = true;
    navigator.overlay!.insert(entry);
    // pop 保留底页的 didPopNext 通知，已交接的路由无需退场动画。
    navigator.pop<PlayerExitResult>(
      PlayerExitResult(video: _activeVideo, episode: episode),
    );
    _showControls();
  }

  void _removeMini() {
    final navigator = _miniNavigator;
    if (navigator != null && _floatingPlayers[navigator] == this) {
      _floatingPlayers[navigator] = null;
    }
    _miniEntry
      ?..remove()
      ..dispose();
    _miniEntry = null;
    _miniNavigator = null;
    _miniContent = null;
  }

  void _closeMini() {
    if (_miniEntry == null) return;
    _playbackDesired = false;
    final current = controller ?? _startingController;
    unawaited(current?.pause().catchError((_) {}));
    _removeMini(); // 本帧结束后由 PlayerPage.dispose 保存进度并释放资源。
  }

  void _restoreMini() {
    final navigator = _miniNavigator;
    final content = _miniContent;
    if (navigator == null || content == null) return;
    _removeMini();
    navigator.push(_PlayerRoute(content));
    _showControls();
    unawaited(_loadInitialScreenBrightness());
  }

  Widget _videoOnly() {
    final current = controller;
    if (failed) return const Icon(Icons.error_outline, color: Colors.white);
    if (initializing || current == null || !current.value.isInitialized) {
      return const CircularProgressIndicator();
    }
    return AspectRatio(
      aspectRatio: current.value.aspectRatio,
      child: VideoPlayer(current),
    );
  }

  Widget _miniPlayer() {
    final current = controller;
    return MiniPlayerWindow(
      placement: _miniPlacement,
      portrait: _isPortraitVideo,
      video: _videoOnly(),
      onTap: _toggleControls,
      controls: controlsVisible || failed || initializing
          ? Flex(
              direction: _isPortraitVideo ? Axis.vertical : Axis.horizontal,
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '还原播放器',
                  onPressed: _restoreMini,
                  color: Colors.white,
                  icon: const Icon(Icons.open_in_full),
                ),
                if (current != null && !failed && !initializing)
                  ValueListenableBuilder(
                    valueListenable: current,
                    builder: (_, value, _) => IconButton(
                      tooltip: value.isPlaying ? '暂停' : '播放',
                      onPressed: _togglePlayback,
                      color: Colors.white,
                      icon: Icon(
                        value.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                    ),
                  ),
                IconButton(
                  tooltip: '关闭小窗',
                  onPressed: _closeMini,
                  color: Colors.white,
                  icon: const Icon(Icons.close),
                ),
              ],
            )
          : null,
    );
  }

  Widget _pipSurface() => PopScope(
    canPop: false,
    child: Material(
      color: Colors.black,
      child: Center(
        child: defaultTargetPlatform == TargetPlatform.iOS
            ? TextButton.icon(
                onPressed: _stopPip,
                icon: const Icon(Icons.open_in_full),
                label: const Text('返回播放器'),
              )
            : _videoOnly(),
      ),
    ),
  );

  void _claimPip() {
    assert(_pipOwner == null);
    setState(() => _pipOwner = this);
    _pipChannel.setMethodCallHandler(_onPipEvent);
    controlsTimer?.cancel();
    unawaited(_save().catchError((_) {}));
  }

  void _releasePip() {
    if (!_systemPip) return;
    _pipChannel.setMethodCallHandler(null);
    _pipOwner = null;
    _pipSuspended = false;
  }

  Future<void> _startPip() async {
    final current = controller!;
    final box = _surfaceKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final origin = box.localToGlobal(Offset.zero);
    final rect = origin & box.size;
    final occupied = _pipOwner != null;
    if (_enteringPip ||
        (occupied && defaultTargetPlatform != TargetPlatform.iOS)) {
      _showControls();
      showAppToast(context, '已有播放器正在使用系统画中画');
      return;
    }
    // iOS 由 AVKit 桥接层裁决重复申请。已有会话时不改动它的回调、界面或播放权限。
    // 通道空闲时先接管，避免 enter 返回前收到失焦或退出事件。
    if (!occupied) _claimPip();
    _enteringPip = true;
    bool entered = false;
    var message = '暂时无法开启系统画中画，请检查设备支持和系统权限';
    try {
      entered =
          await _pipChannel
              .invokeMethod<bool>('enter', {
                'ratio': current.value.aspectRatio,
                'playing': _pipPlaying,
                'x': rect.left,
                'y': rect.top,
                'width': rect.width,
                'height': rect.height,
              })
              .timeout(const Duration(seconds: 5)) ??
          false;
    } on PlatformException catch (error) {
      if (error.code == 'unsupported') message = '设备不支持系统画中画，可选择应用内小窗';
    } on MissingPluginException {
      message = '设备不支持系统画中画，可选择应用内小窗';
    } on TimeoutException {
      unawaited(_stopPip());
    } finally {
      _enteringPip = false;
    }
    if (!mounted) return;
    if (occupied) {
      if (entered && _pipOwner == null) {
        _claimPip();
      } else {
        _showControls();
        showAppToast(context, '已有播放器正在使用系统画中画');
      }
      return;
    }
    if (!_systemPip || entered) return;
    _finishPip();
    showAppToast(context, message);
  }

  Future<void> _onPipEvent(MethodCall call) async {
    if (!mounted || !_systemPip) return;
    switch (call.method) {
      case 'exit':
        if (defaultTargetPlatform == TargetPlatform.iOS) {
          await _refreshPipPosition();
          if (!mounted || !_systemPip) return;
        }
        if (call.arguments is bool) _playbackDesired = call.arguments as bool;
        _finishPip();
      case 'toggle':
        if (_pipSuspended || failed || initializing) return;
        await _togglePlayback();
        if (mounted) _syncPipAction();
    }
  }

  // AVKit 可在 Dart 侧暂停轮询后继续播放或跳转。退出前读一次原生位置，
  // 让进度条、历史记录和 HLS 时间轴映射共用同一位置，避免额外 seek。
  Future<void> _refreshPipPosition() async {
    final current = controller;
    if (current == null || !current.value.isInitialized) return;
    Duration? position;
    try {
      position = await current.position.timeout(const Duration(seconds: 1));
    } catch (_) {
      return; // 平台读取失败时保留最后一次有效进度。
    }
    if (!mounted ||
        !_systemPip ||
        !identical(current, controller) ||
        position == null ||
        position.isNegative) {
      return;
    }
    final value = current.value;
    if (!value.isInitialized || value.duration <= Duration.zero) return;
    final completed = position >= value.duration;
    current.value = value.copyWith(
      position: completed ? value.duration : position,
      isCompleted: completed,
    );
  }

  @override
  void _syncPipAction() {
    if (!_systemPip || defaultTargetPlatform != TargetPlatform.android) return;
    unawaited(
      _pipChannel.invokeMethod<void>('playing', _pipPlaying).catchError((_) {}),
    );
  }

  void _finishPip() {
    if (!_systemPip) return;
    setState(_releasePip);
    if (_pageVisible) _prepareForPlayer(Navigator.of(context));
    final lifecycle =
        _appLifecycle ??
        WidgetsBinding.instance.lifecycleState ??
        AppLifecycleState.resumed;
    if (!_pageVisible ||
        !_isAppForeground ||
        lifecycle != AppLifecycleState.resumed) {
      _applyPlaybackLifecycle(lifecycle);
    } else if (_playbackDesired &&
        defaultTargetPlatform == TargetPlatform.iOS) {
      // 从系统控件恢复播放时也重启 video_player 的进度轮询。
      unawaited(_save().catchError((_) {}));
      _applyPlaybackLifecycle(AppLifecycleState.resumed);
    } else if (!_playbackDesired) {
      saveTimer?.cancel();
      _activeSession?.prefetcher?.pause();
      unawaited(_save().catchError((_) {}));
      unawaited(controller?.pause().catchError((_) {}));
      unawaited(_syncWakelock());
    }
    _showControls();
  }

  Future<void> _stopPip() async {
    if (!_systemPip) return;
    try {
      await _pipChannel.invokeMethod<void>('stop');
    } catch (_) {}
  }

  void _disposeWindows() {
    if (_systemPip) {
      unawaited(_stopPip());
      _releasePip();
    }
    final navigator = _miniNavigator;
    if (navigator != null && _floatingPlayers[navigator] == this) {
      _floatingPlayers[navigator] = null;
    }
  }
}

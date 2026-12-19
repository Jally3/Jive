part of '../player_page.dart';

/// 控制栏显隐、屏幕锁、TV 遥控器、macOS 快捷键与全屏/系统 UI。
mixin PlayerControlsState on PlayerStateBase {
  @override
  void _showControls() {
    if (_screenLocked) return;
    controlsTimer?.cancel();
    if (mounted) setState(() => controlsVisible = true);
    _scheduleControlsHide();
  }

  void _toggleControls() {
    if (_screenLocked || _popupMenuOpen) return;
    controlsTimer?.cancel();
    setState(() {
      controlsVisible = !controlsVisible;
      if (!controlsVisible) volumeSliderVisible = false;
    });
    if (controlsVisible) _scheduleControlsHide();
  }

  @override
  void _scheduleControlsHide() {
    controlsTimer?.cancel();
    final value = controller?.value;
    if (_screenLocked ||
        value == null ||
        !value.isInitialized ||
        failed ||
        isSeeking ||
        _popupMenuOpen ||
        (_isTv && !value.isPlaying)) {
      return;
    }
    controlsTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && !_popupMenuOpen && !_screenLocked) {
        _hideControls();
      }
    });
  }

  bool get _popupMenuOpen => _episodeMenuOpen || _speedMenuOpen;

  void _toggleScreenLock() {
    final next = !_screenLocked;
    controlsTimer?.cancel();
    _lockButtonTimer?.cancel();
    _stopSpeedBoost(controller);
    setState(() {
      _screenLocked = next;
      _lockButtonVisible = true;
      controlsVisible = !next;
      volumeSliderVisible = false;
    });
    unawaited(HapticFeedback.lightImpact());
    if (next) {
      _scheduleLockButtonHide();
    } else {
      _scheduleControlsHide();
    }
  }

  void _toggleLockedControls() {
    if (!_screenLocked) return;
    _lockButtonTimer?.cancel();
    setState(() => _lockButtonVisible = !_lockButtonVisible);
    if (_lockButtonVisible) _scheduleLockButtonHide();
  }

  void _scheduleLockButtonHide() {
    _lockButtonTimer?.cancel();
    if (!_screenLocked || !_lockButtonVisible) return;
    _lockButtonTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _screenLocked) {
        setState(() => _lockButtonVisible = false);
      }
    });
  }

  void _unlockScreenForLayoutChange() {
    if (!_screenLocked) return;
    _lockButtonTimer?.cancel();
    _stopSpeedBoost(controller);
    setState(() {
      _screenLocked = false;
      _lockButtonVisible = true;
      controlsVisible = true;
    });
    _scheduleControlsHide();
  }

  /// 收起控制条（遥控器下/返回键，也是自动隐藏计时器的收尾）。
  /// 收回即将隐藏的按钮焦点，让遥控器和键盘继续控制播放。
  void _hideControls() {
    controlsTimer?.cancel();
    if (!controlsVisible) return;
    setState(() {
      controlsVisible = false;
      volumeSliderVisible = false;
    });
    if (_isTv || (_isMacOS && _playerFocusNode.hasFocus)) {
      _playerFocusNode.requestFocus();
    }
  }

  bool get _isMacOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  bool get _canUseMacShortcuts {
    final keyboard = HardwareKeyboard.instance;
    return _playerFocusNode.hasPrimaryFocus &&
        _isAppForeground &&
        !_screenLocked &&
        !_popupMenuOpen &&
        !initializing &&
        !failed &&
        !isSeeking &&
        !seekCommitting.value &&
        controller?.value.isInitialized == true &&
        !keyboard.isMetaPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isShiftPressed;
  }

  void _cancelRightKeyHold() {
    if (_rightKeyHold == null) return;
    _stopSpeedBoost(controller);
    _scheduleControlsHide();
  }

  KeyEventResult _handleMacKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    // 先处理松键，即使中途按下修饰键，也要恢复原速。
    if (key == LogicalKeyboardKey.arrowRight &&
        event is KeyUpEvent &&
        _rightKeyHold != null) {
      final shortPress = _rightKeyHold!.isActive;
      _cancelRightKeyHold();
      if (shortPress && !event.synthesized && _canUseMacShortcuts) {
        _seekByKey(const Duration(seconds: 15));
      }
      return KeyEventResult.handled;
    }
    if (event.synthesized ||
        !_canUseMacShortcuts ||
        (key != LogicalKeyboardKey.space &&
            key != LogicalKeyboardKey.arrowLeft &&
            key != LogicalKeyboardKey.arrowRight)) {
      return KeyEventResult.ignored;
    }
    // 吞掉系统自动连发，避免重复切换播放或触发默认焦点导航。
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    if (key == LogicalKeyboardKey.space) {
      _cancelRightKeyHold();
      unawaited(_togglePlayback());
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _cancelRightKeyHold();
      _seekByKey(const Duration(seconds: -15));
    } else if (!controller!.value.isPlaying) {
      _seekByKey(const Duration(seconds: 15));
    } else if (!speedBoosting.value) {
      // 播放时等松键再快进，长按只临时加速。计时器触发后保留到松键。
      _rightKeyHold = Timer(const Duration(milliseconds: 400), () {
        if (_canUseMacShortcuts) _startSpeedBoost();
      });
    }
    return KeyEventResult.handled;
  }

  /// TV 遥控器/D-pad 按键映射（仅 TV 生效，手机端不拦截任何按键）：
  /// - OK/确定：控制条隐藏时先唤出，否则播放/暂停；
  /// - 左/右：以当前位置快退/快进 10 秒；
  /// - 上/下：唤出/收起控制条；
  /// - 返回：控制条显示时先收起，否则走与 PopScope 一致的退出逻辑；
  /// - 菜单键：打开选集菜单（单集没有选集入口时打开倍速菜单）。
  KeyEventResult _handleRemoteKeyEvent(FocusNode node, KeyEvent event) {
    if (_recovery != null) return KeyEventResult.ignored;
    if (!_isTv || event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // 返回/菜单/上下不依赖焦点位置：焦点在控制条按钮上时同样生效。
    if (key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      if (controlsVisible) {
        _hideControls();
        return KeyEventResult.handled;
      }
      if (fullScreen) {
        unawaited(_toggleFullScreen());
      } else {
        unawaited(_saveAndPop());
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.contextMenu) {
      _openEpisodeMenuFromRemote();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (!failed && !initializing) _showControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _hideControls();
      return KeyEventResult.handled;
    }
    // OK 与左右仅在焦点停留在播放层时接管；焦点移到控制条按钮等控件上时
    // 交还默认的焦点导航与控件激活，不抢焦点。
    if (FocusManager.instance.primaryFocus != _playerFocusNode) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA) {
      if (!controlsVisible) {
        if (!failed && !initializing) _showControls();
      } else {
        unawaited(_togglePlayback());
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekByKey(const Duration(seconds: -10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekByKey(const Duration(seconds: 10));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 遥控器与键盘都复用进度条的跳转、边界裁剪与播放状态恢复。
  void _seekByKey(Duration delta) {
    final current = controller;
    if (current != null) _seekToAbsolute(current.value.position + delta);
  }

  /// 遥控器菜单键：唤出控制条并直接打开选集菜单；
  /// 单集没有选集入口时退化为倍速菜单。
  void _openEpisodeMenuFromRemote() {
    if (failed || initializing) return;
    _showControls();
    final episodeMenu = _episodeMenuKey.currentState;
    if (episodeMenu != null) {
      episodeMenu.showButtonMenu();
    } else {
      _speedMenuKey.currentState?.showButtonMenu();
    }
  }

  Future<void> _showPlaybackStatusDetails() async {
    if (!mounted || playbackStatus.mode == PlaybackMode.preparing) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF202124),
      builder: (context) => ValueListenableBuilder<PlaybackStatus>(
        valueListenable: _playbackStatus,
        builder: (context, status, _) {
          final report = _activeSession?.adFilterReport;
          return PlaybackStatusDetails(
            status: status,
            adFilterStatus: report?.statusText,
            adFilterDebug: kDebugMode
                ? report?.debugLines ?? const []
                : const [],
          );
        },
      ),
    );
  }

  Future<void> _toggleFullScreen() async {
    if (!mounted) return;
    if (_fullScreenTransitionInFlight) {
      _fullScreenToggleQueued = !_fullScreenToggleQueued;
      return;
    }
    final previous = fullScreen;
    final target = !previous;
    _fullScreenTransitionInFlight = true;
    if (!target) {
      _lockButtonTimer?.cancel();
      _stopSpeedBoost(controller);
    }
    setState(() {
      fullScreen = target;
      if (!target) {
        _screenLocked = false;
        _lockButtonVisible = true;
        controlsVisible = true;
      }
    });
    final transition = _applyFullScreenSystemUi(target);
    _systemUiTransition = transition;
    try {
      await transition;
    } catch (_) {
      if (mounted) {
        setState(() => fullScreen = previous);
        try {
          final rollback = _applyFullScreenSystemUi(previous);
          _systemUiTransition = rollback;
          await rollback;
        } catch (_) {}
      }
    } finally {
      _fullScreenTransitionInFlight = false;
      if (_fullScreenToggleQueued && mounted) {
        _fullScreenToggleQueued = false;
        unawaited(_toggleFullScreen());
      }
    }
  }

  @override
  bool get _isPortraitVideo {
    final ratio = controller?.value.aspectRatio ?? 0;
    return ratio > 0 && ratio < 1;
  }

  bool _overlayLayoutOf(BuildContext context) =>
      fullScreen || MediaQuery.orientationOf(context) == Orientation.landscape;

  @override
  Future<void> _syncFullScreenOrientation() async {
    if (!mounted || !fullScreen) return;
    if (_isPortraitVideo == _fullScreenLockedPortrait) return;
    final transition = _applyFullScreenSystemUi(true);
    _systemUiTransition = transition;
    try {
      await transition;
    } catch (_) {}
  }

  Future<void> _applyFullScreenSystemUi(bool enabled) async {
    // 电视面板固定横屏：竖屏视频也不请求竖屏方向。
    final isTv = ref
        .read(isTvProvider)
        .maybeWhen(data: (v) => v, orElse: () => false);
    if (mounted) {
      _lockPortraitOnExit =
          !isTv && MediaQuery.sizeOf(context).shortestSide < 600;
    }
    final portraitVideo = _isPortraitVideo && !isTv;
    // 双横屏方向由系统随姿态切换（Android 为 userLandscape），遵循系统
    // 旋转锁；不要改成单方向锁定或用传感器强制覆盖用户的旋转偏好。
    await SystemChrome.setPreferredOrientations(
      enabled
          ? (portraitVideo
                ? const [DeviceOrientation.portraitUp]
                : const [
                    DeviceOrientation.landscapeLeft,
                    DeviceOrientation.landscapeRight,
                  ])
          : _idlePreferredOrientations(),
    );
    _fullScreenLockedPortrait = enabled && portraitVideo;
    await SystemChrome.setEnabledSystemUIMode(
      enabled ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
  }

  List<DeviceOrientation> _idlePreferredOrientations() => _lockPortraitOnExit
      ? const [DeviceOrientation.portraitUp]
      : DeviceOrientation.values;
}

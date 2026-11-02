part of '../player_page.dart';

/// Session-owned skip transactions. Notices survive layout changes, never a
/// controller replacement, and cannot be displaced by unrelated global toasts.
mixin PlayerSkipActions on PlayerStateBase {
  String get _skipSessionKey =>
      '${_video.globalId}|${_selection?.playbackLineIdentity}|'
      '${_selection?.episodeIdentity ?? episode.identity}';

  void _showSettingUndo(SkipPolicyEdit edit) {
    _settingNoticeTimer?.cancel();
    setState(() => _settingUndoEdit = edit);
    _settingNoticeTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && identical(_settingUndoEdit, edit)) {
        setState(() => _settingUndoEdit = null);
      }
    });
  }

  Future<void> _undoSkipSetting() async {
    final edit = _settingUndoEdit;
    if (edit == null) return;
    try {
      final undone = await ref
          .read(skipPolicyProvider(_video.globalId).notifier)
          .undo(edit);
      if (mounted) {
        setState(() => _settingUndoEdit = null);
        if (!undone) showAppToast(context, '设置已更新，无法撤销之前的修改');
      }
    } catch (_) {
      if (mounted) showAppToast(context, '撤销失败，请重试');
    }
  }

  @override
  bool _skipFitsDuration(Duration duration) =>
      duration > Duration.zero &&
      _skipPolicy.introSeconds + _skipPolicy.outroSeconds <
          duration.inMilliseconds / 1000 - 2;

  @override
  void _invalidateSkipActions() {
    _skipNoticeTimer?.cancel();
    _outroTimer?.cancel();
    _introUndoPosition = null;
    _skipNotice = null;
    _outroSecondsLeft = null;
    _outroAwaitingDecision = false;
    _skipActionRevision++;
  }

  @override
  void _manualSkipSeek(Duration target) {
    if (_automaticSkipSeek) return;
    _invalidateSkipActions();
    if (target < Duration(seconds: _skipPolicy.introSeconds)) {
      _introSuppressed.add(_skipSessionKey);
      _introSkipped = true;
    }
    final duration = controller?.value.duration ?? Duration.zero;
    if (duration > Duration.zero &&
        duration - target <= Duration(seconds: _skipPolicy.outroSeconds)) {
      _outroSuppressed.add(_skipSessionKey);
      _outroSkipped = true;
    }
    if (mounted) setState(() {});
  }

  @override
  void _showIntroUndo(Duration position) {
    _skipNoticeTimer?.cancel();
    final generation = setupGeneration;
    _introUndoPosition = position;
    _skipNotice = '已跳过片头';
    final revision = ++_skipActionRevision;
    setState(() {});
    _skipNoticeTimer = Timer(const Duration(seconds: 8), () {
      if (!mounted ||
          generation != setupGeneration ||
          revision != _skipActionRevision) {
        return;
      }
      setState(() {
        _introUndoPosition = null;
        _skipNotice = null;
      });
    });
  }

  Future<void> _undoIntro() async {
    final position = _introUndoPosition;
    if (position == null || controller == null) return;
    _introSuppressed.add(_skipSessionKey);
    _introSkipped = true;
    // The shared seek path captures the latest user play/pause intent.
    _invalidateSkipActions();
    setState(() {});
    _seekToAbsolute(position, automatic: true);
  }

  @override
  void _cancelOutro({bool resume = false}) {
    final pending = _outroSecondsLeft != null || _outroAwaitingDecision;
    final wasPlaying = _outroWasPlaying;
    _outroTimer?.cancel();
    _outroSecondsLeft = null;
    _outroAwaitingDecision = false;
    if (pending) {
      _outroSuppressed.add(_skipSessionKey);
      _outroSkipped = true;
    }
    _skipActionRevision++;
    if (mounted) setState(() {});
    if (pending && resume && wasPlaying && _isAppForeground) {
      _playbackDesired = true;
      unawaited(_resumePlayback());
    }
  }

  @override
  void _suspendSkipForBackground() {
    _skipNoticeTimer?.cancel();
    _introUndoPosition = null;
    _skipNotice = null;
    if (_outroSecondsLeft != null) {
      _outroTimer?.cancel();
      _outroSecondsLeft = null;
      _outroAwaitingDecision = true;
      _playbackDesired = false;
    }
    if (mounted) setState(() {});
  }

  @override
  Future<void> _beginOutroCountdown() async {
    final current = controller;
    if (current == null || !_isAppForeground || failed || initializing) return;
    _invalidateSkipActions();
    final generation = setupGeneration;
    final revision = _skipActionRevision;
    _outroWasPlaying = _playbackDesired;
    _stopSpeedBoost(current);
    // The automatic pause does not overwrite the user's playback intent.
    _outroSecondsLeft = 5;
    _outroSkipped = true;
    _showControls();
    try {
      await current.pause();
    } catch (_) {
      _cancelOutro();
      if (mounted) showAppToast(context, '暂停失败，已取消跳过片尾');
      return;
    }
    if (!mounted ||
        generation != setupGeneration ||
        revision != _skipActionRevision ||
        !identical(controller, current) ||
        !_isAppForeground) {
      return;
    }
    setState(() {});
    _outroTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted ||
          generation != setupGeneration ||
          revision != _skipActionRevision ||
          !identical(controller, current) ||
          !_isAppForeground ||
          failed) {
        timer.cancel();
        return;
      }
      final remaining = (_outroSecondsLeft ?? 1) - 1;
      setState(() => _outroSecondsLeft = remaining);
      if (remaining == 0) {
        timer.cancel();
        if (!_skipFitsDuration(current.value.duration)) {
          _cancelOutro();
          return;
        }
        _outroSecondsLeft = null;
        _completionHandled = true;
        _skipOutro();
      }
    });
  }

  Widget _skipActionOverlay() {
    final pending = _outroSecondsLeft != null;
    final backgroundChoice = _outroAwaitingDecision;
    if (!pending &&
        !backgroundChoice &&
        _introUndoPosition == null &&
        _settingUndoEdit == null) {
      return const SizedBox.shrink();
    }
    final autoNext = ref.watch(autoPlayNextProvider).value ?? true;
    final next = autoNext && _adjacentEpisode(1) != null;
    return Positioned(
      left: 12,
      right: 12,
      top: 48,
      child: Align(
        alignment: Alignment.topCenter,
        child: Material(
          key: pending ? const ValueKey('player-outro-pending') : null,
          color: context.appColors.elevated,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.center,
              children: [
                Text(
                  backgroundChoice
                      ? '片尾跳过已暂停'
                      : pending
                      ? '$_outroSecondsLeft 秒后${next ? '播放下一集' : '结束本集'}'
                      : _introUndoPosition != null
                      ? _skipNotice ?? ''
                      : '已设置${_settingUndoEdit!.isIntro ? '片头' : '片尾'} ${_settingUndoEdit!.seconds} 秒',
                ),
                if (backgroundChoice)
                  TextButton(
                    onPressed: () {
                      _outroAwaitingDecision = false;
                      _playbackDesired = _outroWasPlaying;
                      unawaited(_beginOutroCountdown());
                    },
                    child: const Text('继续跳过'),
                  ),
                TextButton(
                  key: const ValueKey('player-skip-undo'),
                  onPressed: pending || backgroundChoice
                      ? () => _cancelOutro(resume: true)
                      : _introUndoPosition != null
                      ? _undoIntro
                      : _undoSkipSetting,
                  child: Text(backgroundChoice ? '看完片尾' : '撤销'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showSkipSettings() async {
    controlsTimer?.cancel();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('跳过设置'),
              const SizedBox(height: 16),
              SkipSettingsBlock(
                videoGlobalId: _video.globalId,
                duration: controller?.value.duration,
                onMarkCurrentPosition: _markCurrentSkipPosition,
                onSaved: _showSettingUndo,
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted) _scheduleControlsHide();
  }

  Future<void> _markCurrentSkipPosition(bool isIntro) async {
    final current = controller;
    if (current == null ||
        !current.value.isInitialized ||
        failed ||
        initializing ||
        isSeeking ||
        seekCommitting.value) {
      return;
    }
    final generation = setupGeneration;
    final position = current.value.position;
    final duration = current.value.duration;
    final seconds =
        ((isIntro ? position : duration - position).inMilliseconds / 1000)
            .round();
    final updated = SkipPolicy(
      introSeconds: isIntro ? seconds : _skipPolicy.introSeconds,
      outroSeconds: isIntro ? _skipPolicy.outroSeconds : seconds,
    );
    if (seconds < 1 ||
        seconds > 600 ||
        updated.introSeconds + updated.outroSeconds >= duration.inSeconds - 2) {
      showAppToast(context, '当前位置无法作为跳过边界，请检查时长与另一项设置');
      return;
    }
    _cancelOutro();
    _stopSpeedBoost(current);
    final wasPlaying = _playbackDesired;
    final intentRevision = _userPlaybackRevision;
    await current.pause();
    if (!mounted || generation != setupGeneration) return;
    String? saveError;
    bool saving = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(isIntro ? '设置片头结束' : '设置片尾开始'),
          content: Text(
            '当前位置 ${formatPlaybackTime(position)}，跳过 $seconds 秒。\n'
            '将对本来源这部影片的各集使用。'
            '${saveError == null ? '' : '\n$saveError'}',
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (!mounted ||
                          generation != setupGeneration ||
                          !identical(controller, current) ||
                          current.value.duration != duration) {
                        Navigator.pop(dialogContext);
                        return;
                      }
                      update(() {
                        saving = true;
                        saveError = null;
                      });
                      try {
                        final notifier = ref.read(
                          skipPolicyProvider(_video.globalId).notifier,
                        );
                        final edit = isIntro
                            ? await notifier.setIntroSeconds(
                                seconds,
                                duration: duration,
                              )
                            : await notifier.setOutroSeconds(
                                seconds,
                                duration: duration,
                              );
                        if (mounted && generation == setupGeneration) {
                          // Marking saves a boundary without immediately
                          // applying it to the episode currently on screen.
                          if (isIntro) {
                            _introSuppressed.add(_skipSessionKey);
                            _introSkipped = true;
                          } else {
                            _outroSuppressed.add(_skipSessionKey);
                            _outroSkipped = true;
                          }
                          _showSettingUndo(edit);
                        }
                        if (dialogContext.mounted) Navigator.pop(dialogContext);
                      } catch (_) {
                        if (dialogContext.mounted) {
                          update(() {
                            saving = false;
                            saveError = '保存失败，请重试';
                          });
                        }
                      }
                    },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (mounted &&
        generation == setupGeneration &&
        _userPlaybackRevision == intentRevision &&
        wasPlaying &&
        _isAppForeground) {
      await _resumePlayback(current);
    }
  }
}

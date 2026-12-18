part of '../player_page.dart';

/// Observe actual online playback independently from API/search availability.
mixin PlayerSourceHealth on PlayerStateBase {
  @override
  Future<void> _beginPlaybackHealth() async {
    if (widget.offlineOnly) return;
    final source = ref
        .read(vodSourceRegistryProvider)
        .value
        ?.findById(_video.sourceId);
    if (source == null) return;
    final generation = setupGeneration;
    await _sourceHealthService.ready;
    if (!mounted || generation != setupGeneration) return;
    _finishPlaybackHealth();
    _healthLastPosition = Duration.zero;
    _healthWasPlaying = false;
    _healthPlayedSeconds = 0;
    _playbackHealthOperation = _sourceHealthService.beginOperation(
      source,
      SourceCapability.playback,
      automatic: _recovery != null,
    );
  }

  @override
  void _observePlaybackHealth(VideoPlayerValue value) {
    final operation = _playbackHealthOperation;
    if (operation == null || operation.completed) return;
    final moving =
        value.isPlaying &&
        !value.isBuffering &&
        !isSeeking &&
        !seekCommitting.value &&
        _isAppForeground;
    final delta = (value.position - _healthLastPosition).inMilliseconds / 1000;
    if (moving &&
        _healthWasPlaying &&
        delta > 0 &&
        delta <= 2 * playbackSpeed) {
      _healthPlayedSeconds += delta / playbackSpeed;
    } else if (!moving || delta < 0 || delta > 2 * playbackSpeed) {
      _healthPlayedSeconds = 0;
    }
    _healthWasPlaying = moving;
    _healthLastPosition = value.position;
    final networkEvidence =
        !widget.offlineOnly &&
        playbackStatus.mode != PlaybackMode.cachePlayback &&
        (_activeSession == null || _activeSession!.route.hasNetworkBytes);
    if (_healthPlayedSeconds >= 5 && networkEvidence) {
      _sourceHealthService.completeOperation(
        operation,
        SourceHealthOutcome.success,
      );
      if (_sourceToRemember == operation.sourceId) {
        _sourceToRemember = null;
        unawaited(
          ref
              .read(recentPlaybackSourceProvider.notifier)
              .remember(operation.sourceId),
        );
      }
    }
  }

  @override
  void _finishPlaybackHealth({bool failed = false}) {
    var operation = _playbackHealthOperation;
    if (operation == null) return;
    if (failed && operation.completed) {
      final source = ref
          .read(vodSourceRegistryProvider)
          .value
          ?.findById(_video.sourceId);
      if (source != null) {
        operation = _sourceHealthService.beginOperation(
          source,
          SourceCapability.playback,
        );
      }
    }
    if (!operation.completed) {
      _sourceHealthService.completeOperation(
        operation,
        failed ? SourceHealthOutcome.failure : SourceHealthOutcome.neutral,
        reason: failed ? SourceFailureReason.resource : null,
      );
    }
    _playbackHealthOperation = null;
  }
}

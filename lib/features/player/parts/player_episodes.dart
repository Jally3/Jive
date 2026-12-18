part of '../player_page.dart';

/// 剧集/线路切换：选集入口统一走 [_switchEpisode]（换源重解析），
/// 播放地址失败时按线路顺序降级重试。
mixin PlayerEpisodeNavigation on PlayerStateBase {
  @override
  Future<void> _switchEpisode(Episode next) async {
    if (_recovery != null) {
      if (_isSameEpisode(next, _sourceSnapshot?.episode ?? episode)) return;
      _stopRecovery();
    }
    if (_sourceController?.switching == true || _isSameEpisode(next, episode)) {
      return;
    }
    final nextSelection = _selectionForEpisodeInCurrentLine(next);
    if (_selection != null && nextSelection == null) {
      if (mounted) showAppToast(context, '当前线路没有该剧集');
      return;
    }
    final generation = ++setupGeneration;
    _recoveryUsed = false;
    _recoveryError = null;
    controlsTimer?.cancel();
    final save = _save();
    final detached = _detachPlayback();
    _resetSeekState();
    _playbackDesired = true;
    _completionHandled = false;
    episode = nextSelection?.episode ?? next;
    _sourceController?.resetEpisodeFailures();
    _selection = _bindPlaybackHeaders(
      nextSelection ?? selectionFor(_video, next),
    );
    final nextResume =
        (_video.globalId == widget.video.globalId
            ? widget.episodeResumePositions[episode.identity]
            : null) ??
        Duration.zero;
    _lastSourcePosition = nextResume;
    if (!mounted) return;
    _setLoadingPhase(PlaybackLoadingPhase.preparingVideo, generation);
    setState(() {
      failed = false;
      initializing = true;
      playbackStatus = const PlaybackStatus.preparing();
    });
    await Future.wait<void>([
      save.catchError((_) {}),
      _disposeDetachedPlayback(detached),
    ]);
    if (!mounted || generation != setupGeneration) return;
    await _setup(nextResume);
  }

  @override
  Future<PlaybackSelection> _resolvePlaybackSource(
    PlaybackSelection start,
  ) async {
    final client = _sessionClient ??= createDiagnosticClient('playback');
    final resolver = _urlResolver ??= PlaybackUrlResolver(client: client);
    final tried = <String>{};
    final generation = setupGeneration;
    var current = start;
    final registry = ref.read(vodSourceRegistryProvider).value;
    final source = registry?.findById(current.sourceId);
    final adapter = source == null ? null : registry?.adapterFor(source);
    while (true) {
      if (!mounted || generation != setupGeneration) {
        throw const PlaybackUrlResolutionException('已取消播放');
      }
      if (ref
              .read(vodSourceRegistryProvider)
              .value
              ?.findById(current.sourceId)
              ?.enabled ==
          false) {
        throw const PlaybackUrlResolutionException('来源已关闭，请在来源管理中开启');
      }
      tried.add(current.playbackLineIdentity);
      try {
        if (adapter is EpisodePlaybackResolver && source != null) {
          final playable = await adapter.resolveEpisodePlayback(
            source,
            current.episode.url,
          );
          if (!mounted || generation != setupGeneration) {
            throw const PlaybackUrlResolutionException('已取消播放');
          }
          var resolved = current.copyWith(
            episode: Episode(
              id: current.episode.id,
              name: current.episode.name,
              url: playable.url.toString(),
              identity: current.episode.identity,
            ),
            playbackSource: playable,
          );
          if (playable.format == PlaybackFormat.unknown) {
            resolved = await resolver.resolveSelection(resolved);
          }
          return resolved;
        }
        return await resolver.resolveSelection(current);
      } on VideoDataException catch (error) {
        if (!mounted || generation != setupGeneration) rethrow;
        final next = _selectionOnNextLine(current, tried);
        if (next == null) {
          throw PlaybackUrlResolutionException(error.message);
        }
        current = next;
      } on PlaybackUrlResolutionException {
        if (!mounted || generation != setupGeneration) rethrow;
        final next = _selectionOnNextLine(current, tried);
        if (next == null) rethrow;
        current = next;
      }
    }
  }

  PlaybackSelection? _selectionOnNextLine(
    PlaybackSelection current,
    Set<String> tried,
  ) {
    for (final line in _video.playbackLines) {
      if (line.identity.isEmpty || tried.contains(line.identity)) continue;
      Episode? matched;
      if (current.episodeIdentity.isNotEmpty) {
        matched = line.episodes
            .where((item) => item.identity == current.episodeIdentity)
            .firstOrNull;
      }
      matched ??= line.episodes
          .where((item) => item.name == current.episode.name)
          .firstOrNull;
      if (matched == null || matched.identity.isEmpty || matched.url.isEmpty) {
        continue;
      }
      return _bindPlaybackHeaders(
        PlaybackSelection(
          sourceId: current.sourceId,
          sourceVideoId: current.sourceVideoId,
          title: current.title,
          playbackLineIdentity: line.identity,
          episodeIdentity: matched.identity,
          episode: matched,
          playbackSource: PlaybackSource(
            url: Uri.tryParse(matched.url) ?? Uri(),
            format: inferPlaybackFormat(matched.url),
          ),
        ),
      );
    }
    return null;
  }

  @override
  PlaybackSelection? _bindPlaybackHeaders(PlaybackSelection? selection) {
    if (selection == null) return null;
    if (selection.playbackSource.headers.isNotEmpty) return selection;
    final url = selection.episode.url;
    // AGE resolver pages look like /m3u8/?url=age_…; Mac CMS direct URLs do not.
    if (!url.contains('/m3u8/?url=')) return selection;
    return selection.copyWith(
      playbackSource: selection.playbackSource.copyWith(
        headers: AgeAdapter.sessionHeaders(url),
      ),
    );
  }

  List<Episode> get _lineEpisodes {
    final lineId = _selection?.playbackLineIdentity ?? '';
    if (lineId.isNotEmpty) {
      for (final line in _video.playbackLines) {
        if (line.identity == lineId && line.episodes.isNotEmpty) {
          return line.episodes;
        }
      }
    }
    return _video.episodes;
  }

  bool _isSameEpisode(Episode left, Episode right) {
    if (left.identity.isNotEmpty && right.identity.isNotEmpty) {
      return left.identity == right.identity;
    }
    return left.id == right.id;
  }

  int get _currentEpisodeIndex {
    final episodes = _lineEpisodes;
    if (episode.identity.isNotEmpty) {
      final byIdentity = episodes.indexWhere(
        (item) => item.identity == episode.identity,
      );
      if (byIdentity >= 0) return byIdentity;
    }
    return episodes.indexWhere(
      (item) => item.id == episode.id || item.name == episode.name,
    );
  }

  @override
  Episode? _adjacentEpisode(int delta) {
    final index = _currentEpisodeIndex;
    final episodes = _lineEpisodes;
    final nextIndex = index + delta;
    if (index < 0 || nextIndex < 0 || nextIndex >= episodes.length) {
      return null;
    }
    return episodes[nextIndex];
  }

  Future<void> _switchToAdjacentEpisode(int delta) async {
    final next = _adjacentEpisode(delta);
    if (next == null) return;
    await _switchEpisode(next);
  }

  PlaybackSelection? _selectionForEpisodeInCurrentLine(Episode next) {
    final bundled = _video.globalId == widget.video.globalId
        ? widget.episodeSelections[next.identity]
        : null;
    if (bundled != null) return bundled;
    final currentSelection = _selection;
    if (currentSelection == null) return selectionFor(_video, next);
    final line = _video.playbackLines
        .where((item) => item.identity == currentSelection.playbackLineIdentity)
        .firstOrNull;
    if (line == null || line.identity.isEmpty) return null;
    Episode? matched;
    if (next.identity.isNotEmpty) {
      matched = line.episodes
          .where((item) => item.identity == next.identity)
          .firstOrNull;
    }
    matched ??= line.episodes
        .where((item) => item.name == next.name || item.id == next.id)
        .firstOrNull;
    if (matched == null || matched.identity.isEmpty) return null;
    return PlaybackSelection(
      sourceId: _video.sourceId,
      sourceVideoId: _video.sourceVideoId,
      title: _video.title,
      playbackLineIdentity: line.identity,
      episodeIdentity: matched.identity,
      episode: matched,
      playbackSource: PlaybackSource(
        url: Uri.tryParse(matched.url) ?? Uri(),
        format: inferPlaybackFormat(matched.url),
        headers: currentSelection.playbackSource.headers,
      ),
    );
  }

  void _updateDownloadedEpisodeKeys(List<DownloadTask> tasks) {
    _downloadedEpisodeKeys = {
      for (final task in tasks)
        if (task.status == DownloadTaskStatus.completed)
          offlineProgressKeyForTask(task),
    };
  }
}

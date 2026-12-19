import '../../data/playback/playback_compatibility.dart';
import '../../data/download/download_task_manager.dart';
import '../../domain/playback_selection.dart';
import '../../domain/playback_source.dart';
import '../../domain/search_identity.dart';
import '../../domain/video.dart';

/// Never resume a different source, line or episode by list position.
PlaybackSelection? selectionForCompatibilityResume(
  PlaybackCompatibilityResume saved,
  Video fresh,
) {
  if (fresh.sourceId != saved.sourceId ||
      fresh.sourceVideoId != saved.sourceVideoId ||
      !matchesSavedVideoTitle(saved.title, fresh.title)) {
    return null;
  }
  final lineMatches = fresh.playbackLines
      .where(
        (line) => saved.stableLineIdentity.isNotEmpty
            ? line.identity == saved.stableLineIdentity
            : saved.lineName.isNotEmpty
            ? line.name == saved.lineName
            : true,
      )
      .toList();
  if ((saved.stableLineIdentity.isNotEmpty || saved.lineName.isNotEmpty) &&
      lineMatches.length != 1) {
    return null;
  }
  if (saved.lineIdentity.isNotEmpty &&
      saved.stableLineIdentity.isEmpty &&
      lineMatches.length > 1) {
    return null;
  }
  final line = lineMatches.length == 1
      ? lineMatches.single
      : preferredPlaybackLine(fresh);
  final episodes = line?.episodes ?? fresh.episodes;
  final label = normalizeEpisodeLabel(saved.episodeName);
  final identity = saved.stableEpisodeIdentity;
  final episode = episodes.where((item) {
    if (label.isNotEmpty) return normalizeEpisodeLabel(item.name) == label;
    return identity.isNotEmpty
        ? item.identity == identity
        : item.id == saved.stableEpisodeId;
  }).singleOrNull;
  if (episode == null || episode.url.isEmpty) return null;
  // Rebuild the part-specific identity used for cache and history lookup.
  final selected = line == null
      ? null
      : selectionFor(fresh, episode, line: line);
  if (identity.isNotEmpty &&
      episode.identity != identity &&
      selected?.episodeIdentity != identity) {
    return null;
  }
  if (selected != null) return selected;
  return PlaybackSelection(
    sourceId: fresh.sourceId,
    sourceVideoId: fresh.sourceVideoId,
    title: fresh.title,
    playbackLineIdentity: line?.identity ?? '',
    episodeIdentity: episode.identity,
    episode: episode,
    playbackSource: PlaybackSource(
      url: Uri.parse(episode.url),
      format: inferPlaybackFormat(episode.url),
    ),
  );
}

DownloadTask? downloadForCompatibilityResume(
  PlaybackCompatibilityResume saved,
  Iterable<DownloadTask> tasks,
) {
  if (saved.offlineTaskId.isEmpty) return null;
  final matches = tasks
      .where(
        (task) =>
            task.taskId == saved.offlineTaskId &&
            task.status == DownloadTaskStatus.completed &&
            task.sourceId == saved.sourceId &&
            task.sourceVideoId == saved.sourceVideoId &&
            matchesSavedVideoTitle(saved.title, task.title) &&
            (saved.episodeName.isEmpty ||
                normalizeEpisodeLabel(task.episodeName) ==
                    normalizeEpisodeLabel(saved.episodeName)) &&
            (saved.stableLineIdentity.isEmpty ||
                task.playbackLineIdentity == saved.stableLineIdentity) &&
            (saved.stableEpisodeIdentity.isEmpty
                ? saved.episodeName.isNotEmpty
                : task.episodeIdentity == saved.stableEpisodeIdentity),
      )
      .toList();
  return matches.length == 1 ? matches.single : null;
}

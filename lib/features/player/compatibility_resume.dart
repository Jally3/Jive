import '../../data/playback/playback_compatibility.dart';
import '../../data/download/download_task_manager.dart';
import '../../domain/playback_selection.dart';
import '../../domain/playback_source.dart';
import '../../domain/video.dart';

/// Never resume a different source, line or episode by list position.
PlaybackSelection? selectionForCompatibilityResume(
  PlaybackCompatibilityResume saved,
  Video fresh,
) {
  if (fresh.sourceId != saved.sourceId ||
      fresh.sourceVideoId != saved.sourceVideoId) {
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
  final matches = saved.stableEpisodeIdentity.isNotEmpty
      ? episodes
            .where((e) => e.identity == saved.stableEpisodeIdentity)
            .toList()
      : episodes
            .where(
              (e) => saved.episodeName.isNotEmpty
                  ? e.name == saved.episodeName
                  : e.id == saved.stableEpisodeId,
            )
            .toList();
  if (matches.length != 1 || matches.single.url.isEmpty) return null;
  final episode = matches.single;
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
            (saved.stableLineIdentity.isEmpty ||
                task.playbackLineIdentity == saved.stableLineIdentity) &&
            (saved.stableEpisodeIdentity.isNotEmpty
                ? task.episodeIdentity == saved.stableEpisodeIdentity
                : task.episodeName == saved.episodeName),
      )
      .toList();
  return matches.length == 1 ? matches.single : null;
}

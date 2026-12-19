import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/download/download_providers.dart';
import '../../data/download/download_task_manager.dart';
import '../../data/history_repository.dart';
import '../../data/video_repository.dart';
import '../../data/vod_source/vod_source_registry.dart';
import '../../domain/playback_progress.dart';
import '../../domain/playback_selection.dart';
import '../../domain/video.dart';
import '../../domain/watch_record.dart';
import '../../shared/app_toast.dart';
import '../player/player_page.dart';

Future<bool> confirmDeleteWatchRecord(
  BuildContext context, {
  required String title,
}) async {
  final accepted = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('删除观看记录？'),
      content: Text('将从最近观看中移除「$title」。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  return accepted == true;
}

Future<void> deleteWatchRecord({
  required BuildContext context,
  required WidgetRef ref,
  required WatchRecord record,
}) async {
  final accepted = await confirmDeleteWatchRecord(
    context,
    title: record.video.title,
  );
  if (!accepted) return;
  await ref.read(watchHistoryProvider.notifier).remove(record.video.globalId);
}

/// 按观看记录续播：优先离线下载，否则重新解析播放地址。
Future<void> resumeWatchRecord({
  required BuildContext context,
  required WidgetRef ref,
  required WatchRecord record,
}) async {
  final navigator = Navigator.of(context);
  final loader = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const Center(child: CircularProgressIndicator()),
  );
  unawaited(navigator.push(loader));
  // 还原小窗会在加载框上方打开播放器，只能移除本次请求自己的路由。
  try {
    final downloadManager = await ref.read(downloadManagerProvider.future);
    if (!context.mounted || !loader.isCurrent) return;
    final downloadedTask = _downloadForRecord(downloadManager.tasks, record);
    if (downloadedTask != null) {
      final selection = await downloadManager.selectionForTask(downloadedTask);
      if (!context.mounted || !loader.isCurrent) return;
      if (selection != null) {
        navigator.removeRoute(loader);
        await PlayerPage(
          video: record.video,
          episode: selection.episode,
          selection: selection,
          offlineOnly: true,
          resumePosition: PlaybackProgress(
            positionMs: record.positionMs,
            durationMs: record.durationMs,
            completed: record.completed,
          ).resumePosition(),
        ).open(context);
        return;
      }
    }
    final source = ref
        .read(vodSourceRegistryProvider)
        .maybeWhen(
          data: (registry) => registry.findById(record.video.sourceId),
          orElse: () => null,
        );
    if (source == null) throw const VideoDataException('未知来源');
    if (!source.enabled) throw const VideoDataException('来源已关闭，请在来源管理中开启');
    final repository = ref.read(videoRepositoryProvider);
    final response = await repository.resolvePlayback(source, record.video.ref);
    if (!context.mounted || !loader.isCurrent) return;
    final detail = repository.checkedVideo(source, record.video, response);
    final line = record.playbackLineIdentity.isEmpty
        ? preferredPlaybackLine(detail)
        : detail.playbackLines
              .where((item) => item.identity == record.playbackLineIdentity)
              .firstOrNull;
    if (record.playbackLineIdentity.isNotEmpty && line == null) {
      throw const VideoDataException('原播放线路已失效，请进入详情页重新选集');
    }
    final candidates = line?.episodes ?? detail.episodes;
    if (candidates.isEmpty) {
      throw const VideoDataException('播放地址已失效且无法重新获取');
    }
    final current = _episodeMatchingRecord(candidates, record);
    if (current == null) {
      throw const VideoDataException('原剧集已失效，请进入详情页重新选集');
    }
    final episode = _episodeForResume(candidates, current, record);
    final resumePosition = identical(episode, current)
        ? PlaybackProgress(
            positionMs: record.positionMs,
            durationMs: record.durationMs,
            completed: record.completed,
          ).resumePosition()
        : Duration.zero;
    navigator.removeRoute(loader);
    await PlayerPage(
      video: detail,
      episode: episode,
      selection: selectionFor(
        line == null ? detail : detail.copyWith(playbackLines: [line]),
        episode,
      ),
      resumePosition: resumePosition,
    ).open(context);
  } catch (error) {
    if (context.mounted && loader.isCurrent) {
      showAppToast(context, error.toString());
    }
  } finally {
    if (loader.isActive) navigator.removeRoute(loader);
  }
}

/// 复用播放域的身份/名称优先规则；有名称时禁止使用可重排的位置 ID。
Episode? _episodeMatchingRecord(List<Episode> candidates, WatchRecord record) =>
    playbackEpisodeFor(
      record.video.copyWith(episodes: candidates, playbackLines: const []),
      Episode(
        id: record.episodeId,
        name: record.episodeName,
        identity: record.episodeIdentity,
        url: '',
      ),
    );

DownloadTask? _downloadForRecord(List<DownloadTask> tasks, WatchRecord record) {
  final candidates = tasks
      .where(
        (task) =>
            task.status == DownloadTaskStatus.completed &&
            task.matchesVideo(record.video) &&
            (record.playbackLineIdentity.isEmpty ||
                task.playbackLineIdentity == record.playbackLineIdentity),
      )
      .toList();
  final episodes = [
    for (final task in candidates)
      Episode(
        id: task.episodeId,
        name: task.episodeName,
        identity: task.episodeIdentity,
        url: task.playbackUrl,
      ),
  ];
  final match = _episodeMatchingRecord(episodes, record);
  return match == null ? null : candidates[episodes.indexOf(match)];
}

/// 剧集当前集已完播时改播下一集；没有下一集则重播本集。
Episode _episodeForResume(
  List<Episode> candidates,
  Episode current,
  WatchRecord record,
) {
  if (!record.completed) return current;
  // current is an element of candidates; do not rematch a positional ID that
  // may now belong to another episode after an upstream reorder.
  final index = candidates.indexOf(current);
  if (index >= 0 && index + 1 < candidates.length) {
    return candidates[index + 1];
  }
  return current;
}

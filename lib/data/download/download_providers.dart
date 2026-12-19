import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../../data/video_repository.dart';
import '../vod_source/vod_source_registry.dart';
import '../../domain/playback_selection.dart';
import '../../domain/video.dart';
import '../cache/cache_providers.dart';
import '../network/connectivity_provider.dart';
import 'ios_download.dart';
import './download_network_policy.dart';
import './download_task_manager.dart';

final downloadManagerProvider = FutureProvider<DownloadTaskManager>((
  ref,
) async {
  final cache = await ref.watch(cacheManagerProvider.future);
  final client = http.Client();
  Future<PlaybackSelection?> resolve(
    DownloadTask task, [
    Future<void>? abort,
  ]) async {
    // Local tasks and offline playback must not depend on the source registry.
    var cancelled = false;
    abort?.then((_) => cancelled = true);
    final registry = await ref.read(vodSourceRegistryProvider.future);
    if (cancelled) return null;
    final source = registry.findById(task.sourceId);
    if (source == null || !source.enabled) return null;
    final repository = ref.read(videoRepositoryProvider);
    final video = VideoRef(
      sourceId: task.sourceId,
      sourceVideoId: task.sourceVideoId,
    );
    final fresh = abort == null
        ? await repository.resolvePlayback(source, video, forceRefresh: true)
        : await resolvePlaybackCancellable(
            repository,
            source,
            video,
            abortTrigger: abort,
            forceRefresh: true,
          );
    if (!task.matchesVideo(fresh)) {
      repository.discardConflictingDetail(source, video, fresh);
      throw const DownloadSelectionMismatch();
    }
    final lines = fresh.playbackLines.where(
      (line) => line.identity == task.playbackLineIdentity,
    );
    if (lines.length != 1) throw const DownloadSelectionMismatch();
    // Numbered IDs and even some identities contain a position in the listing.
    // Resolve by the unique full label (including part), never by the ordinal.
    final matches = lines.single.episodes.where(task.matchesEpisode);
    if (matches.length != 1) throw const DownloadSelectionMismatch();
    final url = matches.single.url;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isAbsolute) throw const DownloadSelectionMismatch();
    return task.selectionWithUrl(uri);
  }

  final manager = DownloadTaskManager(
    store: cache.store,
    ios: IosDownload.enabled ? IosDownload() : null,
    onWifiOrEthernet: () {
      final paths = ref.read(connectivityResultsProvider).value ?? const [];
      return paths.contains(ConnectivityResult.wifi) ||
          paths.contains(ConnectivityResult.ethernet);
    },
    cacheManager: cache,
    client: client,
    taskClientFactory: http.Client.new,
    initialNetworkAccess: ref.read(downloadNetworkAccessProvider),
    resolveSelection: resolve,
    resolveSelectionWithAbort: resolve,
  );
  // Subscribe before startup can resume any task, including while the task
  // index is being read and when a large batch is being re-queued.
  ref.listen<DownloadNetworkAccess>(downloadNetworkAccessProvider, (_, next) {
    unawaited(manager.setNetworkAccess(next));
  });
  await manager.initialize();
  await manager.setNetworkAccess(ref.read(downloadNetworkAccessProvider));
  ref.onDispose(() {
    unawaited(manager.dispose().whenComplete(client.close));
  });
  return manager;
});

final downloadTasksProvider = StreamProvider<List<DownloadTask>>((ref) async* {
  final manager = await ref.watch(downloadManagerProvider.future);
  yield manager.tasks;
  yield* manager.changes;
});

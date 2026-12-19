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
    resolveSelection: (task) async {
      // 本地任务初始化与离线播放不依赖来源服务；仅刷新在线地址时加载。
      final registry = await ref.read(vodSourceRegistryProvider.future);
      final repository = ref.read(videoRepositoryProvider);
      final source = registry.findById(task.sourceId);
      if (source == null || !source.enabled) return null;
      final fresh = await repository.resolvePlayback(
        source,
        VideoRef(sourceId: task.sourceId, sourceVideoId: task.sourceVideoId),
        forceRefresh: true,
      );
      final lines = fresh.playbackLines
          .where((line) => line.identity == task.playbackLineIdentity)
          .toList();
      if (lines.isEmpty) return null;
      final line = lines.first;
      final episodes = line.episodes
          .where((episode) => episode.identity == task.episodeIdentity)
          .toList();
      final episode = episodes.isNotEmpty
          ? episodes.first
          : line.episodes
                .where(
                  (item) =>
                      item.id == task.episodeId ||
                      item.name == task.episodeName,
                )
                .firstOrNull;
      if (episode == null) return null;
      return selectionFor(fresh.copyWith(playbackLines: [line]), episode);
    },
  );
  await manager.initialize();
  await manager.setNetworkAccess(ref.read(downloadNetworkAccessProvider));
  ref.listen<DownloadNetworkAccess>(downloadNetworkAccessProvider, (_, next) {
    unawaited(manager.setNetworkAccess(next));
  });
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

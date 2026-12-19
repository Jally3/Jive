import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/cache/cache_manager.dart';
import 'package:jive/data/cache/cache_providers.dart';
import 'package:jive/data/download/download_network_policy.dart';
import 'package:jive/data/download/download_providers.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/adapters/mac_cms_v10_adapter.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/playback_selection.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DiskSpace implements DiskSpaceProvider {
  @override
  Future<int> availableBytes() async => 20 * (1 << 30);
  @override
  Future<int?> platformCacheLimitBytes() async => null;
  @override
  Future<int?> totalCapacityBytes() async => 64 * (1 << 30);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'network revocation during startup recovery stops the rest of the batch',
    () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp(
        'jive-network-startup',
      );
      final tasks = List.generate(
        6,
        (i) => DownloadTask(
          taskId: '$i',
          sourceId: 'mac',
          sourceVideoId: '1',
          title: '影片',
          playbackLineIdentity: 'line',
          episodeIdentity: 'episode$i',
          episodeId: '$i',
          episodeName: '第$i集',
          status: DownloadTaskStatus.paused,
          pauseReason: DownloadPauseReason.network,
          playbackUrl: 'https://cdn.example.org/$i/index.m3u8',
        ),
      );
      await File('${root.path}/$downloadTaskFileName').writeAsString(
        jsonEncode({'tasks': tasks.map((t) => t.toJson()).toList()}),
      );
      var access = DownloadNetworkAccess.allowed;
      final scope = ProviderContainer(
        overrides: [
          cacheRootDirectoryProvider.overrideWith((_) async => root),
          diskSpaceProvider.overrideWithValue(_DiskSpace()),
          downloadNetworkAccessProvider.overrideWith((_) => access),
        ],
      );
      final paths = <String>[];
      await http.runWithClient(
        () async {
          final manager = await scope.read(downloadManagerProvider.future);
          try {
            expect(paths, hasLength(1));
            expect(
              manager.tasks.map((t) => t.pauseReason),
              everyElement(DownloadPauseReason.network),
            );
          } finally {
            final drained = manager.changes.drain<void>();
            scope.dispose();
            await drained;
            await root.delete(recursive: true);
          }
        },
        () => MockClient((r) async {
          paths.add(r.url.path);
          access = DownloadNetworkAccess.cellularBlocked;
          scope.invalidate(downloadNetworkAccessProvider);
          scope.read(downloadNetworkAccessProvider);
          return http.Response(
            '#EXTM3U\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
            200,
          );
        }),
      );
    },
  );

  for (final replacement in ['moved', 'removed', 'ambiguous', 'wrong season']) {
    test(
      'MacCMS refresh checks the full label after a trailer insertion ($replacement)',
      () async {
        final conflict = replacement != 'moved';
        SharedPreferences.setMockInitialValues({});
        final root = await Directory.systemTemp.createTemp('jive-mac-refresh');
        final source = VodSource(
          id: 'mac',
          name: 'mac',
          baseUri: Uri.parse('https://mac.example.org'),
          adapterType: 'mac_cms_v10',
        );
        final paths = <String>[];
        var details = 0;
        Future<http.Response> respond(http.Request req) async {
          if (req.url.host == source.baseUri.host) {
            if (conflict && details >= 2) return http.Response('failed', 503);
            final items = ++details == 1
                ? r'第1集$https://cdn.example.org/old/index.m3u8'
                : [
                    r'预告片$https://cdn.example.org/trailer/index.m3u8',
                    if (replacement != 'removed')
                      r'第1集$https://cdn.example.org/first/index.m3u8',
                    if (replacement == 'ambiguous')
                      r'第 1 集$https://cdn.example.org/other/index.m3u8',
                  ].join('#');
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'code': 1,
                  'list': [
                    {
                      'vod_id': 1,
                      'vod_name': replacement == 'wrong season' && details > 1
                          ? '剧名 第一季'
                          : '剧名 第二季',
                      'vod_play_from': 'm3u8',
                      'vod_play_url': items,
                    },
                  ],
                }),
              ),
              200,
            );
          }
          paths.add(req.url.path);
          if (req.url.path.endsWith('.m3u8')) {
            return http.Response(
              '#EXTM3U\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
              200,
            );
          }
          return http.Response(
            req.url.path.startsWith('/old/')
                ? '<html>expired</html>'
                : 'Gsegment',
            200,
          );
        }

        await http.runWithClient(() async {
          final adapter = MacCmsV10Adapter(http.Client());
          final repo = VideoRepositoryImpl(adapterResolver: (_) => adapter);
          final container = ProviderContainer(
            overrides: [
              cacheRootDirectoryProvider.overrideWith((_) async => root),
              diskSpaceProvider.overrideWithValue(_DiskSpace()),
              downloadNetworkAccessProvider.overrideWithValue(
                DownloadNetworkAccess.allowed,
              ),
              vodSourceRegistryProvider.overrideWith(
                (_) async =>
                    VodSourceRegistry([source], {source.adapterType: adapter}),
              ),
              videoRepositoryProvider.overrideWithValue(repo),
            ],
          );
          final manager = await container
              .read(downloadManagerProvider.future)
              .timeout(const Duration(seconds: 4));
          final cache = await container.read(cacheManagerProvider.future);
          try {
            final video = await repo.resolvePlayback(
              source,
              VideoRef(sourceId: source.id, sourceVideoId: '1'),
            );
            final original = selectionFor(video, video.episodes.single)!;
            final done = manager.changes
                .map((list) => list.single)
                .firstWhere(
                  (t) =>
                      t.status == DownloadTaskStatus.completed ||
                      t.status == DownloadTaskStatus.failed,
                );
            final initial = await manager.enqueue(original);
            final task = await done.timeout(const Duration(seconds: 5));
            expect(details, 2);
            expect(paths, isNot(contains(startsWith('/trailer/'))));
            expect(task.contentKeyHash, initial.contentKeyHash);
            expect(task.episodeIdentity, original.episodeIdentity);
            if (conflict) {
              expect(task.error, DownloadFailureReason.invalidSelection);
              expect(paths, everyElement(startsWith('/old/')));
              paths.clear();
              final failed = manager.changes.firstWhere(
                (tasks) =>
                    tasks.single.status == DownloadTaskStatus.failed ||
                    tasks.single.status == DownloadTaskStatus.completed,
              );
              await manager.retry(task.taskId);
              final retried = (await failed.timeout(
                const Duration(seconds: 3),
              )).single;
              expect(
                paths,
                isEmpty,
                reason: 'a known identity conflict forbids stale media',
              );
              expect(retried.error, DownloadFailureReason.invalidSelection);
            } else {
              expect(task.status, DownloadTaskStatus.completed);
              expect(
                (await manager.selectionForTask(task))!.playbackSource.url.path,
                '/first/index.m3u8',
              );
              expect(
                await cache.findOffline(initial.contentKeyHash!, ''),
                isNotNull,
              );
            }
          } finally {
            final closed = manager.changes.drain<void>();
            container.dispose();
            await closed.timeout(const Duration(seconds: 4));
            repo.dispose();
            await cache.flush();
            await root.delete(recursive: true);
          }
        }, () => MockClient(respond));
      },
    );
  }

  test(
    'local tasks and saved selections load without initializing sources',
    () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp(
        'jive-offline-startup-',
      );
      final task = DownloadTask(
        taskId: 'saved',
        sourceId: 'removed',
        sourceVideoId: 'video',
        title: '离线影片',
        playbackLineIdentity: 'line',
        episodeIdentity: 'ep',
        episodeId: '1',
        episodeName: '第1集',
        status: DownloadTaskStatus.paused,
        playbackUrl: 'https://example.com/index.m3u8',
        createdAtMs: 0,
        updatedAtMs: 0,
      );
      await File('${root.path}/$downloadTaskFileName').writeAsString(
        jsonEncode({
          'tasks': [task.toJson()],
        }),
      );
      var sourceLoads = 0;
      final container = ProviderContainer(
        overrides: [
          cacheRootDirectoryProvider.overrideWith((_) async => root),
          diskSpaceProvider.overrideWithValue(_DiskSpace()),
          downloadNetworkAccessProvider.overrideWithValue(
            DownloadNetworkAccess.unavailable,
          ),
          vodSourceRegistryProvider.overrideWith((_) {
            sourceLoads++;
            return Completer<VodSourceRegistry>().future;
          }),
        ],
      );
      try {
        final manager = await container
            .read(downloadManagerProvider.future)
            .timeout(const Duration(seconds: 3));
        expect(manager.tasks.single.taskId, 'saved');
        final selection = await manager.selectionForTask(manager.tasks.single);
        expect(selection?.episode.url, task.playbackUrl);
        expect(sourceLoads, 0);
        final closed = manager.changes.drain<void>();
        container.dispose();
        await closed;
      } finally {
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
  );
}

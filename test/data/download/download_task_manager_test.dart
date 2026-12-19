import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/playback/ad_filter.dart';
import 'package:jive/data/cache/cache_index.dart';
import 'package:jive/data/cache/cache_manager.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/download/download_network_policy.dart';
import 'package:jive/data/playback/hls_parser.dart';
import 'package:jive/data/playback/local_proxy.dart';
import 'package:jive/data/playback/playback_session.dart';
import 'package:jive/domain/playback_selection.dart';
import 'package:jive/domain/playback_source.dart';
import 'package:jive/domain/video.dart';

const _manifest = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXTINF:4.0,
https://cdn.example.com/movie/0000.ts
#EXTINF:4.0,
https://cdn.example.com/movie/0001.ts
#EXT-X-DISCONTINUITY
#EXTINF:1.7,
https://cdn.example.com/ads/0001.ts
#EXTINF:1.7,
https://cdn.example.com/ads/0002.ts
#EXT-X-DISCONTINUITY
#EXTINF:4.0,
https://cdn.example.com/movie/0002.ts
#EXTINF:4.0,
https://cdn.example.com/movie/0003.ts
#EXT-X-ENDLIST
''';

const _aesManifest = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:4
#EXT-X-KEY:METHOD=AES-128,URI="enc.key",IV=0x00000000000000000000000000000000
#EXTINF:4.0,
segment.ts
#EXT-X-ENDLIST
''';

class _FakeDiskSpace implements DiskSpaceProvider {
  @override
  Future<int> availableBytes() async => 20 * (1 << 30);
  @override
  Future<int?> platformCacheLimitBytes() async => null;
  @override
  Future<int?> totalCapacityBytes() async => 64 * (1 << 30);
}

PlaybackSelection _selection({String title = '影片'}) => PlaybackSelection(
  sourceId: 'source',
  sourceVideoId: 'video',
  title: title,
  playbackLineIdentity: 'line',
  episodeIdentity: 'episode',
  episode: const Episode(
    id: '1',
    name: '第1集',
    identity: 'episode',
    url: 'https://cdn.example.com/movie/index.m3u8',
  ),
  playbackSource: PlaybackSource(
    url: Uri.parse('https://cdn.example.com/movie/index.m3u8'),
    format: PlaybackFormat.hls,
  ),
);

PlaybackSelection _selectionFor(int index) {
  final episode = Episode(
    id: '$index',
    name: '第$index集',
    identity: 'episode-$index',
    url: 'https://cdn.example.com/movie/$index/index.m3u8',
  );
  return PlaybackSelection(
    sourceId: 'source',
    sourceVideoId: 'video',
    title: '影片',
    playbackLineIdentity: 'line',
    episodeIdentity: episode.identity,
    episode: episode,
    playbackSource: PlaybackSource(
      url: Uri.parse(episode.url),
      format: PlaybackFormat.hls,
    ),
  );
}

void main() {
  test(
    'a download cannot take over a cached revision for another episode',
    () async {
      final root = await Directory.systemTemp.createTemp('jive-reused-slot');
      final store = CacheIndexStore(root);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final proxy = LocalProxyServer();
      await proxy.start();
      final client = MockClient(
        (request) async => http.Response(
          request.url.path.endsWith('.ts')
              ? 'Gsample'
              : '#EXTM3U\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
          200,
        ),
      );
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        resolveSelection: (_) async => null,
      );
      addTearDown(() async {
        await manager.dispose();
        await proxy.close();
        client.close();
        await cache.flush();
        await root.delete(recursive: true);
      });
      final original = _selection();
      final playback = await PlaybackSession.prepare(
        selection: original,
        proxy: proxy,
        parser: HlsParser(client: client),
        client: client,
        cacheManager: cache,
        store: store,
      );
      await playback.session!.close(proxy);
      await manager.initialize();
      final settled = manager.changes.firstWhere(
        (list) =>
            list.single.status == DownloadTaskStatus.failed ||
            list.single.status == DownloadTaskStatus.completed,
      );
      await manager.enqueue(
        original.copyWith(
          episode: Episode(
            id: '1',
            name: '预告片',
            identity: 'episode',
            url: original.episode.url,
          ),
        ),
      );
      final result = (await settled.timeout(const Duration(seconds: 3))).single;
      expect(result.error, DownloadFailureReason.invalidSelection);
      expect(result.requiresSelection, isTrue);
      final cached = (await cache.stats()).entries.single;
      expect(cached.downloadOrigin, isFalse);
      expect(cached.episodeName, '第1集');
      expect(cached.committedResourceCount, 0);
    },
  );

  for (final (action, replacement, reading) in [
    ('delete', null, false),
    ('delete while the original is playing', null, true),
    ('retry with new media', 'b.ts', false),
    ('retry with a new signature', 'a.ts?token=fresh', false),
  ]) {
    test(
      'a conflicting season cannot retire the original after restart: $action',
      () async {
        final root = await Directory.systemTemp.createTemp('jive-reused-cache');
        final store = CacheIndexStore(root);
        final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
        await cache.initialize();
        var segment = 'a.ts';
        final client = MockClient(
          (request) async => http.Response(
            request.url.path.endsWith('.ts')
                ? 'G${request.url.pathSegments.last}'
                : '#EXTM3U\n#EXTINF:4,\n$segment\n#EXT-X-ENDLIST\n',
            200,
          ),
        );
        DownloadTaskManager create() => DownloadTaskManager(
          store: store,
          cacheManager: cache,
          client: client,
          resolveSelection: (_) async => _selection(title: '影片 第二季'),
        );
        var manager = create();
        addTearDown(() async {
          await manager.dispose();
          client.close();
          await cache.flush();
          await root.delete(recursive: true);
        });
        await manager.initialize();
        final settled = manager.changes.firstWhere(
          (list) => list.single.status == DownloadTaskStatus.completed,
        );
        await manager.enqueue(_selection());
        final completed = (await settled.timeout(
          const Duration(seconds: 3),
        )).single;
        await manager.dispose();
        await File('${root.path}/$downloadTaskFileName').writeAsString(
          jsonEncode({
            'tasks': [
              {...completed.toJson(), 'title': '影片 第二季'},
            ],
          }),
        );
        manager = create();
        await manager.initialize();
        final restored = manager.tasks.single;
        expect(restored.status, DownloadTaskStatus.failed);
        expect(restored.error, DownloadFailureReason.invalidSelection);
        expect(await manager.selectionForTask(restored), isNull);
        final original = (await cache.stats()).entries.single;
        expect(original.offlinePlayable, isTrue);
        final resource = (await cache.resourceCatalog(
          original.key,
        )).entries.single;
        final file = store.resourceFile(
          original.contentKeyHash,
          original.revisionKeyHash,
          resource.key,
          resource.value.ext,
        );
        expect(await file.readAsString(), 'Ga.ts');
        if (replacement != null) {
          segment = replacement;
          final retried = manager.changes.firstWhere(
            (list) =>
                list.single.status == DownloadTaskStatus.completed ||
                list.single.status == DownloadTaskStatus.failed,
          );
          await manager.retry(restored.taskId);
          final latest = (await retried.timeout(
            const Duration(seconds: 3),
          )).single;
          expect(
            latest.status,
            DownloadTaskStatus.completed,
            reason: '${latest.error}',
          );
          expect(latest.revisionKeyHash, isNot(completed.revisionKeyHash));
          await manager.pause(restored.taskId, waitUntilPaused: true);
          expect(await file.exists(), isTrue);
        }
        final reader = reading ? await cache.acquire(original.key) : null;
        try {
          await manager.removeTask(restored.taskId);
        } finally {
          await reader?.dispose();
        }
        expect(manager.tasks, isEmpty);
        expect(await file.exists(), isTrue);
        expect(await file.readAsString(), 'Ga.ts');
        expect((await cache.stats()).entries.single.key, original.key);
        expect((await cache.getEntry(original.key))?.offlinePlayable, isTrue);
      },
    );
  }

  for (final conflictFirst in [true, false]) {
    test(
      'mixed batch saves the valid episode despite a reused slot: $conflictFirst',
      () async {
        final root = await Directory.systemTemp.createTemp('jive-batch-reuse');
        final store = CacheIndexStore(root);
        final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
        await cache.initialize();
        final client = MockClient(
          (_) async => throw StateError('blocked network'),
        );
        final manager = DownloadTaskManager(
          store: store,
          cacheManager: cache,
          client: client,
          resolveSelection: (_) async => null,
          initialNetworkAccess: DownloadNetworkAccess.cellularBlocked,
        );
        addTearDown(() async {
          await manager.dispose();
          client.close();
          await cache.flush();
          await root.delete(recursive: true);
        });
        await manager.initialize();
        final original = await manager.enqueue(_selection());
        await manager.pause(original.taskId);
        final trailer = _selection(title: '影片 第二季').copyWith(
          episode: const Episode(
            id: '1',
            name: '预告',
            identity: 'episode',
            url: 'https://cdn.example.com/trailer.m3u8',
          ),
        );
        final moved = PlaybackSelection(
          sourceId: 'source',
          sourceVideoId: 'video',
          title: '影片 第二季',
          playbackLineIdentity: 'line',
          episodeIdentity: 'episode-2',
          episode: const Episode(
            id: '2',
            name: '第1集',
            identity: 'episode-2',
            url: 'https://cdn.example.com/second.m3u8',
          ),
          playbackSource: PlaybackSource(
            url: Uri.parse('https://cdn.example.com/second.m3u8'),
            format: PlaybackFormat.hls,
          ),
        );
        final accepted = await manager.enqueueBatch(
          conflictFirst ? [trailer, moved] : [moved, trailer],
        );
        expect(accepted.single.episodeIdentity, 'episode-2');
        expect(accepted.single.title, '影片 第二季');
        final retry = await manager.enqueueBatchWithResult([moved, trailer]);
        expect(retry.created, 0);
        expect(retry.duplicates, 1);
        expect(retry.rejected, 1);
        expect(retry.tasks.single.taskId, accepted.single.taskId);
        final saved = jsonDecode(
          await File('${root.path}/$downloadTaskFileName').readAsString(),
        );
        final items = (saved['tasks'] as List).cast<Map<String, dynamic>>();
        expect(items, hasLength(2));
        expect(
          items.singleWhere(
            (item) => item['taskId'] == original.taskId,
          )['pauseReason'],
          'user',
        );
        expect(
          items.singleWhere((item) => item['title'] == '影片 第二季')['episodeName'],
          '第1集',
        );
      },
    );
  }

  test(
    'a reused video id cannot resume or deduplicate against another season',
    () async {
      final root = await Directory.systemTemp.createTemp('jive-season');
      final store = CacheIndexStore(root);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final client = MockClient((_) async => http.Response(_manifest, 200));
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        resolveSelection: (_) async => null,
        initialNetworkAccess: DownloadNetworkAccess.cellularBlocked,
      );
      addTearDown(() async {
        await manager.dispose();
        client.close();
        await cache.flush();
        await root.delete(recursive: true);
      });
      await manager.initialize();
      final original = await manager.enqueue(_selection());
      final second = _selection(title: '影片 第二季');
      await expectLater(manager.enqueueBatch([second]), throwsFormatException);
      await expectLater(manager.enqueue(second), throwsFormatException);
      expect(manager.tasks.single.taskId, original.taskId);
      expect(manager.tasks.single.pauseReason, DownloadPauseReason.network);
      final duplicate = await manager.enqueueBatch([
        _selection(title: '影 片 HD'),
      ]);
      expect(duplicate.single.taskId, original.taskId);
    },
  );

  test(
    'single downloads defer unknown URL probes until network admission',
    () async {
      final root = await Directory.systemTemp.createTemp('jive-gate-probe');
      final store = CacheIndexStore(root);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final requests = <Uri>[];
      final client = MockClient((r) async {
        requests.add(r.url);
        return http.Response(_manifest, 200);
      });
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        resolveSelection: (_) async => null,
        initialNetworkAccess: DownloadNetworkAccess.cellularBlocked,
      );
      addTearDown(() async {
        await manager.dispose();
        client.close();
        await cache.flush();
        await root.delete(recursive: true);
      });
      await manager.initialize();
      final paused = await manager.enqueue(
        _selection().copyWith(
          playbackSource: PlaybackSource(
            url: Uri.parse('https://cdn.example.com/play/1'),
            format: PlaybackFormat.unknown,
          ),
        ),
      );
      expect(paused.pauseReason, DownloadPauseReason.network);
      expect(requests, isEmpty);
    },
  );

  test(
    'pause all covers the entire network recovery batch across restart',
    () async {
      final root = await Directory.systemTemp.createTemp('jive-pause-batch');
      final store = CacheIndexStore(root);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final client = MockClient((_) async => http.Response(_manifest, 200));
      DownloadTaskManager create(DownloadNetworkAccess access) =>
          DownloadTaskManager(
            store: store,
            cacheManager: cache,
            client: client,
            resolveSelection: (_) async => null,
            initialNetworkAccess: access,
          );
      var manager = create(DownloadNetworkAccess.cellularBlocked);
      addTearDown(() async {
        await manager.dispose();
        client.close();
        await cache.flush();
        await root.delete(recursive: true);
      });
      await manager.initialize();
      await manager.enqueueBatch(List.generate(6, _selectionFor));
      final starting = manager.changes.firstWhere(
        (list) => list.any((t) => t.status == DownloadTaskStatus.queued),
      );
      final resuming = manager.setNetworkAccess(DownloadNetworkAccess.allowed);
      await starting.timeout(const Duration(seconds: 3));
      await manager.pauseAll();
      await resuming;
      expect(
        manager.tasks.map((t) => t.pauseReason),
        everyElement(DownloadPauseReason.user),
      );
      await manager.dispose();
      manager = create(DownloadNetworkAccess.allowed);
      await manager.initialize();
      await manager.setNetworkAccess(DownloadNetworkAccess.allowed);
      expect(manager.tasks, hasLength(6));
      expect(
        manager.tasks.map((t) => t.pauseReason),
        everyElement(DownloadPauseReason.user),
      );
    },
  );

  test(
    'batch is durable before probing, deduplicated and network gated',
    () async {
      final directory = await Directory.systemTemp.createTemp('jive_batch');
      final store = CacheIndexStore(directory);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        if (request.url.path.endsWith('.ts')) {
          return http.Response('Gsample', 200);
        }
        return http.Response(
          '#EXTM3U\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      });
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        concurrency: 1,
        initialNetworkAccess: DownloadNetworkAccess.cellularBlocked,
        resolveSelection: (_) async => null,
      );
      try {
        await manager.initialize();
        final invalid = _selectionFor(7).copyWith(
          playbackSource: PlaybackSource(
            url: Uri.parse('https://cdn.example.com/not-hls.mp4'),
            format: PlaybackFormat.mp4,
          ),
        );
        final probe = _selectionFor(8).copyWith(
          playbackSource: PlaybackSource(
            url: Uri.parse('https://cdn.example.com/probe'),
          ),
        );
        final missingLine = PlaybackSelection(
          sourceId: 'source',
          sourceVideoId: 'video',
          title: '影片',
          playbackLineIdentity: '',
          episodeIdentity: 'episode-8',
          episode: probe.episode,
          playbackSource: probe.playbackSource,
        );
        final batch = [
          invalid,
          for (var i = 1; i <= 6; i++) _selectionFor(i),
          probe,
        ];
        final result = await manager.enqueueBatchWithResult([
          ...batch,
          missingLine,
          ...batch,
        ]);
        expect(result.created, 8);
        expect(result.duplicates, 8);
        expect(result.rejected, 1);
        expect(result.tasks, hasLength(8));
        await manager.enqueueBatch(batch);
        expect(manager.tasks, hasLength(8));
        expect(requests, isEmpty);
        final file = File('${directory.path}/$downloadTaskFileName');
        expect(jsonDecode(await file.readAsString())['tasks'], hasLength(8));
        final userTask = manager.tasks.singleWhere((t) => t.episodeId == '8');
        await manager.pause(userTask.taskId);
        final settled = manager.changes.firstWhere(
          (items) =>
              items
                  .where((t) => t.status == DownloadTaskStatus.completed)
                  .length ==
              6,
        );
        await manager.setNetworkAccess(DownloadNetworkAccess.allowed);
        await settled.timeout(const Duration(seconds: 5));
        expect(
          manager.tasks.singleWhere((t) => t.episodeId == '7').error,
          DownloadFailureReason.unsupportedFormat,
        );
        expect(
          manager.tasks.singleWhere((t) => t.episodeId == '8').pauseReason,
          DownloadPauseReason.user,
        );
        expect(requests, hasLength(12));
      } finally {
        await manager.dispose();
        await cache.flush();
        client.close();
        await directory.delete(recursive: true);
      }
    },
  );

  for (final change in [
    'none',
    'playlist',
    'segment',
    'html',
    'quality',
    'duration',
  ]) {
    test('foreground resume checks signed HLS resources: $change', () async {
      final directory = await Directory.systemTemp.createTemp('jive_signed');
      final store = CacheIndexStore(directory);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      final requests = <Uri>[];
      var refreshes = 0;
      final client = MockClient((request) async {
        final uri = request.url;
        requests.add(uri);
        if (uri.path.endsWith('.m3u8')) {
          final fresh = uri.queryParameters['token'] == 'new';
          final token = fresh && change != 'playlist' ? 'new' : 'old';
          final quality = fresh && change == 'quality' ? 'hd' : 'sd';
          final duration = fresh && change == 'duration' ? '5' : '4';
          return http.Response(
            '#EXTM3U\n#EXTINF:$duration,\na.ts?quality=$quality&token=$token\n'
            '#EXTINF:4,\nb.ts?token=$token\n#EXT-X-ENDLIST\n',
            200,
          );
        }
        if (uri.path.endsWith('b.ts')) {
          if (!started.isCompleted) {
            started.complete();
            return pending.future;
          }
          if (change != 'none' && refreshes == 0) {
            if (change == 'html') {
              return http.Response('<html>expired</html>', 200);
            }
            return http.Response('expired', 403);
          }
        }
        return http.Response('Gsegment', 200);
      });
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        concurrency: 1,
        resolveSelection: (_) async {
          refreshes++;
          return _selection().copyWith(
            playbackSource: PlaybackSource(
              url: Uri.parse(
                'https://cdn.example.com/movie/index.m3u8?token=new',
              ),
              format: PlaybackFormat.hls,
            ),
          );
        },
      );
      try {
        await manager.initialize();
        await manager.enqueue(_selection());
        await started.future.timeout(const Duration(seconds: 3));
        final original = manager.tasks.single;
        expect(original.completedResourceCount, 1);
        final completed = manager.changes
            .map((tasks) => tasks.single)
            .firstWhere((task) => task.status == DownloadTaskStatus.completed);
        await Future.wait([
          manager.pauseForBackground(),
          manager.resumeFromForeground(),
        ]);
        pending.complete(http.Response('Gstale', 200));
        final result = await completed.timeout(const Duration(seconds: 3));
        final compatible = change != 'quality' && change != 'duration';
        expect(refreshes, change == 'none' ? 0 : 1);
        expect(
          requests.where((uri) => uri.path.endsWith('.m3u8')),
          hasLength(1 + refreshes),
        );
        expect(
          requests.where((uri) => uri.path.endsWith('a.ts')),
          hasLength(compatible ? 1 : 2),
        );
        if (change == 'segment' || change == 'html') {
          expect(requests.last.queryParameters['token'], 'new');
        }
        expect(result.revisionKeyHash == original.revisionKeyHash, compatible);
        expect(
          await store
              .entryDir(original.contentKeyHash!, original.revisionKeyHash!)
              .exists(),
          compatible,
        );
        expect(result.downloadedBytes, 16);
        expect(result.completedResourceCount, 2);
        final proxy = await store.loadProxyManifest(
          result.contentKeyHash!,
          result.revisionKeyHash!,
        );
        final catalog = await cache.resourceCatalog(
          '${result.contentKeyHash}|${result.revisionKeyHash}',
        );
        expect(catalog, hasLength(2));
        for (final id in catalog.keys) {
          expect(proxy, contains('/res/$id'));
        }
      } finally {
        await manager.dispose();
        await cache.flush();
        client.close();
        await directory.delete(recursive: true);
      }
    });
  }

  test(
    'background pauses respect network policy and manual pauses after restart',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'jive_background',
      );
      final store = CacheIndexStore(directory);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      var manifests = 0;
      var segments = 0;
      final client = MockClient((request) async {
        if (request.url.path.endsWith('.m3u8')) {
          manifests++;
          return http.Response(
            '#EXTM3U\n#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST\n',
            200,
          );
        }
        segments++;
        if (segments == 2) {
          started.complete();
          return pending.future;
        }
        return http.Response('Gsegment', 200);
      });
      DownloadTaskManager createManager() => DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        concurrency: 1,
        resolveSelection: (_) async => null,
      );
      var manager = createManager();
      try {
        await manager.initialize();
        final active = await manager.enqueue(_selectionFor(1));
        await started.future.timeout(const Duration(seconds: 3));
        final manual = await manager.enqueue(_selectionFor(2));
        await manager.pause(manual.taskId);
        final queued = await manager.enqueue(_selectionFor(3));
        DownloadTask current(DownloadTask task) =>
            manager.tasks.singleWhere((t) => t.taskId == task.taskId);
        await manager.pauseForBackground();
        pending.complete(http.Response('Gstale', 200));
        expect(current(active).downloadedBytes, 8);
        expect(current(queued).pauseReason, DownloadPauseReason.lifecycle);
        await manager.setNetworkAccess(DownloadNetworkAccess.unavailable);
        await manager.resumeFromForeground();
        expect(current(active).pauseReason, DownloadPauseReason.network);
        expect(current(queued).pauseReason, DownloadPauseReason.network);
        expect(current(manual).pauseReason, DownloadPauseReason.user);
        await manager.pauseForBackground();
        await manager.setNetworkAccess(DownloadNetworkAccess.allowed);
        expect(segments, 2);
        await manager.pauseForBackground();
        await manager.dispose();
        manager = createManager();
        await manager.initialize();
        await manager.changes
            .firstWhere(
              (tasks) =>
                  tasks
                      .where(
                        (task) => task.status == DownloadTaskStatus.completed,
                      )
                      .length ==
                  2,
            )
            .timeout(const Duration(seconds: 3));
        expect(current(active).downloadedBytes, 16);
        expect(current(manual).status, DownloadTaskStatus.paused);
        expect(current(manual).pauseReason, DownloadPauseReason.user);
        expect(manifests, 2);
        expect(segments, 5);
      } finally {
        await manager.dispose();
        await cache.flush();
        client.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'removing one task preserves a revision referenced by another task',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'jive_shared_revision',
      );
      final store = CacheIndexStore(directory);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final protected = await cache.upsertDownloadEntry(
        const CacheEntry(
          contentKeyVersion: 1,
          contentKeyHash: 'shared',
          revisionKeyHash: 'revision',
          manifestFingerprint: 'fingerprint',
          sourceId: 'source',
          sourceVideoId: 'video',
          title: '影片',
          playbackLineIdentity: 'line',
          playbackLineName: 'HLS',
          episodeIdentity: 'episode',
          episodeId: '1',
          episodeName: '第1集',
        ),
      );
      await protected.ref.dispose();
      DownloadTask task(String id) => DownloadTask(
        taskId: id,
        sourceId: 'source',
        sourceVideoId: 'video',
        title: '影片',
        playbackLineIdentity: 'line',
        episodeIdentity: 'episode',
        episodeId: '1',
        episodeName: '第1集',
        status: DownloadTaskStatus.paused,
        contentKeyHash: 'shared',
        revisionKeyHash: 'revision',
      );
      await File('${directory.path}/$downloadTaskFileName').writeAsString(
        jsonEncode({
          'tasks': [task('first').toJson(), task('second').toJson()],
        }),
      );
      final client = MockClient(
        (_) async => throw StateError('unexpected network'),
      );
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        resolveSelection: (_) async => null,
      );
      try {
        await manager.initialize();
        await manager.removeTask('first');
        expect(manager.tasks.single.taskId, 'second');
        expect(
          (await cache.getEntry(protected.entry.key))?.downloadOrigin,
          isTrue,
        );
        expect(await store.entryDir('shared', 'revision').exists(), isTrue);
        await manager.removeTask('second');
        expect(await cache.getEntry(protected.entry.key), isNull);
        expect(await store.entryDir('shared', 'revision').exists(), isFalse);
      } finally {
        await manager.dispose();
        await cache.flush();
        client.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'changed download revisions are reclaimed without interrupting playback',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'jive_revision_cleanup',
      );
      final store = CacheIndexStore(directory);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      var newRevision = false;
      final client = MockClient((request) async {
        if (request.url.path.endsWith('.m3u8')) {
          return http.Response(
            newRevision
                ? '#EXTM3U\n#EXTINF:4.0,\nnew.ts\n#EXT-X-ENDLIST\n'
                : '#EXTM3U\n#EXTINF:4.0,\nold.ts\n#EXTINF:4.0,\nbroken.ts\n#EXT-X-ENDLIST\n',
            200,
          );
        }
        return http.Response(
          request.url.path.endsWith('broken.ts')
              ? '<html>invalid</html>'
              : 'Gsegment',
          200,
        );
      });
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        concurrency: 1,
        resolveSelection: (_) async => _selection(),
      );
      try {
        await manager.initialize();
        final initial = await manager.enqueue(_selection());
        Future<DownloadTask> waitFor(DownloadTaskStatus status) async {
          for (var i = 0; i < 200; i++) {
            final current = manager.tasks.single;
            if (current.status == status) return current;
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          fail('task did not reach $status: ${manager.tasks.single.status}');
        }

        final failed = await waitFor(DownloadTaskStatus.failed);
        await manager.pause(initial.taskId, waitUntilPaused: true);
        final oldKey = '${failed.contentKeyHash}|${failed.revisionKeyHash}';
        expect((await cache.getEntry(oldKey))!.completeBytes, greaterThan(0));
        final playerRef = await cache.acquire(oldKey);
        newRevision = true;
        await manager.resume(initial.taskId);
        final completed = await waitFor(DownloadTaskStatus.completed);
        expect(completed.revisionKeyHash, isNot(failed.revisionKeyHash));
        expect((await cache.getEntry(oldKey))?.downloadOrigin, isFalse);
        expect(await cache.deleteEntry(oldKey), DeleteResult.blocked);
        await playerRef.dispose();
        expect(await cache.getEntry(oldKey), isNull);
        expect(
          await store
              .entryDir(failed.contentKeyHash!, failed.revisionKeyHash!)
              .exists(),
          isFalse,
        );

        // Old releases left protected revisions with no task pointer. An explicit
        // deletion recovers those revisions of the same content too.
        final currentKey =
            '${completed.contentKeyHash}|${completed.revisionKeyHash}';
        final currentEntry = (await cache.getEntry(currentKey))!;
        final legacy = await cache.upsertDownloadEntry(
          CacheEntry.fromJson({
            ...currentEntry.toJson(),
            'revisionKeyHash': 'legacy-orphan',
          }),
        );
        await legacy.ref.dispose();
        await manager.pause(initial.taskId, waitUntilPaused: true);
        await manager.removeTask(initial.taskId);
        expect(manager.tasks, isEmpty);
        expect((await cache.stats()).entries, isEmpty);
        expect(
          await store
              .entryDir(completed.contentKeyHash!, 'legacy-orphan')
              .exists(),
          isFalse,
        );
      } finally {
        await manager.dispose();
        await cache.flush();
        client.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'download reports the source response and invalid segment precisely',
    () async {
      for (final scenario
          in <
            ({
              int status,
              String body,
              Map<String, String> headers,
              DownloadFailureReason reason,
            })
          >[
            (
              status: 403,
              body: 'forbidden',
              headers: const {},
              reason: DownloadFailureReason.sourceAccessDenied,
            ),
            (
              status: 404,
              body: 'missing',
              headers: const {},
              reason: DownloadFailureReason.sourceMissing,
            ),
            (
              status: 503,
              body: 'unavailable',
              headers: const {},
              reason: DownloadFailureReason.network,
            ),
            (
              status: 200,
              body: '<html>expired</html>',
              headers: const {},
              reason: DownloadFailureReason.resourceInvalid,
            ),
            (
              status: 200,
              body: 'Gsegment',
              headers: const {'content-length': '100'},
              reason: DownloadFailureReason.resourceTruncated,
            ),
          ]) {
        final directory = Directory.systemTemp.createTempSync(
          'jive_download_failure_test',
        );
        final store = CacheIndexStore(directory);
        final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
        await cache.initialize();
        final client = MockClient((request) async {
          if (request.url.path.endsWith('.m3u8')) {
            return http.Response(
              '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
              200,
            );
          }
          return http.Response(
            scenario.body,
            scenario.status,
            headers: scenario.headers,
          );
        });
        final manager = DownloadTaskManager(
          store: store,
          cacheManager: cache,
          client: client,
          resolveSelection: (_) async => _selection(),
        );
        await manager.initialize();
        final task = await manager.enqueue(_selection());
        DownloadTask current = task;
        for (var i = 0; i < 100; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          current = manager.tasks.firstWhere(
            (item) => item.taskId == task.taskId,
          );
          if (current.status == DownloadTaskStatus.failed) break;
        }
        expect(current.status, DownloadTaskStatus.failed);
        expect(current.error, scenario.reason);
        expect(downloadFailureText(current.error), isNotEmpty);
        await manager.dispose();
        await cache.flush();
        directory.deleteSync(recursive: true);
      }
    },
  );

  test('failure messages distinguish storage, source, and offline files', () {
    expect(downloadFailureText(DownloadFailureReason.quotaExceeded), '存储空间不足');
    expect(
      downloadFailureText(DownloadFailureReason.localWriteFailed),
      '本地文件写入失败，请检查设备存储',
    );
    expect(
      downloadFailureText(DownloadFailureReason.resourceInvalid),
      '视频分片内容异常，请切换线路重试',
    );
    expect(
      downloadFailureText(DownloadFailureReason.resourceTruncated),
      '视频分片下载不完整，请重试',
    );
    expect(
      downloadFailureText(DownloadFailureReason.invalidEncryptionKey),
      '视频密钥内容异常，请切换线路',
    );
    expect(
      downloadFailureText(DownloadFailureReason.offlineFilesIncomplete),
      '离线文件不完整，请重试下载',
    );
  });

  test('cellular gate waits and supports a one-time task override', () async {
    final directory = Directory.systemTemp.createTempSync(
      'jive_download_cellular_test',
    );
    final store = CacheIndexStore(directory);
    final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
    await cache.initialize();
    final requested = <String>[];
    final client = MockClient((request) async {
      requested.add(request.url.toString());
      if (request.url.path.endsWith('.m3u8')) {
        return http.Response(
          '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      }
      return http.Response('Gsegment', 200);
    });
    final manager = DownloadTaskManager(
      store: store,
      cacheManager: cache,
      client: client,
      resolveSelection: (_) async => _selection(),
      initialNetworkAccess: DownloadNetworkAccess.cellularBlocked,
    );
    await manager.initialize();

    final task = await manager.enqueue(_selection());
    expect(task.status, DownloadTaskStatus.paused);
    expect(task.pauseReason, DownloadPauseReason.network);
    expect(requested, isEmpty);
    expect(
      await manager.resume(task.taskId),
      DownloadResumeResult.blockedByCellular,
    );

    expect(
      await manager.resume(task.taskId, allowCellularOnce: true),
      DownloadResumeResult.started,
    );
    for (var i = 0; i < 100; i++) {
      if (manager.tasks.single.status == DownloadTaskStatus.completed) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(manager.tasks.single.status, DownloadTaskStatus.completed);
    expect(requested, isNotEmpty);

    await manager.dispose();
    await cache.flush();
    directory.deleteSync(recursive: true);
  });

  test('AES-128 key and encrypted segments remain playable offline', () async {
    final directory = Directory.systemTemp.createTempSync(
      'jive_download_aes_test',
    );
    final store = CacheIndexStore(directory);
    final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
    await cache.initialize();
    final requested = <String>[];
    final client = MockClient((request) async {
      requested.add(request.url.toString());
      if (request.url.path.endsWith('.m3u8')) {
        return http.Response(_aesManifest, 200);
      }
      if (request.url.path.endsWith('enc.key')) {
        return http.Response.bytes(List<int>.generate(16, (i) => i), 200);
      }
      return http.Response('encrypted-segment', 200);
    });
    final manager = DownloadTaskManager(
      store: store,
      cacheManager: cache,
      client: client,
      resolveSelection: (_) async => _selection(),
    );
    await manager.initialize();
    await manager.enqueue(_selection());
    for (var i = 0; i < 100; i++) {
      if (manager.tasks.single.status == DownloadTaskStatus.completed) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final completed = manager.tasks.single;
    expect(completed.status, DownloadTaskStatus.completed);
    expect(completed.expectedResourceCount, 2);
    expect(requested.any((url) => url.endsWith('/enc.key')), isTrue);
    final entry = await cache.getEntry(
      '${completed.contentKeyHash}|${completed.revisionKeyHash}',
    );
    final catalog = await cache.resourceCatalog(entry!.key);
    final keyRecord = catalog.values.singleWhere(
      (record) => record.ext == 'key',
    );
    expect(keyRecord.size, 16);
    final playable = await store.loadProxyManifest(
      entry.contentKeyHash,
      entry.revisionKeyHash,
    );
    expect(playable, contains('#EXT-X-KEY:METHOD=AES-128'));
    expect(playable, contains('/res/sha256:'));
    expect(playable, isNot(contains('URI="enc.key"')));

    final proxy = LocalProxyServer();
    await proxy.start();
    final offline = await PlaybackSession.prepare(
      selection: _selection(),
      proxy: proxy,
      parser: HlsParser(
        client: MockClient((_) async => throw StateError('offline')),
      ),
      client: MockClient((_) async => throw StateError('offline')),
      cacheManager: cache,
      store: store,
    );
    expect(offline.status.mode.name, 'cachePlayback');
    expect(offline.session, isNotNull);
    final keyPath = RegExp(
      r'URI="(/play/[^\s"]+/res/sha256:[0-9a-f]{64})"',
    ).firstMatch(offline.session!.route.proxyManifest)?.group(1);
    expect(keyPath, isNotNull);
    final localClient = http.Client();
    final keyResponse = await localClient.get(
      Uri.parse('http://127.0.0.1:${proxy.port}$keyPath'),
    );
    expect(keyResponse.statusCode, 200);
    expect(keyResponse.bodyBytes, hasLength(16));
    localClient.close();
    await offline.session!.close(proxy);
    await proxy.close();
    await manager.dispose();
    await cache.flush();
    directory.deleteSync(recursive: true);
  });

  test(
    'paused task cancels its pending request and resumes after restart',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'jive_download_offline_resume_test',
      );
      final store = CacheIndexStore(directory);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final segmentStarted = Completer<void>();
      final releaseSegment = Completer<void>();
      final firstClient = MockClient((request) async {
        if (request.url.path.endsWith('.m3u8')) {
          return http.Response(
            '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
            200,
          );
        }
        if (!segmentStarted.isCompleted) segmentStarted.complete();
        await releaseSegment.future;
        return http.Response('Gsegment', 200);
      });
      final firstManager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: firstClient,
        resolveSelection: (_) async => null,
      );
      await firstManager.initialize();
      final task = await firstManager.enqueue(_selection());
      await segmentStarted.future;
      var pauseCompleted = false;
      final pauseFuture = firstManager
          .pause(task.taskId, waitUntilPaused: true)
          .whenComplete(() => pauseCompleted = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await pauseFuture;
      expect(pauseCompleted, isTrue);
      releaseSegment.complete();
      for (var i = 0; i < 100; i++) {
        if (firstManager.tasks.single.status == DownloadTaskStatus.paused) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(firstManager.tasks.single.status, DownloadTaskStatus.paused);
      await firstManager.dispose();
      await cache.flush();

      final restoredCache = CacheManager(
        store: store,
        diskSpace: _FakeDiskSpace(),
      );
      await restoredCache.initialize();
      var manifestHits = 0;
      var segmentHits = 0;
      final restoredManager = DownloadTaskManager(
        store: store,
        cacheManager: restoredCache,
        client: MockClient((request) async {
          if (request.url.path.endsWith('.m3u8')) {
            manifestHits++;
            return http.Response(
              '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
              200,
            );
          }
          segmentHits++;
          return http.Response('Gsegment', 200);
        }),
        resolveSelection: (_) async => null,
      );
      await restoredManager.initialize();
      await restoredManager.resume(task.taskId);
      for (var i = 0; i < 100; i++) {
        if (restoredManager.tasks.single.status ==
            DownloadTaskStatus.completed) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(restoredManager.tasks.single.status, DownloadTaskStatus.completed);
      expect(manifestHits, 0);
      expect(segmentHits, 1);
      await restoredManager.dispose();
      await restoredCache.flush();
      directory.deleteSync(recursive: true);
    },
  );

  test(
    'pause releases a hung request and immediate resume starts anew',
    () async {
      final directory = Directory.systemTemp.createTempSync('jive_cancel_test');
      final store = CacheIndexStore(directory);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final firstSegment = Completer<http.Response>();
      final started = Completer<void>();
      var segmentRequests = 0;
      final client = MockClient((request) async {
        if (request.url.path.endsWith('.m3u8')) {
          return http.Response(
            '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
            200,
          );
        }
        segmentRequests++;
        if (segmentRequests == 1) {
          started.complete();
          return firstSegment.future;
        }
        return http.Response('Gsegment', 200);
      });
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        resolveSelection: (_) async => _selection(),
        concurrency: 1,
      );
      await manager.initialize();
      final task = await manager.enqueue(_selection());
      await started.future;
      await manager.pause(task.taskId, waitUntilPaused: true);
      expect(manager.tasks.single.status, DownloadTaskStatus.paused);
      await manager.resume(task.taskId);
      for (var i = 0; i < 100; i++) {
        if (manager.tasks.single.status == DownloadTaskStatus.completed) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(manager.tasks.single.status, DownloadTaskStatus.completed);
      expect(segmentRequests, 2);
      firstSegment.complete(http.Response('Gstale', 200));
      await manager.dispose();
      await cache.flush();
      directory.deleteSync(recursive: true);
    },
  );

  test('expired segment retries with fresh source and manifest', () async {
    final directory = Directory.systemTemp.createTempSync('jive_refresh_test');
    final store = CacheIndexStore(directory);
    final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
    await cache.initialize();
    final requested = <String>[];
    final client = MockClient((request) async {
      requested.add(request.url.toString());
      if (request.url.path.endsWith('.m3u8')) {
        final segment = request.url.path.contains('/fresh/')
            ? 'fresh.ts'
            : 'expired.ts';
        return http.Response(
          '#EXTM3U\n#EXTINF:4.0,\n$segment\n#EXT-X-ENDLIST\n',
          200,
        );
      }
      if (request.url.path.endsWith('expired.ts')) {
        return http.Response('expired', 403);
      }
      return http.Response('Gsegment', 200);
    });
    final fresh = _selection().copyWith(
      playbackSource: PlaybackSource(
        url: Uri.parse('https://cdn.example.com/fresh/index.m3u8'),
        format: PlaybackFormat.hls,
      ),
    );
    var resolutions = 0;
    final manager = DownloadTaskManager(
      store: store,
      cacheManager: cache,
      client: client,
      resolveSelection: (_) async {
        resolutions++;
        return fresh;
      },
    );
    await manager.initialize();
    await manager.enqueue(_selection());
    for (var i = 0; i < 100; i++) {
      if (manager.tasks.single.status == DownloadTaskStatus.completed) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(manager.tasks.single.status, DownloadTaskStatus.completed);
    expect(
      manager.tasks.single.playbackUrl,
      fresh.playbackSource.url.toString(),
    );
    expect(resolutions, 1);
    expect(requested.any((url) => url.endsWith('/fresh/fresh.ts')), isTrue);
    await manager.dispose();
    await cache.flush();
    directory.deleteSync(recursive: true);
  });

  test('connection timeout releases a request before the watchdog', () async {
    final directory = Directory.systemTemp.createTempSync('jive_connect_test');
    final store = CacheIndexStore(directory);
    final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
    await cache.initialize();
    final pending = <Completer<http.Response>>[];
    final client = MockClient((request) async {
      if (request.url.path.endsWith('.m3u8')) {
        return http.Response(
          '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      }
      final response = Completer<http.Response>();
      pending.add(response);
      return response.future;
    });
    final manager = DownloadTaskManager(
      store: store,
      cacheManager: cache,
      client: client,
      resolveSelection: (_) async => _selection(),
      connectionTimeout: const Duration(milliseconds: 60),
      stallTimeout: const Duration(seconds: 2),
    );
    await manager.initialize();
    await manager.enqueue(_selection());
    for (var i = 0; i < 100; i++) {
      if (manager.tasks.single.status == DownloadTaskStatus.failed) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(manager.tasks.single.status, DownloadTaskStatus.failed);
    expect(manager.tasks.single.error, DownloadFailureReason.network);
    expect(pending.length, 2);
    for (final response in pending) {
      response.complete(http.Response('Gstale', 200));
    }
    await manager.dispose();
    await cache.flush();
    directory.deleteSync(recursive: true);
  });

  test('zero-byte watchdog fails instead of staying downloading', () async {
    final directory = Directory.systemTemp.createTempSync('jive_stall_test');
    final store = CacheIndexStore(directory);
    final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
    await cache.initialize();
    final pending = <Completer<http.Response>>[];
    final client = MockClient((request) async {
      if (request.url.path.endsWith('.m3u8')) {
        return http.Response(
          '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      }
      final response = Completer<http.Response>();
      pending.add(response);
      return response.future;
    });
    final manager = DownloadTaskManager(
      store: store,
      cacheManager: cache,
      client: client,
      resolveSelection: (_) async => _selection(),
      connectionTimeout: const Duration(seconds: 2),
      stallTimeout: const Duration(milliseconds: 80),
    );
    await manager.initialize();
    await manager.enqueue(_selection());
    for (var i = 0; i < 100; i++) {
      if (manager.tasks.single.status == DownloadTaskStatus.failed) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(manager.tasks.single.status, DownloadTaskStatus.failed);
    expect(manager.tasks.single.error, DownloadFailureReason.stalled);
    expect(pending.length, 2);
    for (final response in pending) {
      response.complete(http.Response('Gstale', 200));
    }
    await manager.dispose();
    await cache.flush();
    directory.deleteSync(recursive: true);
  });

  test(
    'a response body that stops sending bytes hits the idle timeout',
    () async {
      final directory = Directory.systemTemp.createTempSync('jive_idle_test');
      final store = CacheIndexStore(directory);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      final hangingBodies = <StreamController<List<int>>>[];
      final client = MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('.m3u8')) {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
              ),
            ),
            200,
          );
        }
        final body = StreamController<List<int>>();
        hangingBodies.add(body);
        return http.StreamedResponse(body.stream, 200);
      });
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        resolveSelection: (_) async => _selection(),
        resourceIdleTimeout: const Duration(milliseconds: 60),
        stallTimeout: const Duration(seconds: 2),
      );
      await manager.initialize();
      await manager.enqueue(_selection());
      for (var i = 0; i < 100; i++) {
        if (manager.tasks.single.status == DownloadTaskStatus.failed) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(manager.tasks.single.status, DownloadTaskStatus.failed);
      expect(manager.tasks.single.error, DownloadFailureReason.stalled);
      expect(hangingBodies.length, 2);
      for (final body in hangingBodies) {
        await body.close();
      }
      await manager.dispose();
      await cache.flush();
      directory.deleteSync(recursive: true);
    },
  );

  test(
    'a continuous slow response hits the total timeout and cancels its stream',
    () async {
      final directory = Directory.systemTemp.createTempSync('jive_total_test');
      final store = CacheIndexStore(directory);
      final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await cache.initialize();
      var cancelledStreams = 0;
      final client = MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('.m3u8')) {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
              ),
            ),
            200,
          );
        }
        late Timer timer;
        final body = StreamController<List<int>>(
          onCancel: () {
            timer.cancel();
            cancelledStreams++;
          },
        );
        timer = Timer.periodic(
          const Duration(milliseconds: 10),
          (_) => body.add([0x47]),
        );
        return http.StreamedResponse(body.stream, 200);
      });
      final manager = DownloadTaskManager(
        store: store,
        cacheManager: cache,
        client: client,
        resolveSelection: (_) async => _selection(),
        resourceIdleTimeout: const Duration(seconds: 2),
        resourceTotalTimeout: const Duration(milliseconds: 80),
        stallTimeout: const Duration(seconds: 2),
      );
      await manager.initialize();
      await manager.enqueue(_selection());
      for (var i = 0; i < 100; i++) {
        if (manager.tasks.single.status == DownloadTaskStatus.failed) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(manager.tasks.single.status, DownloadTaskStatus.failed);
      expect(manager.tasks.single.error, DownloadFailureReason.network);
      expect(cancelledStreams, 2);
      expect(manager.tasks.single.downloadedBytes, 0);
      await manager.dispose();
      await cache.flush();
      directory.deleteSync(recursive: true);
    },
  );

  test('download concurrency is bounded across tasks', () async {
    final directory = Directory.systemTemp.createTempSync(
      'jive_download_concurrency_test',
    );
    final store = CacheIndexStore(directory);
    final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
    await cache.initialize();
    var activeSegments = 0;
    var maxActiveSegments = 0;
    final client = MockClient((request) async {
      if (request.url.path.endsWith('.m3u8')) {
        return http.Response(
          '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      }
      activeSegments++;
      if (activeSegments > maxActiveSegments) {
        maxActiveSegments = activeSegments;
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      activeSegments--;
      return http.Response('Gsegment', 200);
    });
    final manager = DownloadTaskManager(
      store: store,
      cacheManager: cache,
      client: client,
      resolveSelection: (_) async => null,
      concurrency: 2,
    );
    await manager.initialize();
    for (var i = 0; i < 4; i++) {
      await manager.enqueue(_selectionFor(i));
    }
    expect(
      manager.tasks.where((task) => task.status == DownloadTaskStatus.queued),
      isNotEmpty,
    );
    for (var i = 0; i < 200; i++) {
      if (manager.tasks.every(
        (task) => task.status == DownloadTaskStatus.completed,
      )) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(
      manager.tasks.every(
        (task) => task.status == DownloadTaskStatus.completed,
      ),
      isTrue,
    );
    expect(maxActiveSegments, lessThanOrEqualTo(2));
    await manager.dispose();
    await cache.flush();
    directory.deleteSync(recursive: true);
  });

  test('download filters ads upfront and stays offline playable', () async {
    final directory = Directory.systemTemp.createTempSync('jive_download_test');
    final store = CacheIndexStore(directory);
    final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
    await cache.initialize();
    final requested = <String>[];
    final client = MockClient((request) async {
      requested.add(request.url.toString());
      if (request.url.path.endsWith('.m3u8')) {
        return http.Response(_manifest, 200);
      }
      return http.Response('Gsegment:${request.url.path}', 200);
    });
    final manager = DownloadTaskManager(
      store: store,
      cacheManager: cache,
      client: client,
      resolveSelection: (_) async => _selection(),
    );
    await manager.initialize();
    final task = await manager.enqueue(_selection());

    DownloadTask current = task;
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      current = manager.tasks.firstWhere((item) => item.taskId == task.taskId);
      if (current.status == DownloadTaskStatus.completed ||
          current.status == DownloadTaskStatus.failed) {
        break;
      }
    }
    // ignore: avoid_print

    expect(current.status, DownloadTaskStatus.completed);
    // 先过滤再下载：广告分片不请求、不占缓存，只下载正片分片。
    expect(requested.where((url) => url.contains('/ads/')), isEmpty);
    expect(current.filterVersion, 1);
    final entry = await cache.getEntry(
      '${current.contentKeyHash}|${current.revisionKeyHash}',
    );
    expect(entry?.offlinePlayable, isTrue);
    expect(entry?.finalizationRequired, isFalse);
    expect(entry?.filterVersion, 1);
    final source = await store.loadSourceManifest(
      current.contentKeyHash!,
      current.revisionKeyHash!,
    );
    final playable = await store.loadProxyManifest(
      current.contentKeyHash!,
      current.revisionKeyHash!,
    );
    expect(source, contains('/ads/0001.ts'));
    expect(playable, isNot(contains('/ads/0001.ts')));
    expect(
      await File(
        '${store.entryDir(current.contentKeyHash!, current.revisionKeyHash!).path}/timeline.json',
      ).readAsString(),
      contains('"filterVersion":1'),
    );

    final proxy = LocalProxyServer();
    await proxy.start();
    final offline = await PlaybackSession.prepare(
      selection: _selection(),
      proxy: proxy,
      parser: HlsParser(
        client: MockClient((_) async => throw StateError('offline')),
      ),
      client: MockClient((_) async => throw StateError('offline')),
      cacheManager: cache,
      store: store,
    );
    expect(offline.status.mode.name, 'cachePlayback');
    expect(offline.session, isNotNull);
    expect(offline.session!.route.proxyManifest, isNot(contains('/ads/')));
    final localClient = http.Client();
    final manifestResponse = await localClient.get(
      Uri.parse(offline.session!.proxyManifestUrl),
    );
    expect(manifestResponse.statusCode, 200);
    final resourcePath = RegExp(
      r'(/play/[^\s]+/res/sha256:[0-9a-f]{64})',
    ).firstMatch(manifestResponse.body)?.group(1);
    expect(resourcePath, isNotNull);
    final resourceResponse = await localClient.get(
      Uri.parse('http://127.0.0.1:${proxy.port}${resourcePath!}'),
    );
    expect(resourceResponse.statusCode, 200);
    expect(resourceResponse.body, isNotEmpty);
    localClient.close();
    await offline.session!.close(proxy);
    await proxy.close();
    await manager.dispose();
    await cache.flush();

    final catalog = await cache.resourceCatalog(entry!.key);
    final missing = catalog.entries.first;
    await store
        .resourceFile(
          entry.contentKeyHash,
          entry.revisionKeyHash,
          missing.key,
          missing.value.ext,
        )
        .delete();
    final restoredCache = CacheManager(
      store: store,
      diskSpace: _FakeDiskSpace(),
    );
    await restoredCache.initialize();
    final restoredManager = DownloadTaskManager(
      store: store,
      cacheManager: restoredCache,
      client: MockClient((_) async => throw StateError('offline')),
      resolveSelection: (_) async => null,
    );
    await restoredManager.initialize();
    final restoredTask = restoredManager.tasks.single;
    expect(restoredTask.status, DownloadTaskStatus.paused);
    expect(
      restoredTask.completedResourceCount,
      entry.expectedResourceCount - 1,
    );
    await restoredManager.dispose();
    await restoredCache.flush();
    directory.deleteSync(recursive: true);
  });

  test('download reuses segments cached by a streaming session', () async {
    final directory = Directory.systemTemp.createTempSync(
      'jive_unified_revision_test',
    );
    final store = CacheIndexStore(directory);
    final cache = CacheManager(store: store, diskSpace: _FakeDiskSpace());
    await cache.initialize();
    final requested = <String>[];
    final client = MockClient((request) async {
      requested.add(request.url.toString());
      if (request.url.path.endsWith('.m3u8')) {
        return http.Response(_manifest, 200);
      }
      return http.Response('Gsegment:${request.url.path}', 200);
    });

    // 第一步：模拟在线播放——流式会话拉取第一个正片分片并写穿缓存。
    final proxy = LocalProxyServer();
    await proxy.start();
    final preparation = await PlaybackSession.prepare(
      selection: _selection(),
      proxy: proxy,
      parser: HlsParser(
        client: client,
        adFilter: const AdFilter(enabled: true),
      ),
      client: client,
      cacheManager: cache,
      store: store,
    );
    expect(preparation.status.mode.name, 'streamingAndCaching');
    final session = preparation.session!;
    final firstSegment = Uri.parse('https://cdn.example.com/movie/0000.ts');
    final firstId = HlsParser.resourceId(firstSegment);
    final streamed = await session.route.fetcher!.fetch(
      origin: firstSegment,
      resourceId: firstId,
      ext: 'ts',
    );
    await streamed.body.drain<void>();
    final streamingRevision = session.route.fetcher!.revisionKeyHash;
    await session.close(proxy);
    await proxy.close();
    expect(requested.where((url) => url.contains('0000.ts')), hasLength(1));

    // 第二步：下载同一集——revision 应与流式缓存一致，已缓存分片不重下。
    final manager = DownloadTaskManager(
      store: store,
      cacheManager: cache,
      client: client,
      resolveSelection: (_) async => _selection(),
    );
    await manager.initialize();
    final task = await manager.enqueue(_selection());
    DownloadTask current = task;
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      current = manager.tasks.firstWhere((item) => item.taskId == task.taskId);
      if (current.status == DownloadTaskStatus.completed ||
          current.status == DownloadTaskStatus.failed) {
        break;
      }
    }

    expect(current.status, DownloadTaskStatus.completed);
    // 统一 revision：下载与流式缓存落在同一个目录。
    expect(current.revisionKeyHash, streamingRevision);
    // 已缓存的 0000.ts 没有第二次请求。
    expect(requested.where((url) => url.contains('0000.ts')), hasLength(1));
    // 其余正片分片补齐，广告分片不下载。
    expect(requested.where((url) => url.contains('/ads/')), isEmpty);
    final entry = await cache.getEntry(
      '${current.contentKeyHash}|${current.revisionKeyHash}',
    );
    expect(entry?.offlinePlayable, isTrue);

    await manager.dispose();
    await cache.flush();
    directory.deleteSync(recursive: true);
  });
}

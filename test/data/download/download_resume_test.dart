import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/cache/cache_index.dart';
import 'package:jive/data/cache/cache_manager.dart';
import 'package:jive/data/download/download_network_policy.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/domain/playback_selection.dart';
import 'package:jive/domain/playback_source.dart';
import 'package:jive/domain/video.dart';

class _Disk implements DiskSpaceProvider {
  @override
  Future<int> availableBytes() async => 20 << 30;
  @override
  Future<int?> platformCacheLimitBytes() async => null;
  @override
  Future<int?> totalCapacityBytes() async => 64 << 30;
}

class _DelayedStore extends CacheIndexStore {
  _DelayedStore(super.root);
  final reading = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String?> loadSourceManifest(String content, String revision) async {
    if (!reading.isCompleted) reading.complete();
    await release.future;
    return super.loadSourceManifest(content, revision);
  }
}

PlaybackSelection _selection(int version) {
  final url = 'https://cdn.example.com/index.m3u8?token=$version';
  return PlaybackSelection(
    sourceId: 'source',
    sourceVideoId: 'video',
    title: '影片',
    playbackLineIdentity: 'line',
    episodeIdentity: 'episode',
    episode: Episode(id: '1', name: '第1集', identity: 'episode', url: url),
    playbackSource: PlaybackSource(
      url: Uri.parse(url),
      format: PlaybackFormat.hls,
    ),
  );
}

void main() {
  late Directory directory;
  late CacheIndexStore store;
  late CacheManager cache;
  late DownloadTaskManager manager;
  late List<String> requests;
  late int refreshes;
  late bool encrypted;
  late bool offlineManifest;
  late bool keepUrl;
  late bool htmlManifest;
  late FutureOr<http.Response> Function(String name, int version) respond;

  Future<void> open({int concurrency = 1}) async {
    cache = CacheManager(store: store, diskSpace: _Disk());
    await cache.initialize();
    manager = DownloadTaskManager(
      store: store,
      cacheManager: cache,
      concurrency: concurrency,
      resolveSelection: (_) async {
        refreshes++;
        return offlineManifest ? null : _selection(keepUrl ? 0 : refreshes);
      },
      client: MockClient((request) async {
        final name = request.url.pathSegments.last;
        final version = int.parse(request.url.queryParameters['token']!);
        requests.add('$name:$version');
        if (name != 'index.m3u8') return respond(name, version);
        if (offlineManifest) return http.Response('unavailable', 503);
        if (htmlManifest && version == 0) {
          return http.Response('<html>expired</html>', 200);
        }
        final key = encrypted
            ? '#EXT-X-KEY:METHOD=AES-128,URI="enc.key?token=$version",IV=0x00000000000000000000000000000000\n'
            : '';
        final segments = [
          'a',
          'b',
          'c',
        ].map((n) => '#EXTINF:4,\n$n.ts?token=$version\n').join();
        return http.Response('#EXTM3U\n$key$segments#EXT-X-ENDLIST\n', 200);
      }),
    );
    await manager.initialize();
  }

  Future<void> close() async {
    await manager.dispose();
    manager.client.close();
    await cache.flush();
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('jive_download_resume');
    store = CacheIndexStore(directory);
    requests = [];
    refreshes = 0;
    encrypted = false;
    offlineManifest = false;
    keepUrl = false;
    htmlManifest = false;
    await open();
  });
  tearDown(() async {
    await close();
    await directory.delete(recursive: true);
  });

  Future<DownloadTask> finish() async {
    bool done(DownloadTask task) =>
        task.status == DownloadTaskStatus.completed ||
        task.status == DownloadTaskStatus.failed;
    if (done(manager.tasks.single)) return manager.tasks.single;
    return manager.changes
        .map((list) => list.single)
        .firstWhere(done)
        .timeout(const Duration(seconds: 5));
  }

  test(
    'HTTP 200 error pages refresh the manifest instead of reporting live',
    () async {
      htmlManifest = true;
      respond = (_, _) => http.Response('Gsegment', 200);
      await manager.enqueue(_selection(0));
      expect((await finish()).status, DownloadTaskStatus.completed);
      expect(refreshes, 1);
      expect(requests.take(2), ['index.m3u8:0', 'index.m3u8:1']);
    },
  );

  test(
    'a transient manifest failure can still fill gaps from a verified copy',
    () async {
      respond = (name, _) {
        if (name == 'b.ts' && !offlineManifest) {
          offlineManifest = true;
          return http.Response('unavailable', 503);
        }
        return http.Response('Gsegment', 200);
      };
      await manager.enqueue(_selection(0));
      expect((await finish()).status, DownloadTaskStatus.completed);
      expect(refreshes, 1);
      expect(requests.where((r) => r == 'a.ts:0'), hasLength(1));
      expect(requests.where((r) => r == 'b.ts:0'), hasLength(2));
    },
  );

  test(
    'blocking cellular during manifest I/O prevents a new detail request',
    () async {
      await close();
      final gate = _DelayedStore(directory);
      store = gate;
      await open();
      respond = (_, _) => http.Response('expired', 403);
      final task = await manager.enqueue(_selection(0));
      try {
        await gate.reading.future.timeout(const Duration(seconds: 5));
        await manager.setNetworkAccess(DownloadNetworkAccess.cellularBlocked);
      } finally {
        gate.release.complete();
      }
      await manager.pause(
        task.taskId,
        reason: DownloadPauseReason.network,
        waitUntilPaused: true,
      );
      expect(refreshes, 0);
      expect(manager.tasks.single.pauseReason, DownloadPauseReason.network);
    },
  );

  test(
    'manifest outage cannot mix encrypted segments after a key rotation',
    () async {
      encrypted = true;
      respond = (name, _) {
        if (name == 'b.ts' && !offlineManifest) {
          offlineManifest = true;
          return http.Response('unavailable', 503);
        }
        return http.Response.bytes(
          List.filled(16, offlineManifest ? 9 : 2),
          200,
        );
      };
      await manager.enqueue(_selection(0));
      expect(
        (await finish()).error,
        DownloadFailureReason.invalidEncryptionKey,
      );
      expect(requests.where((r) => r == 'b.ts:0'), hasLength(1));
      expect(requests.where((r) => r == 'enc.key:0'), hasLength(2));
    },
  );

  test(
    'one refresh per interruption when committed progress advances',
    () async {
      respond = (name, version) {
        if (name == 'b.ts' && version < 1 || name == 'c.ts' && version < 2) {
          return http.Response('expired', 403);
        }
        return http.Response('Gsegment', 200);
      };
      await manager.enqueue(_selection(0));
      expect((await finish()).status, DownloadTaskStatus.completed);
      expect(refreshes, 2);
      expect(requests.where((r) => r.endsWith('.ts:2')), ['c.ts:2']);
      expect(requests.where((r) => r.startsWith('a.ts:')), ['a.ts:0']);
    },
  );

  test('permanent expiry stops after one refresh without progress', () async {
    respond = (name, version) => name == 'b.ts'
        ? http.Response('expired', 403)
        : http.Response('Gsegment', 200);
    await manager.enqueue(_selection(0));
    final task = await finish();
    expect(task.error, DownloadFailureReason.sourceAccessDenied);
    expect(task.completedResourceCount, 1);
    expect(refreshes, 1);
  });

  for (final corrupt in [false, true]) {
    test(
      corrupt
          ? 'corrupt signed URLs fall back to the original plan and refresh without losing progress'
          : 'restart keeps refreshed URLs while resolver and manifest are unavailable',
      () async {
        final started = Completer<void>();
        final pending = Completer<http.Response>();
        respond = (name, version) {
          if (name != 'a.ts' && version == 0) {
            return http.Response('expired', 403);
          }
          if (name == 'c.ts' && !started.isCompleted) {
            started.complete();
            return pending.future;
          }
          return http.Response('Gsegment', 200);
        };
        final task = await manager.enqueue(_selection(0));
        await started.future.timeout(const Duration(seconds: 5));
        await manager.pause(task.taskId, waitUntilPaused: true);
        pending.complete(http.Response('Gstale', 200));
        final paused = manager.tasks.single;
        expect(paused.completedResourceCount, 2);
        await close();
        if (corrupt) {
          final dir = store.entryDir(
            paused.contentKeyHash!,
            paused.revisionKeyHash!,
          );
          await File(
            '${dir.path}/download_origins.json',
          ).writeAsString('{"urls":');
        }
        offlineManifest = !corrupt;
        requests.clear();
        await open();
        await manager.resume(task.taskId);
        final result = await finish();
        expect(result.status, DownloadTaskStatus.completed);
        expect(result.revisionKeyHash, paused.revisionKeyHash);
        expect(
          requests,
          corrupt ? ['c.ts:0', 'index.m3u8:2', 'c.ts:2'] : ['c.ts:1'],
        );
        expect(refreshes, corrupt ? 2 : 1);
      },
    );
  }

  for (final target in ['enc.key', 'b.ts']) {
    for (final body in ['<html>expired</html>', '{"error":"gone"}']) {
      test(
        'rejects expired $target response $body and retries with a fresh URL',
        () async {
          encrypted = true;
          final started = Completer<void>();
          final pending = Completer<http.Response>();
          respond = (name, version) {
            if (name == target && version == 0) {
              if (!started.isCompleted) {
                started.complete();
                return pending.future;
              }
              return http.Response(
                body,
                200,
                headers: {'content-type': 'application/octet-stream'},
              );
            }
            return http.Response.bytes(
              List.filled(16, name == 'enc.key' ? 3 : 5),
              200,
            );
          };
          final task = await manager.enqueue(_selection(0));
          await started.future.timeout(const Duration(seconds: 5));
          await manager.pause(task.taskId, waitUntilPaused: true);
          pending.complete(http.Response('stale', 403));
          await manager.resume(task.taskId);
          final result = await finish();
          expect(result.status, DownloadTaskStatus.completed);
          expect(refreshes, 1);
          expect(requests, contains('$target:1'));
          final files = store
              .resourcesDir(result.contentKeyHash!, result.revisionKeyHash!)
              .listSync()
              .whereType<File>();
          expect(files, hasLength(4));
          for (final file in files) {
            expect(
              await file.readAsBytes(),
              List.filled(16, file.path.endsWith('.key') ? 3 : 5),
            );
          }
        },
      );
    }
  }

  for (final rotate in [false, true]) {
    test(
      'refreshed AES key selects compatible resources (rotation: $rotate)',
      () async {
        encrypted = true;
        respond = (name, version) {
          if (name == 'b.ts' && version == 0) {
            return http.Response('expired', 403);
          }
          return http.Response.bytes(
            List.filled(16, rotate ? version + 1 : 1),
            200,
          );
        };
        await manager.enqueue(_selection(0));
        final result = await finish();
        expect(result.status, DownloadTaskStatus.completed);
        expect(requests.where((r) => r == 'enc.key:1'), hasLength(1));
        expect(requests.contains('a.ts:1'), rotate);
        final files = store
            .resourcesDir(result.contentKeyHash!, result.revisionKeyHash!)
            .listSync()
            .whereType<File>();
        expect(files, hasLength(4));
        for (final file in files) {
          expect(await file.readAsBytes(), List.filled(16, rotate ? 2 : 1));
        }
      },
    );
  }

  test(
    'same manifest with a different key cannot mix encrypted resources',
    () async {
      encrypted = true;
      keepUrl = true;
      respond = (name, version) {
        if (name == 'b.ts' && refreshes == 0) {
          return http.Response('expired', 403);
        }
        return http.Response.bytes(List.filled(16, refreshes + 1), 200);
      };
      await manager.enqueue(_selection(0));
      final result = await finish();
      expect(result.error, DownloadFailureReason.invalidEncryptionKey);
      expect(refreshes, 1);
      expect(result.completedResourceCount, 2);
      expect(requests.where((r) => r.startsWith('b.ts')), hasLength(1));
      expect(await cache.findOffline(result.contentKeyHash!, ''), isNull);
    },
  );

  test('concurrent workers never commit media before a valid key', () async {
    await close();
    await open(concurrency: 5);
    encrypted = true;
    respond = (name, version) async {
      if (name == 'enc.key') {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return http.Response('invalid', 200);
      }
      return http.Response.bytes(List.filled(16, 3), 200);
    };
    await manager.enqueue(_selection(0));
    final result = await finish();
    expect(result.error, DownloadFailureReason.invalidEncryptionKey);
    expect(refreshes, 1);
    expect(requests.where((r) => r.contains('.ts:')), isEmpty);
    expect(result.downloadedBytes, 0);
  });

  test('permanent HTML expiry never becomes offline playable', () async {
    encrypted = true;
    respond = (name, version) => name == 'enc.key'
        ? http.Response.bytes(List.filled(16, 2), 200)
        : http.Response(
            'expired',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
    await manager.enqueue(_selection(0));
    final result = await finish();
    expect(result.error, DownloadFailureReason.resourceInvalid);
    expect(result.completedResourceCount, 1);
    expect(refreshes, 1);
    expect(await cache.findOffline(result.contentKeyHash!, ''), isNull);
  });
}

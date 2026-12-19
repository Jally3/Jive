import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/cache/cache_index.dart';
import 'package:jive/data/cache/cache_io.dart';
import 'package:jive/data/cache/cache_manager.dart';
import 'package:jive/data/download/download_network_policy.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/download/ios_download.dart';
import 'package:jive/domain/playback_selection.dart';
import 'package:jive/domain/playback_source.dart';
import 'package:jive/domain/video.dart';

class _Disk implements DiskSpaceProvider {
  int free = 20 << 30;
  @override
  Future<int> availableBytes() async => free;
  @override
  Future<int> totalCapacityBytes() async => 64 << 30;
  @override
  Future<int?> platformCacheLimitBytes() async => null;
}

PlaybackSelection _selection(int i) {
  final url = 'https://cdn.example.com/$i/index.m3u8';
  return PlaybackSelection(
    sourceId: 'source',
    sourceVideoId: 'movie',
    title: '离线测试',
    playbackLineIdentity: 'line',
    episodeIdentity: 'ep$i',
    episode: Episode(id: '$i', name: '$i', identity: 'ep$i', url: url),
    playbackSource: PlaybackSource(
      url: Uri.parse(url),
      format: PlaybackFormat.hls,
    ),
  );
}

Future<void> _until(bool Function() ready) async {
  for (var i = 0; i < 500; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('未收到预期的下载状态');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final ios = IosDownload();
  late Directory root;
  late CacheManager cache;
  late DownloadTaskManager manager;
  late Map<String, Map> jobs;
  late List<String> cancelled;
  late List<Uri> network;
  late bool deliver;
  late bool decline;
  late bool corrupt;
  late bool wifi;
  late bool restoreFails;
  late bool cancelTaskFails;
  Completer<void>? restoring;
  Completer<void>? releaseRestore;
  late List<String> held;
  late _Disk disk;
  Completer<void>? handoff;
  late bool encrypted;

  DownloadTaskManager create({
    DownloadNetworkAccess access = DownloadNetworkAccess.allowed,
  }) => DownloadTaskManager(
    ios: ios,
    store: cache.store,
    cacheManager: cache,
    stallTimeout: const Duration(milliseconds: 350),
    initialNetworkAccess: access,
    onWifiOrEthernet: () => wifi,
    resolveSelection: (_) async => null,
    client: MockClient((request) async {
      network.add(request.url);
      if (request.url.path.endsWith('.key')) {
        return http.Response.bytes(List.filled(16, 7), 200);
      }
      if (encrypted) {
        return http.Response(
          '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="enc.key"\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      }
      if (request.url.path.endsWith('.ts')) return http.Response('Gmedia', 200);
      return http.Response(
        '#EXTM3U\n#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST\n',
        200,
      );
    }),
  );

  Future<void> restartWithFailedRestore() async {
    final file = File('${root.path}/$downloadTaskFileName');
    final snapshot = await file.readAsBytes();
    final inFlight = Map.of(jobs);
    await manager.dispose();
    await file.writeAsBytes(snapshot);
    jobs = inFlight;
    cancelled.clear();
    network.clear();
    restoreFails = true;
    manager = create();
    await manager.initialize();
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('jive-ios-test');
    disk = _Disk();
    cache = CacheManager(store: CacheIndexStore(root), diskSpace: disk);
    await cache.initialize();
    jobs = {};
    cancelled = [];
    network = [];
    deliver = false;
    corrupt = false;
    decline = false;
    restoreFails = false;
    cancelTaskFails = false;
    restoring = null;
    releaseRestore = null;
    held = [];
    wifi = true;
    handoff = null;
    encrypted = false;
    messenger.setMockMethodCallHandler(ios.channel, (call) async {
      switch (call.method) {
        case 'restore':
          if (restoreFails) throw PlatformException(code: 'storage');
          final revisions = call.arguments as Map;
          jobs.removeWhere((token, job) {
            if (revisions[job['task']] == job['revision']) return false;
            cancelled.add(token);
            return true;
          });
          final restored = {
            for (final job in jobs.entries) job.value['task']: job.key,
          };
          restoring?.complete();
          await releaseRestore?.future;
          return restored;
        case 'submit':
          final args = call.arguments as Map;
          final token = 'job-${jobs.length}-${cancelled.length}';
          jobs[token] = args;
          await handoff?.future;
          if (decline) {
            jobs.remove(token);
            throw PlatformException(code: 'unavailable');
          }
          return token;
        case 'poll':
          final token = call.arguments as String;
          final job = jobs[token];
          if (job == null) return null;
          final files = <Map>[];
          if (deliver) {
            for (final item in job['resources'] as List) {
              final path = '${root.path}/$token-${item["id"]}';
              await File(
                path,
              ).writeAsString(corrupt ? '<html>expired</html>' : 'Gmedia');
              files.add({
                'id': item['id'],
                'path': path,
                'headers': {'content-type': 'video/mp2t'},
              });
            }
          }
          return {'done': deliver, 'bytes': files.length * 6, 'files': files};
        case 'hold':
          held.add(call.arguments as String);
          return null;
        case 'cancelTask':
          if (cancelTaskFails) throw PlatformException(code: 'storage');
          final args = call.arguments as Map;
          jobs.removeWhere((token, job) {
            if (args['task'] != job['task'] ||
                args['revision'] != job['revision']) {
              return false;
            }
            cancelled.add(token);
            return true;
          });
          return null;
        case 'cancel':
          final token = call.arguments as String;
          cancelled.add(token);
          jobs.remove(token);
          return null;
        default:
          throw MissingPluginException();
      }
    });
    manager = create();
    await manager.initialize();
  });
  tearDown(() async {
    await manager.dispose();
    messenger.setMockMethodCallHandler(ios.channel, null);
    await cache.flush();
    await root.delete(recursive: true);
  });

  test(
    'six prepared episodes survive background, network loss and system waiting',
    () async {
      await manager.enqueueBatch(List.generate(6, _selection));
      await _until(
        () =>
            jobs.length == 6 &&
            manager.tasks.every((t) => t.phase == DownloadPhase.waiting),
      );
      await manager.pauseForBackground();
      await manager.setNetworkAccess(DownloadNetworkAccess.cellularBlocked);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(cancelled, isEmpty);
      expect(network, hasLength(6));
      deliver = true;
      await _until(
        () => manager.tasks.every(
          (t) => t.status == DownloadTaskStatus.completed,
        ),
      );
      expect(network.every((url) => url.path.endsWith('.m3u8')), isTrue);
      for (final task in manager.tasks) {
        expect(task.downloadedBytes, 12);
        final entry = await cache.findOffline(task.contentKeyHash!, '');
        expect(entry?.offlinePlayable, isTrue);
      }
    },
  );

  test(
    'cold start consumes staged responses offline without fetching a manifest or media',
    () async {
      await manager.enqueueBatch([_selection(1)]);
      await _until(() => manager.tasks.single.phase == DownloadPhase.waiting);
      final file = File('${root.path}/$downloadTaskFileName');
      final snapshot = await file.readAsBytes();
      final inFlight = Map<String, Map>.of(jobs);
      await manager.dispose();
      await file.writeAsBytes(snapshot);
      await cache.flush();
      cache = CacheManager(store: CacheIndexStore(root), diskSpace: _Disk());
      await cache.initialize();
      jobs = inFlight;
      network.clear();
      deliver = true;
      manager = create(access: DownloadNetworkAccess.unavailable);
      await manager.initialize();
      await _until(
        () => manager.tasks.single.status == DownloadTaskStatus.completed,
      );
      expect(network, isEmpty);
      expect(manager.tasks.single.completedResourceCount, 2);
    },
  );

  test(
    'restore failure leaves local results accessible, then retries the same job on foreground',
    () async {
      deliver = true;
      await manager.enqueueBatch([_selection(1)]);
      await _until(
        () =>
            manager.tasks.single.status == DownloadTaskStatus.completed &&
            jobs.isEmpty,
      );
      deliver = false;
      await manager.enqueueBatch([_selection(2)]);
      await _until(() => jobs.isNotEmpty);
      final file = File('${root.path}/$downloadTaskFileName');
      final snapshot = await file.readAsBytes();
      final inFlight = Map.of(jobs);
      await manager.dispose();
      await file.writeAsBytes(snapshot);
      jobs = inFlight;
      network.clear();
      restoreFails = true;
      manager = create();
      await manager.initialize();
      expect(
        manager.tasks.singleWhere((t) => t.episodeId == '1').status,
        DownloadTaskStatus.completed,
      );
      await manager.setNetworkAccess(DownloadNetworkAccess.allowed);
      await manager.pauseForBackground();
      expect(network, isEmpty);
      restoreFails = false;
      deliver = true;
      await manager.resumeFromForeground();
      await _until(
        () => manager.tasks.every(
          (t) => t.status == DownloadTaskStatus.completed,
        ),
      );
      expect(network, isEmpty);
    },
  );

  for (final action in ['pause', 'cancel', 'remove']) {
    test(
      '$action after failed restore stops only the selected iOS job',
      () async {
        final tasks = await manager.enqueueBatch([
          _selection(1),
          _selection(2),
        ]);
        await _until(
          () => manager.tasks.every((t) => t.phase == DownloadPhase.waiting),
        );
        final id = tasks.first.taskId;
        final target = jobs.keys.singleWhere((key) => jobs[key]!['task'] == id);
        final other = jobs.keys.singleWhere((key) => key != target);
        await restartWithFailedRestore();
        expect(
          manager.tasks.map((task) => task.pauseReason),
          everyElement(DownloadPauseReason.lifecycle),
        );
        final generation = manager.resumeGeneration(id);
        final otherId = tasks.last.taskId;
        final otherGeneration = manager.resumeGeneration(otherId);
        expect(generation, isNotNull);
        expect(otherGeneration, isNotNull);

        switch (action) {
          case 'pause':
            await manager.pause(id, waitUntilPaused: true);
          case 'cancel':
            await manager.cancel(id);
          case 'remove':
            await manager.removeTask(id);
        }
        expect(manager.resumeGeneration(id), isNot(generation));
        expect(manager.resumeGeneration(otherId), otherGeneration);
        expect(cancelled, [target]);
        expect(jobs.keys, [other]);
        expect(network, isEmpty);

        restoreFails = false;
        await manager.resumeFromForeground();
        await _until(
          () =>
              manager.tasks.singleWhere((t) => t.taskId != id).phase ==
              DownloadPhase.waiting,
        );
        expect(jobs.keys, [other]);
        expect(network, isEmpty);
        if (action == 'remove') {
          expect(manager.tasks, hasLength(1));
        } else if (action == 'cancel') {
          expect(
            manager.tasks.singleWhere((t) => t.taskId == id).status,
            DownloadTaskStatus.cancelled,
          );
        } else {
          expect(
            manager.tasks.singleWhere((t) => t.taskId == id).pauseReason,
            DownloadPauseReason.user,
          );
          expect(await manager.resume(id), DownloadResumeResult.started);
          await _until(() => jobs.length == 2);
          expect(jobs.keys, contains(other));
          expect(jobs.keys, isNot(contains(target)));
        }
      },
    );
  }

  test('deleting a held job after failed restore cancels its plan', () async {
    await manager.enqueueBatch([_selection(1)]);
    await _until(() => manager.tasks.single.phase == DownloadPhase.waiting);
    disk.free = 0;
    await cache.refreshQuota();
    final failed = manager.changes.firstWhere(
      (tasks) => tasks.single.status == DownloadTaskStatus.failed,
    );
    deliver = true;
    await failed.timeout(const Duration(seconds: 5));
    final token = held.single;
    await restartWithFailedRestore();
    expect(manager.tasks.single.error, DownloadFailureReason.quotaExceeded);
    await manager.removeTask(manager.tasks.single.taskId);
    expect(cancelled, [token]);
    expect(jobs, isEmpty);
    expect(manager.tasks, isEmpty);
  });

  test(
    'unconfirmed cancellation prevents a duplicate after failed restore',
    () async {
      await manager.enqueueBatch([_selection(1)]);
      await _until(() => manager.tasks.single.phase == DownloadPhase.waiting);
      await restartWithFailedRestore();
      final id = manager.tasks.single.taskId;
      cancelTaskFails = true;
      await manager.pause(id);
      expect(await manager.resume(id), DownloadResumeResult.unavailable);
      expect(network, isEmpty);
      expect(jobs, hasLength(1));

      restoreFails = false;
      cancelTaskFails = false;
      await manager.resumeFromForeground();
      expect(manager.tasks.single.pauseReason, DownloadPauseReason.user);
      expect(jobs, isEmpty);
      expect(network, isEmpty);
    },
  );

  test(
    'a later pause all overrides resume waiting for protected storage',
    () async {
      await manager.enqueueBatch([_selection(1)]);
      await _until(() => manager.tasks.single.phase == DownloadPhase.waiting);
      await restartWithFailedRestore();
      restoreFails = false;
      restoring = Completer<void>();
      releaseRestore = Completer<void>();
      final resume = manager.resume(manager.tasks.single.taskId);
      late bool stoppedBeforeReply;
      try {
        await restoring!.future.timeout(const Duration(seconds: 3));
        await manager.pauseAll();
        stoppedBeforeReply = jobs.isEmpty;
      } finally {
        releaseRestore!.complete();
      }
      await resume;
      expect(stoppedBeforeReply, isTrue);
      expect(manager.tasks.single.pauseReason, DownloadPauseReason.user);
      expect(manager.tasks.single.status, DownloadTaskStatus.paused);
      expect(jobs, isEmpty);
    },
  );

  test(
    'a temporary import quota failure preserves staged media for an offline retry',
    () async {
      await manager.enqueueBatch([_selection(1)]);
      await _until(() => manager.tasks.single.phase == DownloadPhase.waiting);
      final token = jobs.keys.single;
      disk.free = 0;
      await cache.refreshQuota();
      deliver = true;
      await _until(
        () => manager.tasks.single.status == DownloadTaskStatus.failed,
      );
      final task = manager.tasks.single;
      expect(task.error, DownloadFailureReason.quotaExceeded);
      expect(jobs.keys, [token]);
      expect(held, [token]);
      await manager.dispose();
      manager = create(access: DownloadNetworkAccess.unavailable);
      await manager.initialize();
      expect(manager.tasks.single.error, DownloadFailureReason.quotaExceeded);
      expect(jobs.keys, [token]);
      disk.free = 20 << 30;
      network.clear();
      expect(await manager.retry(task.taskId), DownloadResumeResult.started);
      await _until(
        () => manager.tasks.single.status == DownloadTaskStatus.completed,
      );
      expect(network, isEmpty);
      expect(cancelled, [token]);
    },
  );

  test(
    'playback filling the shared cache finishes an otherwise waiting native job',
    () async {
      await manager.enqueueBatch([_selection(1)]);
      await _until(() => manager.tasks.single.phase == DownloadPhase.waiting);
      final task = manager.tasks.single;
      final entryKey = '${task.contentKeyHash}|${task.revisionKeyHash}';
      final fetcher = ResourceFetcher(
        client: manager.client,
        sessionHeaders: {},
        manager: cache,
        store: cache.store,
        entryKey: entryKey,
        contentKeyHash: task.contentKeyHash,
        revisionKeyHash: task.revisionKeyHash,
      );
      for (final item in jobs.values.single['resources'] as List) {
        final result = await fetcher.fetch(
          origin: Uri.parse(item['url']),
          resourceId: item['id'],
          ext: 'ts',
        );
        await result.body.drain<void>();
      }
      await manager.setNetworkAccess(DownloadNetworkAccess.unavailable);
      await _until(
        () =>
            manager.tasks.single.status == DownloadTaskStatus.completed &&
            jobs.isEmpty,
      );
      expect(manager.tasks.single.completedResourceCount, 2);
      expect(await cache.findOffline(task.contentKeyHash!, ''), isNotNull);
    },
  );

  test('a stale native revision cannot complete an offline task', () async {
    await manager.enqueueBatch([_selection(1)]);
    await _until(() => manager.tasks.single.phase == DownloadPhase.waiting);
    final file = File('${root.path}/$downloadTaskFileName');
    final snapshot = await file.readAsBytes();
    final stale = Map.of(jobs.values.single)..['revision'] = 'other-version';
    await manager.dispose();
    await file.writeAsBytes(snapshot);
    jobs['stale'] = stale;
    network.clear();
    deliver = true;
    manager = create(access: DownloadNetworkAccess.unavailable);
    await manager.initialize();
    expect(manager.tasks.single.status, DownloadTaskStatus.paused);
    expect(manager.tasks.single.pauseReason, DownloadPauseReason.network);
    expect(manager.tasks.single.downloadedBytes, 0);
    expect(network, isEmpty);
  });

  test(
    'manual pause invalidates the native attempt and deletion cannot revive it',
    () async {
      final task = (await manager.enqueueBatch([_selection(1)])).single;
      await _until(() => manager.tasks.single.phase == DownloadPhase.waiting);
      await manager.pause(task.taskId, waitUntilPaused: true);
      await manager.resumeFromForeground();
      expect(cancelled, hasLength(1));
      expect(manager.tasks.single.pauseReason, DownloadPauseReason.user);
      await manager.resume(task.taskId);
      await _until(() => manager.tasks.single.phase == DownloadPhase.waiting);
      await manager.removeTask(task.taskId);
      expect(cancelled.toSet(), hasLength(2));
      expect(manager.tasks, isEmpty);
      expect(jobs, isEmpty);
    },
  );

  test(
    'resuming during a rejected handoff waits for the pending lifecycle pause',
    () async {
      handoff = Completer<void>();
      decline = true;
      await manager.enqueueBatch([_selection(1)]);
      await _until(() => jobs.isNotEmpty);
      await manager.pauseForBackground();
      final pausing = manager.changes.firstWhere(
        (tasks) =>
            tasks.single.pauseReason == DownloadPauseReason.lifecycle &&
            tasks.single.status == DownloadTaskStatus.downloading,
      );
      handoff!.complete();
      await pausing.timeout(const Duration(seconds: 3));
      await manager.resumeFromForeground();
      await _until(
        () => manager.tasks.single.status == DownloadTaskStatus.completed,
      );
      expect(network.where((u) => u.path.endsWith('.ts')), hasLength(2));
    },
  );

  for (final rejected in [true, false]) {
    test('background transition during handoff, rejected=$rejected', () async {
      handoff = Completer<void>();
      decline = rejected;
      await manager.enqueueBatch([_selection(1)]);
      await _until(() => jobs.isNotEmpty);
      await manager.pauseForBackground();
      deliver = true;
      handoff!.complete();
      await _until(
        () =>
            manager.tasks.single.status ==
            (rejected
                ? DownloadTaskStatus.paused
                : DownloadTaskStatus.completed),
      );
      expect(network, hasLength(1));
      if (rejected) {
        expect(manager.tasks.single.pauseReason, DownloadPauseReason.lifecycle);
      }
    });
  }

  test(
    'the key stays in the validated cache before native media submission',
    () async {
      encrypted = true;
      await manager.enqueueBatch([_selection(1)]);
      await _until(() => jobs.isNotEmpty);
      expect(network.map((v) => v.path), ['/1/index.m3u8', '/1/enc.key']);
      expect(
        (jobs.values.single['resources'] as List).single['url'],
        endsWith('/a.ts'),
      );
      final task = manager.tasks.single;
      expect(task.completedResourceCount, 1);
      deliver = true;
      await _until(
        () => manager.tasks.single.status == DownloadTaskStatus.completed,
      );
      expect(manager.tasks.single.completedResourceCount, 2);
    },
  );

  test('a system rejection and a cellular path use foreground only', () async {
    decline = true;
    await manager.enqueueBatch([_selection(1)]);
    await _until(
      () => manager.tasks.single.status == DownloadTaskStatus.completed,
    );
    decline = false;
    wifi = false;
    await manager.enqueueBatch([_selection(2)]);
    await _until(
      () =>
          manager.tasks.every((t) => t.status == DownloadTaskStatus.completed),
    );
    expect(jobs, isEmpty);
    expect(network.where((u) => u.path.endsWith('.ts')), hasLength(4));
  });

  test('a staged 200 error document never becomes offline playable', () async {
    deliver = true;
    corrupt = true;
    await manager.enqueueBatch([_selection(1)]);
    await _until(
      () => manager.tasks.single.status == DownloadTaskStatus.failed,
    );
    final task = manager.tasks.single;
    expect(task.error, DownloadFailureReason.resourceInvalid);
    expect(await cache.findOffline(task.contentKeyHash!, ''), isNull);
    expect(cancelled.length, lessThanOrEqualTo(2));
  });

  test('sensitive headers and cleartext URLs are not handed off', () async {
    for (final u in ['http://example.org/a.ts', 'https://example.org/a.ts']) {
      final token = await ios.submit(
        taskId: 't',
        revision: 'v',
        resources: {'r': Uri.parse(u)},
        headers: u.startsWith('https') ? {'Authorization': 'test'} : {},
      );
      expect(token, isNull);
    }
    expect(jobs, isEmpty);
  });
}

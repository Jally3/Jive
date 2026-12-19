import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/download/ios_download_presentation.dart';

DownloadTask _task(String id, DownloadTaskStatus status) => DownloadTask(
  taskId: id,
  sourceId: 'source',
  sourceVideoId: 'video',
  title: 'private title',
  playbackLineIdentity: 'line',
  episodeIdentity: id,
  episodeId: id,
  episodeName: 'private episode',
  playbackUrl: 'https://media.example/playlist?secret=token',
  status: status,
  completedResourceCount: 1,
  expectedResourceCount: 4,
  speedBytesPerSecond: 1024,
);

class _Queue extends Fake implements DownloadTaskManager {
  @override
  List<DownloadTask> tasks = [];
  final events = StreamController<List<DownloadTask>>.broadcast();
  @override
  Stream<List<DownloadTask>> get changes => events.stream;

  @override
  Future<void> resumeFromForeground() async {
    tasks = [for (final task in tasks) task.copyWith(speedBytesPerSecond: 0)];
  }
}

void main() {
  final active = _task('a', DownloadTaskStatus.downloading);
  final done = active.copyWith(status: DownloadTaskStatus.completed);
  final queued = _task('b', DownloadTaskStatus.queued);

  test('only overlapping transfers contribute to anonymous progress', () {
    final batch = IosDownloadBatch();
    final history = _task('old', DownloadTaskStatus.completed);
    expect(batch.update([history, active, queued]), {
      'members': ['a', 'b'],
      'percent': 25,
      'speed': 1024,
      'phase': '正在下载',
      'completed': 0,
      'failed': 0,
      'notify': false,
    });
    final waiting = queued.copyWith(
      status: DownloadTaskStatus.downloading,
      phase: DownloadPhase.waiting,
    );
    final state = batch.update([history, done, waiting]);
    expect(state['completed'], 1);
    expect(state['percent'], 62);
    expect(state['phase'], '等待系统调度');
    expect(state['speed'], 0);
  });

  test('the last receipt cannot trigger a result before verification', () {
    final batch = IosDownloadBatch();
    final state = batch.update([active.copyWith(completedResourceCount: 4)]);
    expect(state['percent'], 99);
    expect(state['phase'], '校验中');
    expect(state['speed'], 0);
    expect(state['notify'], false);
    expect(batch.update([done])['notify'], true);
    expect(batch.update([done])['notify'], false);
  });

  test('pausing, cancelling or removing the last pending job is silent', () {
    for (final last in [
      queued.copyWith(pauseReason: DownloadPauseReason.user),
      queued.copyWith(status: DownloadTaskStatus.cancelled),
      null,
    ]) {
      final batch = IosDownloadBatch()..update([active, queued]);
      final state = batch.update([done, ?last]);
      expect(state['members'], isEmpty);
      expect(state['notify'], false);
      expect(state, isNot(contains('phase')));
    }
  });

  test('network pauses preserve a batch across a process restart', () {
    final batch = IosDownloadBatch()..update([active, queued]);
    final paused = queued.copyWith(
      status: DownloadTaskStatus.paused,
      pauseReason: DownloadPauseReason.network,
    );
    final state = batch.update([done, paused]);
    expect(state['members'], ['a', 'b']);
    expect(state['notify'], false);
    expect(state, isNot(contains('phase')));
    final restored = IosDownloadBatch(state['members'] as List<String>);
    final failed = queued.copyWith(status: DownloadTaskStatus.failed);
    expect(restored.update([done, failed]), {
      'members': isEmpty,
      'completed': 1,
      'failed': 1,
      'notify': true,
      'resultIds': hasLength(2),
    });
    expect(restored.update([done, failed])['notify'], false);
  });

  test('one cellular override cannot finish a batch waiting for Wi-Fi', () {
    final batch = IosDownloadBatch();
    final blocked = queued.copyWith(
      status: DownloadTaskStatus.paused,
      pauseReason: DownloadPauseReason.network,
    );
    batch.update([active, blocked]);
    final state = batch.update([done, blocked]);
    expect(state['notify'], false);
    expect(state['members'], ['a', 'b']);
    expect(batch.update([done, queued])['completed'], 1);
  });

  test('invalidated offline cache cannot block later batch notifications', () {
    final restored = IosDownloadBatch(['a']);
    final invalid = done.copyWith(
      status: DownloadTaskStatus.paused,
      error: DownloadFailureReason.cacheWriteFailed,
    );
    final initial = restored.update([invalid]);
    expect(initial['members'], isEmpty);
    expect(initial['notify'], false);
    restored.update([invalid, queued]);
    final result = restored.update([
      invalid,
      queued.copyWith(status: DownloadTaskStatus.completed),
    ]);
    expect(result['notify'], true);
    expect(result['completed'], 1);
  });

  testWidgets('pending results require the same verified task generation', (
    tester,
  ) async {
    const channel = IosDownloadPresentation.channel;
    final messenger = tester.binding.defaultBinaryMessenger;
    final verified = done.copyWith(
      createdAtMs: 10,
      updatedAtMs: 20,
      revisionKeyHash: 'private-revision',
      completedResourceCount: 4,
    );
    final failed = queued.copyWith(
      status: DownloadTaskStatus.failed,
      updatedAtMs: 30,
      error: DownloadFailureReason.network,
    );
    final history = _task('old', DownloadTaskStatus.completed);
    final queue = _Queue()..tasks = [history, verified, failed];
    var ids = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') return ['a', 'b'];
      if (call.method == 'sync') {
        final data = call.arguments as Map<Object?, Object?>;
        ids = data['resultIds'] as List<Object?>;
      }
      return null;
    });
    final bridge = IosDownloadPresentation(onOpen: () {});
    addTearDown(() async {
      bridge.dispose();
      await queue.events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    Future<Object?> confirm() async {
      Object? result;
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('confirmResults', ids)),
        (reply) {
          if (reply != null) result = channel.codec.decodeEnvelope(reply);
        },
      );
      return result;
    }

    expect(await confirm(), isNull);
    bridge.attach(queue);
    await tester.pump();
    expect(ids.toSet(), hasLength(2));
    expect(ids, everyElement(isA<String>()));
    expect(ids.join(), isNot(contains('private')));
    expect(ids.join(), isNot(contains('secret')));
    expect(await confirm(), {'completed': 1, 'failed': 1});
    queue.tasks = [history, failed];
    expect(await confirm(), {'completed': 0, 'failed': 1});
    queue.tasks = [history, verified];
    expect(await confirm(), {'completed': 1, 'failed': 0});
    for (final replacement in [
      verified.copyWith(
        status: DownloadTaskStatus.paused,
        error: DownloadFailureReason.cacheWriteFailed,
      ),
      verified.copyWith(status: DownloadTaskStatus.cancelled),
      verified.copyWith(status: DownloadTaskStatus.failed),
      verified.copyWith(createdAtMs: 11),
      verified.copyWith(updatedAtMs: 21),
      verified.copyWith(revisionKeyHash: 'another-revision'),
    ]) {
      queue.tasks = [history, replacement, failed.copyWith(updatedAtMs: 31)];
      expect(await confirm(), {'completed': 0, 'failed': 0});
    }
  });

  testWidgets('bridge restores membership, opens downloads and stops updates', (
    tester,
  ) async {
    const channel = IosDownloadPresentation.channel;
    final messenger = tester.binding.defaultBinaryMessenger;
    final updates = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') return ['a', 'b'];
      if (call.method == 'sync') updates.add(call.arguments as Map);
      return null;
    });
    final queue = _Queue()
      ..tasks = [done, queued.copyWith(status: DownloadTaskStatus.downloading)];
    var opened = 0;
    final bridge = IosDownloadPresentation(onOpen: () => opened++);
    addTearDown(() async {
      bridge.dispose();
      await queue.events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    bridge.attach(queue);
    await tester.pump();
    expect(updates.single['completed'], 1);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('open')),
      (_) {},
    );
    expect(opened, 1);
    await tester.pump(const Duration(seconds: 20));
    expect(updates, hasLength(2));
    expect(updates.last['speed'], 1024);
    await bridge.resumeFromForeground();
    await tester.pump();
    expect(updates.last['speed'], 0);
    queue.tasks = [done, queued.copyWith(status: DownloadTaskStatus.completed)];
    queue.events.add(queue.tasks);
    await tester.pump();
    expect(updates.last['notify'], true);
    await tester.pump(const Duration(minutes: 1));
    expect(updates, hasLength(4));
  });
}

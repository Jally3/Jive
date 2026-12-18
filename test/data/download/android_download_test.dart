import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/download/android_download.dart';
import 'package:jive/data/download/download_task_manager.dart';

class _Queue extends Fake implements DownloadTaskManager {
  @override
  List<DownloadTask> tasks = [];
  final events = StreamController<List<DownloadTask>>.broadcast(sync: true);
  @override
  Stream<List<DownloadTask>> get changes => events.stream;
  int pauses = 0, resumes = 0, manual = 0;

  @override
  Future<void> pauseForBackground() async => pauses++;
  @override
  Future<void> resumeFromForeground() async => resumes++;
  @override
  Future<void> pauseAll() async => manual++;

  void send(List<DownloadTask> next) {
    tasks = next;
    events.add(next);
  }
}

DownloadTask _task(String id, DownloadTaskStatus status) => DownloadTask(
  taskId: id,
  sourceId: 'test',
  sourceVideoId: 'video',
  title: 'private title',
  playbackLineIdentity: 'line',
  episodeIdentity: id,
  episodeId: id,
  episodeName: id,
  status: status,
  completedResourceCount: 5,
  expectedResourceCount: 10,
  speedBytesPerSecond: 1024,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/downloads');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late AndroidDownload bridge;
  late _Queue queue;
  late List<MethodCall> calls;
  late int opened;

  Future<void> receive(String method) => messenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(MethodCall(method)),
    (_) {},
  );

  setUp(() {
    opened = 0;
    queue = _Queue();
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'start' ? true : null;
    });
    bridge = AndroidDownload(channel: channel, onOpen: () => opened++);
  });

  tearDown(() async {
    bridge.dispose();
    await queue.events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('one job owns queued episodes and publishes anonymous progress', (
    tester,
  ) async {
    final a = _task('a', DownloadTaskStatus.downloading);
    final b = _task('b', DownloadTaskStatus.queued);
    final old = _task('old', DownloadTaskStatus.completed);
    queue.send([old, a, b]);
    bridge.attach(queue);
    await tester.pump();
    bridge.setVisible(false);
    expect(queue.pauses, 0);
    queue.send([
      old,
      a.copyWith(status: DownloadTaskStatus.completed),
      b.copyWith(status: DownloadTaskStatus.downloading),
    ]);
    queue.send(queue.tasks);
    await tester.pump(const Duration(seconds: 1));
    expect(calls.where((c) => c.method == 'start'), hasLength(1));
    expect(calls.singleWhere((c) => c.method == 'update').arguments, {
      'completed': 1,
      'total': 2,
      'percent': 75,
      'running': 1,
      'speed': 1024,
    });
    await receive('open');
    await receive('pause');
    expect(opened, 1);
    expect(queue.manual, 1);
    queue.send([]);
    await tester.pump();
    expect(calls.last.method, 'stop');
    bridge.setVisible(true);
    expect(queue.resumes, 1);
  });

  testWidgets('OS interruption blocks relaunch until foreground', (
    tester,
  ) async {
    bridge.attach(queue);
    queue.send([_task('a', DownloadTaskStatus.downloading)]);
    await tester.pump();
    bridge.setVisible(false);
    await receive('interrupted');
    expect(queue.pauses, 1);
    queue.send(queue.tasks);
    expect(calls.where((c) => c.method == 'start'), hasLength(1));
    bridge.setVisible(true);
    await tester.pump();
    expect(calls.where((c) => c.method == 'start'), hasLength(2));
  });

  testWidgets('a rejected start after Home falls back to lifecycle pause', (
    tester,
  ) async {
    final pending = Completer<bool>();
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'start' ? pending.future : null,
    );
    bridge.attach(queue);
    queue.send([_task('a', DownloadTaskStatus.queued)]);
    bridge.setVisible(false);
    pending.complete(false);
    await tester.pump();
    expect(queue.pauses, 1);
  });

  testWidgets('late initialization in background cannot launch a job', (
    tester,
  ) async {
    bridge.setVisible(false);
    queue.send([_task('a', DownloadTaskStatus.queued)]);
    bridge.attach(queue);
    await tester.pump();
    expect(queue.pauses, 1);
    expect(calls.where((c) => c.method == 'start'), isEmpty);
  });
}

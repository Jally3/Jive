import 'dart:async';

import 'package:flutter/services.dart';

import 'download_task_manager.dart';

/// Groups overlapping transfers. Historical completions never enter a new
/// batch and user-initiated stops never trigger a completion notification.
class IosDownloadBatch {
  IosDownloadBatch([Iterable<String> restored = const []])
    : _members = restored.toSet();

  final Set<String> _members;

  Map<String, Object> update(List<DownloadTask> tasks) {
    final current = <String, DownloadTask>{};
    for (final task in tasks) {
      // A cache invalidated on cold start has no automatic resume reason.
      // Keeping it here would prevent every later batch from finishing.
      if (task.pauseReason == DownloadPauseReason.user ||
          (task.status == DownloadTaskStatus.paused &&
              task.pauseReason == null) ||
          task.status == DownloadTaskStatus.cancelled) {
        continue;
      }
      if (task.status == DownloadTaskStatus.downloading ||
          task.status == DownloadTaskStatus.queued ||
          task.status == DownloadTaskStatus.paused) {
        _members.add(task.taskId);
      }
      if (_members.contains(task.taskId)) current[task.taskId] = task;
    }
    final stopped = _members.length != current.length;
    _members.retainAll(current.keys);

    var completed = 0, failed = 0, speed = 0;
    var active = false, transferring = false, verifying = false;
    var waiting = false;
    double progress = 0;
    for (final task in current.values) {
      switch (task.status) {
        case DownloadTaskStatus.completed:
          completed++;
          progress++;
        case DownloadTaskStatus.failed:
          failed++;
          progress += task.progress;
        case DownloadTaskStatus.downloading:
          active = true;
          if (task.phase == DownloadPhase.verifying || task.progress >= 1) {
            verifying = true;
          } else if (task.phase == DownloadPhase.waiting) {
            waiting = true;
          } else if (task.phase != DownloadPhase.preparing) {
            transferring = true;
            speed += task.speedBytesPerSecond;
          }
          progress += task.progress;
        case DownloadTaskStatus.queued:
          active = true;
          progress += task.progress;
        case DownloadTaskStatus.paused:
          // System and network pauses keep their place in the batch.
          progress += task.progress;
        case DownloadTaskStatus.cancelled:
          break;
      }
    }

    final total = current.length;
    final finished = total > 0 && completed + failed == total;
    if (finished) _members.clear();
    return {
      'members': _members.toList()..sort(),
      'completed': completed,
      'failed': failed,
      'notify': finished && !stopped,
      if (active) ...{
        'percent': (100 * progress / total).floor().clamp(0, 99),
        'speed': speed,
        'phase': transferring
            ? '正在下载'
            : verifying
            ? '校验中'
            : waiting
            ? '等待系统调度'
            : '准备下载',
      },
    };
  }
}

class IosDownloadPresentation {
  static const channel = MethodChannel('jive/download_presentation');

  static void requestPermission() {
    channel.invokeMethod<void>('requestPermission').ignore();
  }

  IosDownloadPresentation({required void Function() onOpen}) {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'open') onOpen();
    });
    _ready = _restore();
  }

  late final Future<IosDownloadBatch> _ready;
  DownloadTaskManager? _manager;
  StreamSubscription<List<DownloadTask>>? _subscription;
  Timer? _heartbeat;

  Future<IosDownloadBatch> _restore() async {
    try {
      final ids = await channel.invokeListMethod<String>('ready');
      return IosDownloadBatch(ids ?? const []);
    } on PlatformException {
      return IosDownloadBatch();
    } on MissingPluginException {
      return IosDownloadBatch();
    }
  }

  void attach(DownloadTaskManager manager) {
    if (identical(manager, _manager)) return;
    _subscription?.cancel();
    _manager = manager;
    _subscription = manager.changes.listen(_sync);
    _refresh();
  }

  Future<void> resumeFromForeground() async {
    final manager = _manager;
    if (manager == null) return;
    await manager.resumeFromForeground();
    if (manager == _manager) _refresh();
  }

  void _refresh() {
    final manager = _manager;
    if (manager != null) _sync(manager.tasks);
  }

  Future<void> _sync(List<DownloadTask> tasks) async {
    final owner = _manager;
    final batch = await _ready;
    if (owner == null || owner != _manager) return;
    final data = batch.update(tasks);
    if (data.containsKey('phase')) {
      _heartbeat ??= Timer.periodic(
        const Duration(seconds: 20),
        (_) => _refresh(),
      );
    } else {
      _heartbeat?.cancel();
      _heartbeat = null;
    }
    channel.invokeMethod<void>('sync', data).ignore();
  }

  void dispose() {
    _manager = null;
    _subscription?.cancel();
    _heartbeat?.cancel();
    channel.setMethodCallHandler(null);
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'download_task_manager.dart';

/// One system job per active queue. Only the Dart manager owns files and HTTP.
class AndroidDownload {
  AndroidDownload({
    required this.onOpen,
    this.onUnavailable,
    this.channel = const MethodChannel('jive/downloads'),
  });

  final void Function() onOpen;
  final void Function()? onUnavailable;
  final MethodChannel channel;
  static bool get supported => Platform.isAndroid;

  DownloadTaskManager? _manager;
  StreamSubscription<List<DownloadTask>>? _subscription;
  final _batch = <String>{};
  bool _visible = true;
  bool _requested = false;
  bool _denied = false;
  int _generation = 0;
  Timer? _timer;

  void attach(DownloadTaskManager manager) {
    if (identical(manager, _manager)) return;
    _subscription?.cancel();
    _manager = manager;
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'pause':
          await manager.pauseAll();
        case 'open':
          onOpen();
        case 'interrupted':
          _interrupted();
      }
    });
    _subscription = manager.changes.listen((tasks) => _sync(tasks));
    if (!_visible && !_requested) unawaited(manager.pauseForBackground());
    _sync();
    channel.invokeMethod<void>('ready').ignore();
  }

  void setVisible(bool visible) {
    _visible = visible;
    if (visible) {
      _denied = false;
      unawaited(_manager?.resumeFromForeground());
      _sync();
    } else if (!_requested) {
      unawaited(_manager?.pauseForBackground());
    }
  }

  void _interrupted() {
    if (!_requested) return;
    if (_visible) onUnavailable?.call();
    _requested = false;
    _denied = true;
    _generation++;
    _timer?.cancel();
    _timer = null;
    if (!_visible) unawaited(_manager?.pauseForBackground());
  }

  void _sync([List<DownloadTask>? snapshot]) {
    final tasks = snapshot ?? _manager?.tasks ?? const <DownloadTask>[];
    final active = tasks
        .where(
          (task) =>
              task.status == DownloadTaskStatus.downloading ||
              task.status == DownloadTaskStatus.queued,
        )
        .toList();
    if (active.isEmpty) {
      _batch.clear();
      _timer?.cancel();
      _timer = null;
      _denied = false;
      if (_requested) {
        _generation++;
        _requested = false;
        channel.invokeMethod<void>('stop').ignore();
        if (!_visible) unawaited(_manager?.pauseForBackground());
      }
      return;
    }
    if (_denied || (!_visible && !_requested)) return;
    _batch.addAll(active.map((task) => task.taskId));
    if (!_requested) {
      _requested = true;
      unawaited(_start(++_generation, _snapshot(tasks)));
    } else {
      _timer ??= Timer(const Duration(seconds: 1), () {
        _timer = null;
        channel
            .invokeMethod<void>('update', _snapshot(_manager!.tasks))
            .ignore();
      });
    }
  }

  Future<void> _start(int generation, Map<String, int> data) async {
    try {
      final ok = await channel.invokeMethod<bool>('start', data);
      if (ok == true) return;
    } on PlatformException {
      // The OS can refuse a launch as the Activity becomes invisible.
    } on MissingPluginException {
      // A host without the Android bridge uses foreground-only downloads.
    }
    if (generation == _generation) _interrupted();
  }

  Map<String, int> _snapshot(List<DownloadTask> tasks) {
    var completed = 0, running = 0, speed = 0, queued = 0;
    double progress = 0;
    for (final task in tasks.where((t) => _batch.contains(t.taskId))) {
      switch (task.status) {
        case DownloadTaskStatus.completed:
          completed++;
        case DownloadTaskStatus.downloading:
          running++;
          speed += task.speedBytesPerSecond;
          progress += task.progress;
        case DownloadTaskStatus.queued:
          queued++;
          progress += task.progress;
        default:
          break;
      }
    }
    final total = completed + running + queued;
    return {
      'running': running,
      'completed': completed,
      'total': total,
      'speed': speed,
      // Equal weight per episode. Never show 100% before finalization.
      'percent': total == 0
          ? 0
          : ((completed + progress) * 100 / total).floor().clamp(0, 99),
    };
  }

  void dispose() {
    _generation++;
    _timer?.cancel();
    _subscription?.cancel();
    channel.setMethodCallHandler(null);
    if (_requested) channel.invokeMethod<void>('stop').ignore();
    _manager = null;
  }
}

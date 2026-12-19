part of 'download_task_manager.dart';

extension _IosTransfer on DownloadTaskManager {
  Future<void> _restoreIos() async {
    final revisions = <String, String>{
      for (final task in tasks)
        if (task.revisionKeyHash != null &&
            (task.status == DownloadTaskStatus.queued ||
                (task.status == DownloadTaskStatus.paused &&
                    task.pauseReason == DownloadPauseReason.network)))
          task.taskId: task.revisionKeyHash!,
    };
    try {
      final jobs = await ios!.restore(revisions);
      for (final job in jobs.entries) {
        if (!revisions.containsKey(job.key)) continue;
        _hosted[job.key] = job.value;
        _tasks[job.key] = _tasks[job.key]!.copyWith(
          status: DownloadTaskStatus.queued,
          clearPauseReason: true,
        );
      }
      _iosAvailable = true;
    } on MissingPluginException {
      // A build without the native plugin keeps foreground downloads.
    }
  }

  void _showPhase(String id, DownloadPhase phase) {
    final task = _tasks[id];
    if (task == null ||
        task.status != DownloadTaskStatus.downloading ||
        task.phase == phase ||
        _shouldStop(id)) {
      return;
    }
    _tasks[id] = task.copyWith(phase: phase);
    _scheduleProgressEmit();
  }

  Future<void> _stopIos(String id) async {
    final token = _hosted.remove(id);
    if (token != null) {
      // The next restore also prunes jobs without a live task/revision.
      await ios!.cancel(token).catchError((Object _) {});
    }
  }

  Future<bool> _transferIos({
    required String taskId,
    required _DownloadAttempt attempt,
    required CacheEntry entry,
    required List<MapEntry<String, Uri>> media,
    required Map<String, String> extensions,
    required Map<String, String> headers,
    required int expected,
    required ResourceFetcher Function(IosFile) makeFetcher,
  }) async {
    final catalog = await cacheManager.resourceCatalog(entry.key);
    final missing = <String, Uri>{};
    for (final item in media) {
      final saved = catalog[item.key];
      if (saved?.complete == true) {
        _resourceLengths[taskId]?[item.key] = saved!.size;
      } else {
        missing[item.key] = item.value;
      }
    }
    if (missing.isEmpty) return true;
    if (attempt.isCancelled) throw const _DownloadInterrupted();
    var token = _hosted[taskId];
    if (token == null &&
        _iosAvailable &&
        !_cellularOverrides.contains(taskId) &&
        (onWifiOrEthernet?.call() ?? true) &&
        _networkAccess == DownloadNetworkAccess.allowed &&
        !_inBackground) {
      _handingOff.add(taskId);
      try {
        token = await ios!.submit(
          taskId: taskId,
          revision: entry.revisionKeyHash,
          resources: missing,
          headers: headers,
        );
        if (token != null) _hosted[taskId] = token;
      } finally {
        _handingOff.remove(taskId);
      }
    }
    if (attempt.isCancelled) throw const _DownloadInterrupted();
    if (token == null) {
      if (_inBackground) {
        await pause(taskId, reason: DownloadPauseReason.lifecycle);
        throw const _DownloadInterrupted();
      }
      _showPhase(taskId, DownloadPhase.foregroundOnly);
      return false;
    }
    _stopSpeedTimer(taskId);
    _showPhase(taskId, DownloadPhase.waiting);
    _pumpQueue();
    int? lastBytes;
    final clock = Stopwatch()..start();
    while (true) {
      if (attempt.isCancelled) throw const _DownloadInterrupted();
      final snapshot = await ios!.poll(token);
      if (attempt.isCancelled) throw const _DownloadInterrupted();
      // Bytes received while Dart was suspended are not a one-second sample.
      if (clock.elapsedMilliseconds > 3000) {
        _stopSpeedTimer(taskId);
      } else if (lastBytes != null && snapshot.bytes > lastBytes) {
        _recordBytes(taskId, snapshot.bytes - lastBytes);
        _showPhase(taskId, DownloadPhase.transferring);
      } else if (snapshot.files.isEmpty &&
          _tasks[taskId]?.speedBytesPerSecond == 0) {
        _showPhase(taskId, DownloadPhase.waiting);
      }
      clock.reset();
      lastBytes = snapshot.bytes;
      for (final staged in snapshot.files) {
        if (attempt.isCancelled) throw const _DownloadInterrupted();
        final id = staged.id;
        final url = missing[id];
        if (url != null) {
          final release = await _permits.acquire(cancelled: attempt.cancelled);
          if (release == null) throw const _DownloadInterrupted();
          try {
            final result = await makeFetcher(
              staged,
            ).fetch(origin: url, resourceId: id, ext: extensions[id] ?? 'bin');
            await attempt.drain(
              result.body,
              idleTimeout: resourceIdleTimeout,
              totalTimeout: resourceTotalTimeout,
            );
            if ((await cacheManager.resourceRecord(entry.key, id))?.complete !=
                true) {
              throw const _DownloadException(
                DownloadFailureReason.cacheWriteFailed,
              );
            }
            missing.remove(id);
            await _updateProgress(taskId, entry.key, expected);
          } finally {
            release();
          }
        }
        // Native receipt survives until job cleanup, including a crash
        // between writing the cache index and releasing this staged file.
        if (!attempt.isCancelled && await staged.file.exists()) {
          await staged.file.delete();
        }
      }
      if (missing.isEmpty) return true;
      if (snapshot.error != null) {
        throw _DownloadException(switch (snapshot.error) {
          401 || 403 => DownloadFailureReason.sourceAccessDenied,
          404 || 410 => DownloadFailureReason.sourceMissing,
          -2 => DownloadFailureReason.quotaExceeded,
          -3 => DownloadFailureReason.localWriteFailed,
          _ => DownloadFailureReason.network,
        });
      }
      if (snapshot.done) {
        throw const _DownloadException(
          DownloadFailureReason.offlineFilesIncomplete,
        );
      }
      await Future.any([
        Future<void>.delayed(const Duration(milliseconds: 750)),
        attempt.cancelled,
      ]);
    }
  }
}

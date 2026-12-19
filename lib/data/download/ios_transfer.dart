part of 'download_task_manager.dart';

extension _IosTransfer on DownloadTaskManager {
  Future<void> _restoreIos() async {
    bool recoverable(DownloadTask task) =>
        task.status == DownloadTaskStatus.queued ||
        task.waitingForAutomaticResume ||
        (task.status == DownloadTaskStatus.failed &&
            task.error == DownloadFailureReason.quotaExceeded);

    final revisions = <String, String>{
      for (final task in tasks)
        if ((!_retryIosRestore || _awaitingRestore.contains(task.taskId)) &&
            !_shouldStop(task.taskId) &&
            !task.requiresSelection &&
            task.revisionKeyHash != null &&
            recoverable(task))
          task.taskId: task.revisionKeyHash!,
    };
    _awaitingRestore.addAll(revisions.keys);
    try {
      final jobs = await ios!.restore(revisions);
      for (final job in jobs.entries) {
        final task = _tasks[job.key];
        if (task == null ||
            _shouldStop(job.key) ||
            !recoverable(task) ||
            !revisions.containsKey(job.key) ||
            task.revisionKeyHash != revisions[job.key]) {
          await ios!.cancel(job.value).catchError((Object _) {});
          continue;
        }
        _hosted[job.key] = job.value;
        if (task.status == DownloadTaskStatus.failed) continue;
        _tasks[job.key] = task.copyWith(
          status: DownloadTaskStatus.queued,
          clearPauseReason: true,
        );
      }
      _iosAvailable = true;
    } on MissingPluginException {
      // A build without the native plugin keeps foreground downloads.
    } on PlatformException {
      // Protected storage may be inaccessible before first unlock. Do not
      // replace or duplicate an unknown native job; local results stay usable.
      _retryIosRestore = true;
      for (final id in revisions.keys) {
        final task = _tasks[id];
        if (task == null || _shouldStop(id) || !recoverable(task)) continue;
        if (task.status != DownloadTaskStatus.failed) {
          _tasks[id] = task.copyWith(
            status: DownloadTaskStatus.paused,
            pauseReason: DownloadPauseReason.lifecycle,
          );
        }
      }
      return;
    }
    _retryIosRestore = false;
    _awaitingRestore.clear();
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
    } else if (_awaitingRestore.contains(id) && _shouldStop(id)) {
      final revision = _tasks[id]?.revisionKeyHash;
      if (revision == null) return;
      // A retry must still reconcile with the system before starting another
      // attempt. In particular, protected storage may still be inaccessible.
      await ios!.cancelTask(id, revision).catchError((Object _) {});
    }
  }

  Future<bool> _holdIos(String id) async {
    final token = _hosted[id];
    if (token == null || _shouldStop(id)) return false;
    try {
      await ios!.hold(token);
      return _hosted[id] == token;
    } on PlatformException {
      // A bridge that cannot stop the job must not keep scheduling work.
      return false;
    } on MissingPluginException {
      return false;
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
    final missing = Map.fromEntries(media);
    Future<void> reconcile() async {
      final catalog = await cacheManager.resourceCatalog(entry.key);
      missing.removeWhere((id, _) {
        final saved = catalog[id];
        if (saved == null || !saved.complete) return false;
        _resourceLengths[taskId]?[id] = saved.size;
        return true;
      });
    }

    await reconcile();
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
      // A playback session may have committed the same revision while the
      // system job was waiting. Avoid copying the catalog on every idle poll.
      final current = await cacheManager.getEntry(entry.key);
      if (current != null &&
          current.committedResourceCount > expected - missing.length) {
        await reconcile();
        await _updateProgress(taskId, entry.key, expected);
        if (missing.isEmpty) return true;
      }
      if (snapshot.files.isNotEmpty) await cacheManager.refreshQuota();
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
          // The staged file was counted as non-cache disk usage. Recompute
          // after unlinking, before reserving space for the next copy.
          await cacheManager.refreshQuota();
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

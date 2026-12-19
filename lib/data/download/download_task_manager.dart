import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import '../../domain/playback_selection.dart';
import '../../domain/playback_source.dart';
import '../playback/ad_filter.dart';
import '../cache/cache_index.dart';
import '../cache/cache_io.dart';
import '../cache/cache_manager.dart';
import '../cache/single_flight.dart';
import '../cache/content_key.dart';
import '../playback/hls_parser.dart';
import '../playback/playback_url_resolver.dart';
import '../cache/url_normalizer.dart';
import 'download_network_policy.dart';
import 'download_permit_pool.dart';
import 'download_task.dart';
import 'ios_download.dart';

// 任务模型/枚举/失败文案独立成 download_task.dart，历史引用方仍可
// 通过本文件间接导入，保持既有 import 路径不变。
export 'download_task.dart';

part 'download_resume.dart';
part 'ios_transfer.dart';

/// Tasks are unique; counts refer to the original selections, including
/// duplicates within this batch and against earlier batches.
typedef DownloadBatchResult = ({
  List<DownloadTask> tasks,
  int created,
  int duplicates,
  int rejected,
});

class DownloadTaskManager {
  DownloadTaskManager({
    required this.store,
    required this.cacheManager,
    required this.client,
    required this.resolveSelection,
    this.resolveSelectionWithAbort,
    this.taskClientFactory,
    this.ios,
    this.onWifiOrEthernet,
    this.concurrency = 5,
    this.connectionTimeout = const Duration(seconds: 15),
    this.resourceIdleTimeout = const Duration(seconds: 30),
    this.resourceTotalTimeout = const Duration(minutes: 5),
    this.stallTimeout = const Duration(seconds: 30),
    DownloadNetworkAccess initialNetworkAccess = DownloadNetworkAccess.allowed,
  }) : assert(concurrency > 0),
       assert(connectionTimeout > Duration.zero),
       assert(resourceIdleTimeout > Duration.zero),
       assert(resourceTotalTimeout > Duration.zero),
       assert(stallTimeout > Duration.zero),
       _networkAccess = initialNetworkAccess,
       _permits = DownloadPermitPool(concurrency);

  final CacheIndexStore store;
  final CacheManager cacheManager;
  final http.Client client;
  final DownloadSelectionResolver resolveSelection;
  final Future<PlaybackSelection?> Function(DownloadTask, Future<void>)?
  resolveSelectionWithAbort;

  /// Production creates a separate client for each cancellable task attempt.
  /// Tests may omit this to use their injected client.
  final http.Client Function()? taskClientFactory;
  final int concurrency;
  final IosDownload? ios;
  final bool Function()? onWifiOrEthernet;
  final _hosted = <String, String>{};
  final _handingOff = <String>{};
  final _awaitingRestore = <String>{};
  bool _retryIosRestore = false;
  bool _iosAvailable = false;
  final DownloadPermitPool _permits;
  final Duration connectionTimeout;
  final Duration resourceIdleTimeout;
  final Duration resourceTotalTimeout;
  final Duration stallTimeout;
  final Map<String, DownloadTask> _tasks = {};
  final Map<String, Future<void>> _running = {};
  final Map<String, _DownloadAttempt> _attempts = {};
  final Map<String, Timer> _stallTimers = {};
  final Map<String, int> _lastBytesAt = {};
  final Set<String> _stalled = {};
  // 连续失败只刷新一次。已完成资源数超过上次刷新时的值才重新允许刷新。
  final Map<String, int> _refreshAtCount = {};
  final Map<String, PlaybackSelection?> _pendingSelections = {};
  final _batchLock = AsyncMutex();
  final _staging = <String>{};
  final Set<String> _pauseRequested = {};
  final _pauseGeneration = <String, int>{};
  final Set<String> _cancelRequested = {};
  final AsyncMutex _lifecycleLock = AsyncMutex();
  bool _inBackground = false;
  bool _initializing = false;
  final Set<String> _cellularOverrides = {};
  final Map<String, Map<String, int>> _resourceLengths = {};
  final Map<String, List<({int atMs, int bytes})>> _speedSamples = {};
  final Map<String, Timer> _speedTimers = {};
  Timer? _progressEmitTimer;
  DownloadNetworkAccess _networkAccess;
  Future<void> _persistTail = Future<void>.value();
  final AsyncMutex _revisionLock = AsyncMutex();
  final StreamController<List<DownloadTask>> _changes =
      StreamController<List<DownloadTask>>.broadcast();

  Stream<List<DownloadTask>> get changes => _changes.stream;

  List<DownloadTask> get tasks => List.unmodifiable(
    _tasks.values.toList()
      ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs)),
  );

  Future<void> initialize() async {
    _initializing = true;
    var changed = false;
    try {
      final file = File('${store.root.path}/$downloadTaskFileName');
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map && decoded['tasks'] is List) {
          for (final item in decoded['tasks'] as List) {
            if (item is! Map) continue;
            try {
              final task = DownloadTask.fromJson(
                Map<String, dynamic>.from(item),
              );
              // 进程可能在后台被回收。仅恢复系统暂停或中断的任务。
              if (task.status == DownloadTaskStatus.downloading ||
                  (task.status == DownloadTaskStatus.paused &&
                      task.pauseReason == DownloadPauseReason.lifecycle)) {
                final manual = task.pauseReason == DownloadPauseReason.user;
                final queue =
                    !manual && _networkAccess == DownloadNetworkAccess.allowed;
                _tasks[task.taskId] = task.copyWith(
                  status: queue
                      ? DownloadTaskStatus.queued
                      : DownloadTaskStatus.paused,
                  pauseReason: manual
                      ? DownloadPauseReason.user
                      : DownloadPauseReason.network,
                  clearPauseReason: queue,
                  speedBytesPerSecond: 0,
                );
                changed = true;
              } else {
                _tasks[task.taskId] = task;
              }
            } catch (_) {}
          }
        }
      }
    } on FileSystemException {
      // A protected index can be temporarily unreadable before first unlock.
      // Never send an empty list to native orphan cleanup in that case.
      if (ios != null) rethrow;
    } catch (_) {}
    for (final task in _tasks.values.toList()) {
      final contentHash = task.contentKeyHash;
      final revisionHash = task.revisionKeyHash;
      final entry = contentHash == null || revisionHash == null
          ? null
          : await cacheManager.getEntry('$contentHash|$revisionHash');
      if (entry != null && !entry.matchesLabels(task.title, task.episodeName)) {
        if (task.status != DownloadTaskStatus.cancelled) {
          _tasks[task.taskId] = task.copyWith(
            status: DownloadTaskStatus.failed,
            error: DownloadFailureReason.invalidSelection,
            requiresSelection: true,
            speedBytesPerSecond: 0,
          );
          changed = true;
        }
        continue;
      }
      if (entry?.offlinePlayable == true &&
          task.status == DownloadTaskStatus.completed) {
        final restored = task.copyWith(
          status: DownloadTaskStatus.completed,
          expectedResourceCount: entry!.expectedResourceCount,
          completedResourceCount: entry.committedResourceCount,
          downloadedBytes: entry.completeBytes,
          totalBytes: entry.completeBytes,
          filterVersion: entry.filterVersion,
          speedBytesPerSecond: 0,
          clearError: true,
        );
        changed =
            changed ||
            restored.status != task.status ||
            restored.completedResourceCount != task.completedResourceCount ||
            restored.downloadedBytes != task.downloadedBytes ||
            restored.filterVersion != task.filterVersion;
        _tasks[task.taskId] = restored;
      } else if (task.status == DownloadTaskStatus.completed) {
        _tasks[task.taskId] = task.copyWith(
          status: DownloadTaskStatus.paused,
          expectedResourceCount: entry?.expectedResourceCount ?? 0,
          completedResourceCount: entry?.committedResourceCount ?? 0,
          downloadedBytes: entry?.completeBytes ?? 0,
          totalBytes: 0,
          speedBytesPerSecond: 0,
          error: DownloadFailureReason.cacheWriteFailed,
        );
        changed = true;
      } else if (entry != null) {
        if (entry.offlinePlayable) {
          await cacheManager.setExpectations(
            entry.key,
            entry.expectedResourceCount,
            requireFinalization: true,
          );
        }
        if (task.downloadedBytes != entry.completeBytes ||
            task.completedResourceCount != entry.committedResourceCount ||
            task.speedBytesPerSecond != 0) {
          _tasks[task.taskId] = task.copyWith(
            downloadedBytes: entry.completeBytes,
            completedResourceCount: entry.committedResourceCount,
            speedBytesPerSecond: 0,
          );
          changed = true;
        }
      }
    }
    if (ios != null) {
      await _restoreIos();
      if (_hosted.isNotEmpty || _awaitingRestore.isNotEmpty) changed = true;
    }
    if (changed) await _persist();
    _initializing = false;
    _emit();
    _pumpQueue();
  }

  Future<DownloadTask> enqueue(PlaybackSelection selection) async {
    if (!selection.hasStableIdentity) {
      throw const FormatException('缺少稳定的线路或剧集标识');
    }
    // Probe unknown URLs only after admission to the cancellable queue.
    if (selection.playbackSource.format != PlaybackFormat.hls &&
        selection.playbackSource.format != PlaybackFormat.unknown) {
      throw FormatException(
        '仅支持 HLS VOD 下载，当前格式：${playbackFormatLabel(selection.playbackSource.format)}',
      );
    }
    final contentKey = _contentKey(selection);
    for (final task in _tasks.values) {
      if (task.status != DownloadTaskStatus.cancelled &&
          task.contentKeyHash == contentKey.hash) {
        if (!task.matchesSelection(selection)) throw _identityConflict;
        if (task.status == DownloadTaskStatus.paused ||
            task.status == DownloadTaskStatus.failed) {
          await resume(task.taskId);
          return _tasks[task.taskId]!;
        }
        return task;
      }
    }
    return (await enqueueBatch([selection])).single;
  }

  static const _identityConflict = FormatException(
    '已有下载使用相同标识，但影片或剧集不同，请先核对下载管理中的旧任务',
  );

  Future<List<DownloadTask>> enqueueBatch(
    List<PlaybackSelection> selections,
  ) async => (await enqueueBatchWithResult(selections)).tasks;

  // Reject individual conflicts before staging. All accepted episodes still
  // share one atomic write, before any network probe or success feedback.
  Future<DownloadBatchResult> enqueueBatchWithResult(
    List<PlaybackSelection> selections,
  ) => _batchLock.synchronize(() async {
    final existing = {
      for (final task in _tasks.values)
        if (task.status != DownloadTaskStatus.cancelled)
          task.contentKeyHash: task,
    };
    final added = <String, PlaybackSelection>{};
    final result = <String, DownloadTask>{};
    FormatException? firstError;
    var duplicates = 0;
    for (final selection in selections) {
      if (!selection.hasStableIdentity) {
        firstError ??= const FormatException('缺少稳定的线路或剧集标识');
        continue;
      }
      final key = _contentKey(selection);
      final prior = result[key.hash] ?? existing[key.hash];
      if (prior != null) {
        if (!prior.matchesSelection(selection)) {
          firstError ??= _identityConflict;
          continue;
        }
        duplicates++;
        result[key.hash] = prior;
        continue;
      }
      final task = _newTask(selection, key);
      result[key.hash] = task;
      added[task.taskId] = selection;
    }
    if (result.isEmpty && firstError != null) throw firstError;
    final batch = (
      tasks: result.values.toList(),
      created: added.length,
      duplicates: duplicates,
      rejected: selections.length - added.length - duplicates,
    );
    if (added.isEmpty) return batch;
    _staging.addAll(added.keys);
    for (final task in result.values) {
      if (added.containsKey(task.taskId)) _tasks[task.taskId] = task;
    }
    try {
      await _persist();
    } catch (_) {
      for (final id in added.keys) {
        _tasks.remove(id);
      }
      rethrow;
    } finally {
      _staging.removeAll(added.keys);
    }
    _pendingSelections.addAll(added);
    _emit();
    _pumpQueue();
    return batch;
  });

  DownloadTask _newTask(PlaybackSelection selection, ContentKey contentKey) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final networkBlocked = _networkAccess != DownloadNetworkAccess.allowed;
    return DownloadTask(
      taskId: '${contentKey.hash}:$now:${Random().nextInt(1 << 20)}',
      sourceId: selection.sourceId,
      sourceVideoId: selection.sourceVideoId,
      title: selection.title,
      playbackLineIdentity: selection.playbackLineIdentity,
      episodeIdentity: selection.episodeIdentity,
      episodeId: selection.episode.id,
      episodeName: selection.episode.name,
      status: networkBlocked
          ? DownloadTaskStatus.paused
          : DownloadTaskStatus.queued,
      pauseReason: networkBlocked ? DownloadPauseReason.network : null,
      playbackUrl: selection.playbackSource.url.toString(),
      contentKeyHash: contentKey.hash,
      createdAtMs: now,
      updatedAtMs: now,
    );
  }

  Future<void> pause(
    String taskId, {
    bool waitUntilPaused = false,
    DownloadPauseReason reason = DownloadPauseReason.user,
  }) async {
    if (reason == DownloadPauseReason.user) {
      _cellularOverrides.remove(taskId);
    }
    _pauseGeneration[taskId] = (_pauseGeneration[taskId] ?? 0) + 1;
    _pauseRequested.add(taskId);
    _attempts[taskId]?.cancel();
    final running = _running[taskId];
    final task = _tasks[taskId];
    if (task != null &&
        (task.status == DownloadTaskStatus.queued ||
            task.status == DownloadTaskStatus.paused)) {
      await _set(
        task.copyWith(status: DownloadTaskStatus.paused, pauseReason: reason),
      );
    } else if (task != null && task.status == DownloadTaskStatus.downloading) {
      await _set(task.copyWith(pauseReason: reason));
    }
    // A resume can supersede this pause while the intent is being persisted.
    if (ios != null && _pauseRequested.contains(taskId)) await _stopIos(taskId);
    if (waitUntilPaused && running != null) await running;
  }

  /// Capture before the first await of a multi-task resume. A later pause,
  /// cancellation or deletion invalidates the pending action for this task.
  int? resumeGeneration(String taskId) =>
      _tasks.containsKey(taskId) && !_cancelRequested.contains(taskId)
      ? _pauseGeneration[taskId] ?? 0
      : null;

  Future<DownloadResumeResult> resume(
    String taskId, {
    bool allowCellularOnce = false,
  }) async {
    final generation = resumeGeneration(taskId);
    if (generation == null) return DownloadResumeResult.unavailable;
    if (_awaitingRestore.contains(taskId)) {
      await _lifecycleLock.synchronize(() async {
        if (_retryIosRestore) await _restoreIos();
      });
      if (_awaitingRestore.contains(taskId)) {
        return DownloadResumeResult.unavailable;
      }
    }
    final stopping =
        _pauseRequested.contains(taskId) ||
        _tasks[taskId]?.status == DownloadTaskStatus.failed;
    final running = _running[taskId];
    if (running != null && stopping) await running;
    if (generation != resumeGeneration(taskId)) {
      return DownloadResumeResult.unavailable;
    }
    final hosted = _hosted.containsKey(taskId);
    if (!hosted && _networkAccess == DownloadNetworkAccess.unavailable) {
      return DownloadResumeResult.unavailable;
    }
    if (!hosted &&
        _networkAccess == DownloadNetworkAccess.cellularBlocked &&
        !allowCellularOnce &&
        !_cellularOverrides.contains(taskId)) {
      return DownloadResumeResult.blockedByCellular;
    }
    if (allowCellularOnce) _cellularOverrides.add(taskId);
    if (running != null && !stopping) return DownloadResumeResult.started;
    _pauseRequested.remove(taskId);
    _stalled.remove(taskId);
    final task = _tasks[taskId];
    if (task == null || task.status == DownloadTaskStatus.completed) {
      return DownloadResumeResult.started;
    }
    // 显式重试失败任务需要刷新，普通暂停恢复优先复用本地清单。
    if (task.status == DownloadTaskStatus.failed && !hosted) {
      _refreshAtCount[taskId] = task.completedResourceCount;
    } else {
      _refreshAtCount.remove(taskId);
    }
    await _set(
      task.copyWith(
        status: DownloadTaskStatus.queued,
        clearError: true,
        clearPauseReason: true,
      ),
    );
    _pendingSelections[taskId] = null;
    _pumpQueue();
    return DownloadResumeResult.started;
  }

  Future<void> cancel(String taskId) async {
    _cancelRequested.add(taskId);
    _attempts[taskId]?.cancel();
    _pauseRequested.remove(taskId);
    _cellularOverrides.remove(taskId);
    final task = _tasks[taskId];
    if (task != null) {
      await _set(
        task.copyWith(
          status: DownloadTaskStatus.cancelled,
          error: DownloadFailureReason.cancelled,
        ),
      );
    }
    if (ios != null) await _stopIos(taskId);
  }

  /// Removes both the task record and its downloaded local files.
  Future<void> removeTask(String taskId) async {
    final task = _tasks[taskId];
    if (task == null) return;
    if (task.status == DownloadTaskStatus.queued ||
        task.status == DownloadTaskStatus.downloading ||
        _hosted.containsKey(taskId) ||
        _awaitingRestore.contains(taskId)) {
      await cancel(taskId);
      final running = _running[taskId];
      if (running != null) await running;
    }
    await _revisionLock.synchronize(() async {
      final latest = _tasks[taskId];
      if (latest == null) return;
      if (latest.contentKeyHash != null) {
        final result = await cacheManager.retireDownloadRevisions(
          latest.contentKeyHash!,
          retainedEntryKeys: _referencedEntryKeys(excludingTaskId: taskId),
          title: latest.title,
          episodeName: latest.episodeName,
          deletingEntryKey: _entryKey(latest),
        );
        if (result == DeleteResult.blocked || result == DeleteResult.failed) {
          throw StateError('本地文件删除失败');
        }
      }
      _tasks.remove(taskId);
      _awaitingRestore.remove(taskId);
      _pauseGeneration.remove(taskId);
      _refreshAtCount.remove(taskId);
      _pendingSelections.remove(taskId);
      _pauseRequested.remove(taskId);
      _cancelRequested.remove(taskId);
      _cellularOverrides.remove(taskId);
      await _persist();
      _emit();
    });
  }

  static String? _entryKey(DownloadTask task) =>
      task.contentKeyHash == null || task.revisionKeyHash == null
      ? null
      : '${task.contentKeyHash}|${task.revisionKeyHash}';

  Set<String> _referencedEntryKeys({String? excludingTaskId}) => {
    for (final task in _tasks.values)
      if (task.taskId != excludingTaskId && _entryKey(task) != null)
        _entryKey(task)!,
  };

  Future<void> clearFinishedTasks() async {
    final ids = tasks
        .where(
          (task) =>
              task.status == DownloadTaskStatus.completed ||
              task.status == DownloadTaskStatus.cancelled,
        )
        .map((task) => task.taskId)
        .toList();
    for (final id in ids) {
      await removeTask(id);
    }
  }

  /// Restores a task's selection without a network request when the manifest
  /// URL was persisted. Older tasks fall back to the repository resolver.
  Future<PlaybackSelection?> selectionForTask(DownloadTask task) async {
    try {
      return await _selectionForTask(task);
    } on DownloadSelectionMismatch {
      return null;
    }
  }

  Future<PlaybackSelection?> _selectionForTask(
    DownloadTask task, [
    _DownloadAttempt? attempt,
  ]) async {
    if (task.requiresSelection) return null;
    final url = Uri.tryParse(task.playbackUrl);
    if (url != null && url.isAbsolute && task.playbackUrl.isNotEmpty) {
      return task.selectionWithUrl(url);
    }
    // Tasks created before playbackUrl was persisted can still be played
    // offline by using the manifest URL stored in the completed cache entry.
    final contentKeyHash = task.contentKeyHash;
    if (contentKeyHash != null && contentKeyHash.isNotEmpty) {
      final entry = await cacheManager.findOffline(
        contentKeyHash,
        '',
        title: task.title,
        episodeName: task.episodeName,
      );
      final cachedUrl = Uri.tryParse(entry?.manifestBaseUrl ?? '');
      if (cachedUrl != null && cachedUrl.isAbsolute) {
        return task.selectionWithUrl(cachedUrl);
      }
    }
    if (attempt != null) return _refreshSelection(task, attempt);
    return resolveSelection(task);
  }

  Future<PlaybackSelection?> _refreshSelection(
    DownloadTask task,
    _DownloadAttempt attempt,
  ) {
    if (attempt.isCancelled || !_canDownload(task.taskId)) {
      throw const _DownloadInterrupted();
    }
    return resolveSelectionWithAbort?.call(task, attempt.cancelled) ??
        resolveSelection(task);
  }

  bool _canDownload(String id) =>
      _networkAccess == DownloadNetworkAccess.allowed ||
      (_networkAccess == DownloadNetworkAccess.cellularBlocked &&
          _cellularOverrides.contains(id));

  Future<DownloadResumeResult> retry(String taskId) => resume(taskId);

  Future<void> _resumeAutomatic(DownloadPauseReason reason) async {
    for (final task in tasks) {
      if (task.pauseReason != reason) continue;
      final id = task.taskId;
      if (_awaitingRestore.contains(id)) continue;
      // A pause records its reason before the workers have finished stopping.
      // A later user pause or cancellation must win, including during this wait.
      final stopping = _running[id];
      if (stopping != null && _pauseRequested.contains(id)) await stopping;
      final current = _tasks[id];
      if (current?.status != DownloadTaskStatus.paused ||
          current?.pauseReason != reason ||
          _cancelRequested.contains(id)) {
        continue;
      }
      if (_canDownload(id)) {
        await resume(id);
      } else if (reason == DownloadPauseReason.lifecycle) {
        await pause(id, reason: DownloadPauseReason.network);
      }
    }
  }

  Future<void> setNetworkAccess(DownloadNetworkAccess access) async {
    final changed = access != _networkAccess;
    _networkAccess = access;
    if (changed) _cellularOverrides.clear();
    if (_initializing) return;

    if (access == DownloadNetworkAccess.allowed) {
      await _resumeAutomatic(DownloadPauseReason.network);
      _pumpQueue();
      return;
    }

    final taskIds = tasks
        .where(
          (task) =>
              (task.status == DownloadTaskStatus.queued ||
                  task.status == DownloadTaskStatus.downloading) &&
              !_hosted.containsKey(task.taskId) &&
              !_cellularOverrides.contains(task.taskId),
        )
        .map((task) => task.taskId)
        .toList();
    // Cancel all in-flight clients before waiting for any disk write.
    await Future.wait([
      for (final taskId in taskIds)
        if (!_shouldStop(taskId))
          pause(taskId, reason: DownloadPauseReason.network),
    ]);
  }

  Future<void> pauseAll() => _pauseAll(includeAutomatic: true);

  Future<void> _pauseAll({required bool includeAutomatic}) async {
    // Publish the user's intent for the entire batch before the first await,
    // including tasks still waiting for network/foreground recovery.
    await Future.wait([
      for (final task in tasks)
        if (task.canPause &&
            (includeAutomatic || !task.waitingForAutomaticResume))
          pause(task.taskId, waitUntilPaused: true),
    ]);
  }

  Future<void> pauseForBackground() => _lifecycleLock.synchronize(() async {
    _inBackground = true;
    if (ios != null) _cellularOverrides.clear();
    await Future.wait([
      for (final task in tasks)
        if ((task.status == DownloadTaskStatus.queued ||
                task.status == DownloadTaskStatus.downloading) &&
            !_hosted.containsKey(task.taskId) &&
            !_handingOff.contains(task.taskId) &&
            !_shouldStop(task.taskId))
          pause(
            task.taskId,
            reason: DownloadPauseReason.lifecycle,
            waitUntilPaused: true,
          ),
    ]);
  });

  Future<void> resumeFromForeground() => _lifecycleLock.synchronize(() async {
    _inBackground = false;
    if (_retryIosRestore) await _restoreIos();
    for (final id in _hosted.keys) {
      _stopSpeedTimer(id);
    }
    await _resumeAutomatic(DownloadPauseReason.lifecycle);
    _pumpQueue();
  });

  Future<void> dispose() async {
    await _pauseAll(includeAutomatic: false);
    if (_running.isNotEmpty) {
      await Future.wait(_running.values.toList());
    }
    await _persist();
    _progressEmitTimer?.cancel();
    _progressEmitTimer = null;
    await _changes.close();
  }

  void _pumpQueue() {
    if (_changes.isClosed || _inBackground) return;
    final queued = tasks.where(
      (task) =>
          task.status == DownloadTaskStatus.queued &&
          !_staging.contains(task.taskId) &&
          !_awaitingRestore.contains(task.taskId) &&
          !_running.containsKey(task.taskId) &&
          (_hosted.containsKey(task.taskId) || _canDownload(task.taskId)),
    );
    for (final task in queued) {
      if (ios == null && _running.length >= concurrency) break;
      // Handed-off jobs no longer occupy a Dart preparation slot. Prepare
      // one more batch so native scheduling can advance while Dart sleeps.
      if (ios != null &&
          !_hosted.containsKey(task.taskId) &&
          (_running.length >= concurrency * 2 ||
              _running.keys.where((id) => !_hosted.containsKey(id)).length >=
                  concurrency)) {
        continue;
      }
      final initial = _pendingSelections.remove(task.taskId);
      _running[task.taskId] = _run(task.taskId, initial).whenComplete(() {
        _running.remove(task.taskId);
        _pumpQueue();
      });
    }
  }

  Future<void> _run(String taskId, PlaybackSelection? initial) async {
    var task = _tasks[taskId];
    if (task == null) return;
    final attempt = _DownloadAttempt(
      taskClientFactory?.call() ?? client,
      ownsClient: taskClientFactory != null,
    );
    _attempts[taskId] = attempt;
    _lastBytesAt[taskId] = DateTime.now().millisecondsSinceEpoch;
    final watchdogInterval = Duration(
      milliseconds: min(1000, max(1, stallTimeout.inMilliseconds ~/ 2)),
    );
    _stallTimers[taskId] = Timer.periodic(watchdogInterval, (_) {
      final last = _lastBytesAt[taskId];
      if (last == null || _shouldStop(taskId) || _hosted.containsKey(taskId)) {
        return;
      }
      if (DateTime.now().millisecondsSinceEpoch - last >=
          stallTimeout.inMilliseconds) {
        _stalled.add(taskId);
        attempt.cancel();
      }
    });
    CacheRef? ref;
    var preserveStaged = false;
    try {
      if (_cancelRequested.contains(taskId)) return;
      task = await _set(
        task.copyWith(
          status: DownloadTaskStatus.downloading,
          phase: ios == null ? null : DownloadPhase.preparing,
        ),
      );
      _resourceLengths[taskId] = {};
      final parser = HlsParser(
        client: attempt,
        adFilter: const AdFilter(enabled: true),
      );
      final saved = initial == null ? await _savedDecision(task, parser) : null;
      final refresh =
          task.requiresSelection || _refreshAtCount.containsKey(taskId);
      if (_hosted.containsKey(taskId) &&
          (saved == null || task.playbackUrl.isEmpty)) {
        throw const _DownloadException(
          DownloadFailureReason.offlineFilesIncomplete,
        );
      }
      final currentTask = task;
      PlaybackSelection? fresh;
      if (refresh) {
        try {
          fresh = await attempt.run(
            () => _refreshSelection(currentTask, attempt),
            const Duration(seconds: 20),
          );
        } on DownloadSelectionMismatch {
          rethrow;
        } on _DownloadInterrupted {
          rethrow;
        } catch (_) {
          // The saved URL and manifest can still complete an offline task.
        }
        if (task.requiresSelection && fresh == null) {
          throw const DownloadSelectionMismatch();
        }
      }
      var selection =
          initial ??
          fresh ??
          await attempt.run(
            () => _selectionForTask(currentTask, attempt),
            const Duration(seconds: 20),
          );
      if (selection == null ||
          !selection.hasStableIdentity ||
          !task.matchesSelection(selection)) {
        throw const DownloadSelectionMismatch();
      }
      final contentKey = _contentKey(selection);
      if (task.contentKeyHash != null &&
          task.contentKeyHash != contentKey.hash) {
        throw const DownloadSelectionMismatch();
      }
      if ((saved == null || refresh) &&
          selection.playbackSource.format == PlaybackFormat.unknown) {
        final unresolved = selection;
        selection = await attempt.run(
          () =>
              PlaybackUrlResolver(client: attempt).resolveSelection(unresolved),
          const Duration(seconds: 25),
        );
      }
      if ((saved == null || refresh) &&
          selection.playbackSource.format != PlaybackFormat.hls) {
        throw const _DownloadException(DownloadFailureReason.unsupportedFormat);
      }
      // 暂停恢复直接使用落盘清单。地址过期时由 _queueFreshRetry 刷新一次。
      final currentSelection = selection;
      var decision = saved != null && !refresh
          ? saved
          : await attempt.run(
              () => parser.resolve(currentSelection.playbackSource),
              const Duration(seconds: 45),
            );
      if (!decision.isCacheable || decision.mediaPlaylist == null) {
        final reason = _reasonForManifest(decision.reason);
        if (saved == null ||
            fresh != null ||
            reason != DownloadFailureReason.manifestRequestFailed ||
            decision.httpStatusCode != null && decision.httpStatusCode! < 500) {
          throw _DownloadException(reason);
        }
        // Only the verified original plan may fill gaps during an outage.
        // Keep the retry counter until a resource has actually been committed.
        decision = saved;
      }
      final token = _proxyToken();
      final verifiedKeys = <Uri, List<int>>{};
      HlsProxyPlan? resumed;
      if (decision != saved &&
          saved != null &&
          task.contentKeyHash == contentKey.hash &&
          _unsigned(selection.playbackSource.url) ==
              _unsigned(Uri.parse(task.playbackUrl))) {
        resumed = _matchSignedResources(
          parser,
          token,
          saved.mediaPlaylist!,
          decision.mediaPlaylist!,
        );
        if (resumed != null &&
            decision.mediaPlaylist!.hasEncryption &&
            !await _keysMatch(
              task,
              resumed,
              attempt,
              selection.playbackSource.headers,
              verifiedKeys,
            )) {
          final freshPlaylist = decision.mediaPlaylist!;
          if (hlsRevisionKeyHash(
                freshPlaylist.baseUri,
                _fingerprint(freshPlaylist),
              ) ==
              task.revisionKeyHash) {
            // 原地址和清单均未变化时，没有独立版本可安全重建，禁止混用密钥。
            throw const CacheResourceValidationException();
          }
          resumed = null;
        }
        // 磁盘清单、版本和代理使用原始 ID，只有回源请求使用新签名。
        if (resumed != null) decision = saved;
      }
      final playlist = decision.mediaPlaylist!;
      final sourcePlaylist = decision.sourcePlaylist ?? playlist;
      final plan = resumed ?? parser.buildProxyPlan(playlist, token);
      if (plan.resources.isEmpty) {
        throw const _DownloadException(DownloadFailureReason.unsupportedHls);
      }
      final fingerprint = _fingerprint(playlist);
      final revisionKeyHash = hlsRevisionKeyHash(playlist.baseUri, fingerprint);
      final origins = _DownloadOrigins(store, contentKey.hash, revisionKeyHash);
      final requestUrls = decision == saved && resumed == null
          ? await origins.restore(plan.resources)
          : plan.resources;
      if (refresh &&
          decision == saved &&
          resumed == null &&
          playlist.hasEncryption &&
          !await _keysMatch(
            task,
            plan,
            attempt,
            selection.playbackSource.headers,
            verifiedKeys,
            origins: requestUrls,
          )) {
        // An unavailable manifest does not prove that the key stayed put.
        throw const CacheResourceValidationException();
      }
      final mapping = playlist.timelineMapping;
      final filterVersion = mapping == null ? 0 : downloadFilterVersion;
      final timelineVersion = mapping == null ? 0 : adTimelineVersion;
      late CacheEntry entry;
      await _revisionLock.synchronize(() async {
        if (attempt.isCancelled) throw const _DownloadInterrupted();
        final protectedEntry = await cacheManager.upsertDownloadEntry(
          CacheEntry(
            contentKeyVersion: contentKey.version,
            contentKeyHash: contentKey.hash,
            revisionKeyHash: revisionKeyHash,
            manifestFingerprint: fingerprint,
            manifestBaseUrl: urlNormalizer.normalizeToString(
              currentSelection.playbackSource.url,
            ),
            filterVersion: filterVersion,
            timelineVersion: timelineVersion,
            sourceId: currentSelection.sourceId,
            sourceVideoId: currentSelection.sourceVideoId,
            title: currentSelection.title,
            playbackLineIdentity: currentSelection.playbackLineIdentity,
            playbackLineName: '',
            episodeIdentity: currentSelection.episodeIdentity,
            episodeId: currentSelection.episode.id,
            episodeName: currentSelection.episode.name,
          ),
        );
        entry = protectedEntry.entry;
        ref = protectedEntry.ref;
        if (resumed != null) {
          await origins.save(requestUrls);
        } else if (decision != saved) {
          await store.saveSourceManifest(
            contentKey.hash,
            revisionKeyHash,
            sourcePlaylist.raw,
          );
        }
        await store.saveProxyManifest(
          contentKey.hash,
          revisionKeyHash,
          plan.proxyManifest,
        );
        if (mapping != null) {
          await _saveTimeline(
            contentKey.hash,
            revisionKeyHash,
            fingerprint,
            mapping,
            decision.filterConfidence,
          );
        }
        await cacheManager.setExpectations(
          entry.key,
          plan.expectedResourceCount,
          requireFinalization: true,
        );
        if (attempt.isCancelled) throw const _DownloadInterrupted();
        await _set(
          _tasks[taskId]!.copyWith(
            requiresSelection: false,
            contentKeyHash: contentKey.hash,
            revisionKeyHash: revisionKeyHash,
            expectedResourceCount: plan.expectedResourceCount,
            completedResourceCount: entry.committedResourceCount,
            downloadedBytes: entry.completeBytes,
            totalBytes: 0,
            filterVersion: filterVersion,
            mediaPlaylistUrl: playlist.baseUri.toString(),
            playbackUrl: currentSelection.playbackSource.url.toString(),
          ),
        );
        // 先落盘新引用，再回收旧版本；与其他任务绑定/删除串行，避免
        // 把另一个尚未保存引用的新版本误当成无主文件。
        try {
          await cacheManager.retireDownloadRevisions(
            contentKey.hash,
            retainedEntryKeys: _referencedEntryKeys(),
            title: currentTask.title,
            episodeName: currentTask.episodeName,
          );
        } catch (_) {
          // 清理失败不阻断新版本下载；删除任务时仍会处理这些旧版本。
        }
      });
      ResourceFetcher makeFetcher([IosFile? file]) => ResourceFetcher(
        client: file ?? attempt,
        sessionHeaders: currentSelection.playbackSource.headers,
        manager: cacheManager,
        store: store,
        entryKey: entry.key,
        contentKeyHash: contentKey.hash,
        revisionKeyHash: revisionKeyHash,
        onResourceLength: (resourceId, length) {
          _resourceLengths[taskId]?[resourceId] = length;
        },
        onBytesReceived: file != null
            ? null
            : (bytes) => _recordBytes(taskId, bytes),
        failOnCacheUnavailable: true,
        isCancelled: () => attempt.isCancelled,
        encryptedSegments: playlist.hasEncryption,
        verifiedKeys: verifiedKeys,
      );
      // 密钥校验成功后再启动并发分片，避免错误密钥留下无法验证的部分视频。
      final keys = <MapEntry<String, Uri>>[];
      final media = <MapEntry<String, Uri>>[];
      for (final resource in requestUrls.entries) {
        (plan.extByResourceId[resource.key] == 'key' ? keys : media).add(
          resource,
        );
      }
      final fetcher = makeFetcher();
      final resources = [...keys, ...media];
      var cursor = 0;
      Future<void> worker(int end) async {
        while (cursor < end) {
          if (_shouldStop(taskId)) return;
          final index = cursor++;
          final resource = resources[index];
          final id = resource.key;
          final ext = plan.extByResourceId[id] ?? 'bin';
          final existing = await cacheManager.resourceRecord(entry.key, id);
          if (existing?.complete == true) {
            _lastBytesAt[taskId] = DateTime.now().millisecondsSinceEpoch;
            _resourceLengths[taskId]?[id] = existing!.size;
            continue;
          }
          if (_hosted.containsKey(taskId)) {
            // A restored job must already have all its keys. Never fetch a
            // missing key during offline reconciliation.
            throw const _DownloadException(
              DownloadFailureReason.offlineFilesIncomplete,
            );
          }
          final release = await _permits.acquire(cancelled: attempt.cancelled);
          if (release == null) return;
          try {
            if (_shouldStop(taskId)) return;
            final result = await attempt.run(
              () => fetcher.fetch(
                origin: resource.value,
                resourceId: id,
                ext: ext,
              ),
              connectionTimeout,
            );
            if (result.statusCode >= 400) {
              throw _DownloadException(switch (result.statusCode) {
                401 || 403 => DownloadFailureReason.sourceAccessDenied,
                404 || 410 => DownloadFailureReason.sourceMissing,
                _ => DownloadFailureReason.network,
              });
            }
            await attempt.drain(
              result.body,
              idleTimeout: resourceIdleTimeout,
              totalTimeout: resourceTotalTimeout,
            );
          } catch (_) {
            attempt.cancel();
            rethrow;
          } finally {
            release();
          }
          final saved = await cacheManager.resourceRecord(entry.key, id);
          if (saved?.complete != true) {
            throw const _DownloadException(
              DownloadFailureReason.cacheWriteFailed,
            );
          }
          await _updateProgress(taskId, entry.key, resources.length);
        }
      }

      if (keys.isNotEmpty) {
        await Future.wait([
          for (var i = 0; i < min(concurrency, keys.length); i++)
            worker(keys.length),
        ]);
      }
      final handled =
          ios != null &&
          !_shouldStop(taskId) &&
          await _transferIos(
            taskId: taskId,
            attempt: attempt,
            entry: entry,
            media: media,
            extensions: plan.extByResourceId,
            headers: selection.playbackSource.headers,
            expected: resources.length,
            makeFetcher: makeFetcher,
          );
      if (!handled && !_shouldStop(taskId)) {
        await Future.wait([
          for (var i = 0; i < concurrency; i++) worker(resources.length),
        ]);
      }
      if (_cancelRequested.contains(taskId)) return;
      if (_pauseRequested.contains(taskId)) {
        await _set(_tasks[taskId]!.copyWith(status: DownloadTaskStatus.paused));
        return;
      }
      if (attempt.isCancelled) throw const _DownloadInterrupted();

      // 过滤已在解析阶段完成，分片集合与在线播放一致，无需后置过滤步骤。
      if (ios != null) {
        _stopSpeedTimer(taskId);
        _showPhase(taskId, DownloadPhase.verifying);
      }
      final finalized = await cacheManager.finalizeEntry(entry.key);
      if (!finalized) {
        throw const _DownloadException(
          DownloadFailureReason.offlineFilesIncomplete,
        );
      }
      final current = await cacheManager.getEntry(entry.key);
      if (current == null || !current.offlinePlayable) {
        throw const _DownloadException(
          DownloadFailureReason.offlineFilesIncomplete,
        );
      }
      if (_shouldStop(taskId)) throw const _DownloadInterrupted();
      await _set(
        _tasks[taskId]!.copyWith(
          status: DownloadTaskStatus.completed,
          completedResourceCount: resources.length,
          expectedResourceCount: resources.length,
          downloadedBytes: current.completeBytes,
          totalBytes: current.completeBytes,
          filterVersion: filterVersion,
          filterConfidence: decision.filterConfidence,
          clearError: true,
          speedBytesPerSecond: 0,
        ),
      );
    } on DownloadSelectionMismatch {
      await _fail(taskId, DownloadFailureReason.invalidSelection);
    } on CacheIdentityConflict {
      await _fail(taskId, DownloadFailureReason.invalidSelection);
    } on CacheQuotaException {
      preserveStaged = await _holdIos(taskId);
      await _fail(taskId, DownloadFailureReason.quotaExceeded);
    } on CacheResourceValidationException {
      if (!await _queueFreshRetry(
        taskId,
        DownloadFailureReason.invalidEncryptionKey,
      )) {
        await _fail(taskId, DownloadFailureReason.invalidEncryptionKey);
      }
    } on CacheResourceIntegrityException catch (error) {
      final reason = error.kind == CacheResourceIntegrityKind.truncated
          ? DownloadFailureReason.resourceTruncated
          : DownloadFailureReason.resourceInvalid;
      // 有些源在签名过期时返回 HTTP 200 的 HTML 错误页。
      if (!await _queueFreshRetry(taskId, reason)) {
        await _fail(taskId, reason);
      }
    } on PlaybackUrlResolutionException {
      if (!await _queueFreshRetry(
        taskId,
        DownloadFailureReason.manifestRequestFailed,
      )) {
        await _fail(taskId, DownloadFailureReason.manifestRequestFailed);
      }
    } on CacheEntryNotWritableException {
      await _fail(taskId, DownloadFailureReason.cacheWriteFailed);
    } on CacheUpstreamStreamException {
      if (!await _queueFreshRetry(taskId, DownloadFailureReason.network)) {
        await _fail(taskId, DownloadFailureReason.network);
      }
    } on CacheFetchCancelledException {
      if (!await _queueFreshRetry(taskId, DownloadFailureReason.network)) {
        await _fail(taskId, DownloadFailureReason.network);
      }
    } on FileSystemException catch (error) {
      preserveStaged = error.osError?.errorCode == 28 && await _holdIos(taskId);
      await _fail(
        taskId,
        error.osError?.errorCode == 28
            ? DownloadFailureReason.quotaExceeded
            : DownloadFailureReason.localWriteFailed,
      );
    } on _DownloadException catch (error) {
      if (_pauseRequested.contains(taskId)) {
        await _set(_tasks[taskId]!.copyWith(status: DownloadTaskStatus.paused));
      } else if (!_cancelRequested.contains(taskId)) {
        if (await _queueFreshRetry(taskId, error.reason)) return;
        final current = _tasks[taskId];
        if (current != null) {
          await _set(
            current.copyWith(
              status: DownloadTaskStatus.failed,
              error: error.reason,
            ),
          );
        }
      }
    } on SocketException {
      if (!await _queueFreshRetry(taskId, DownloadFailureReason.network)) {
        await _fail(taskId, DownloadFailureReason.network);
      }
    } on http.ClientException {
      if (!await _queueFreshRetry(taskId, DownloadFailureReason.network)) {
        await _fail(taskId, DownloadFailureReason.network);
      }
    } on HttpException {
      if (!await _queueFreshRetry(taskId, DownloadFailureReason.network)) {
        await _fail(taskId, DownloadFailureReason.network);
      }
    } on TimeoutException {
      if (!await _queueFreshRetry(taskId, DownloadFailureReason.network)) {
        await _fail(taskId, DownloadFailureReason.network);
      }
    } on _DownloadInterrupted {
      final reason = _stalled.contains(taskId)
          ? DownloadFailureReason.stalled
          : DownloadFailureReason.network;
      if (!await _queueFreshRetry(taskId, reason)) await _fail(taskId, reason);
    } catch (_) {
      await _fail(taskId, DownloadFailureReason.unexpected);
    } finally {
      if (ios != null && !preserveStaged) await _stopIos(taskId);
      _stallTimers.remove(taskId)?.cancel();
      _lastBytesAt.remove(taskId);
      _attempts.remove(taskId);
      attempt.close();
      _stopSpeedTimer(taskId);
      await ref?.dispose();
    }
  }

  Future<bool> _queueFreshRetry(
    String taskId,
    DownloadFailureReason reason,
  ) async {
    if (_shouldStop(taskId) || _refreshAtCount.containsKey(taskId)) {
      return false;
    }
    if (reason != DownloadFailureReason.sourceAccessDenied &&
        reason != DownloadFailureReason.sourceMissing &&
        reason != DownloadFailureReason.resourceInvalid &&
        reason != DownloadFailureReason.invalidEncryptionKey &&
        reason != DownloadFailureReason.manifestRequestFailed &&
        reason != DownloadFailureReason.network &&
        reason != DownloadFailureReason.stalled) {
      return false;
    }
    final task = _tasks[taskId];
    if (task == null) return false;
    _refreshAtCount[taskId] = task.completedResourceCount;
    _pendingSelections[taskId] = null;
    await _set(
      task.copyWith(status: DownloadTaskStatus.queued, speedBytesPerSecond: 0),
    );
    return true;
  }

  Future<void> _fail(String taskId, DownloadFailureReason reason) async {
    var current = _tasks[taskId];
    if (current == null) return;
    if (reason == DownloadFailureReason.invalidSelection) {
      current = current.copyWith(requiresSelection: true);
    }
    if (_pauseRequested.contains(taskId)) {
      await _set(current.copyWith(status: DownloadTaskStatus.paused));
    } else if (!_cancelRequested.contains(taskId)) {
      await _set(
        current.copyWith(status: DownloadTaskStatus.failed, error: reason),
      );
    }
  }

  bool _shouldStop(String taskId) =>
      _pauseRequested.contains(taskId) || _cancelRequested.contains(taskId);

  Future<void> _updateProgress(
    String taskId,
    String entryKey,
    int expected,
  ) async {
    final entry = await cacheManager.getEntry(entryKey);
    final task = _tasks[taskId];
    if (entry == null || task == null) return;
    final previous = _refreshAtCount[taskId];
    if (previous != null && entry.committedResourceCount > previous) {
      _refreshAtCount.remove(taskId);
    }
    final lengths = _resourceLengths[taskId] ?? const <String, int>{};
    final allLengthsKnown =
        lengths.length >= expected &&
        lengths.values.every((length) => length > 0);
    final knownTotal = allLengthsKnown
        ? lengths.values.fold<int>(0, (sum, value) => sum + value)
        : 0;
    final updated = task.copyWith(
      completedResourceCount: entry.committedResourceCount,
      expectedResourceCount: expected,
      downloadedBytes: entry.completeBytes,
      totalBytes: knownTotal > 0 ? knownTotal : 0,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _tasks[taskId] = updated;
    await _persist();
    _scheduleProgressEmit();
  }

  void _recordBytes(String taskId, int bytes) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _lastBytesAt[taskId] = now;
    final samples = _speedSamples.putIfAbsent(taskId, () => []);
    samples.add((atMs: now, bytes: bytes));
    samples.removeWhere((sample) => now - sample.atMs > 3000);
    // 在途数据取消时会被丢弃，仅参与速度统计。下载进度由已提交分片更新。
    if (_speedTimers.containsKey(taskId)) return;
    _speedTimers[taskId] = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _flushSpeed(taskId),
    );
  }

  void _flushSpeed(String taskId) {
    final task = _tasks[taskId];
    final samples = _speedSamples[taskId];
    if (task == null || samples == null || samples.isEmpty) {
      _stopSpeedTimer(taskId);
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    samples.removeWhere((sample) => now - sample.atMs > 3000);
    if (samples.isEmpty) {
      _stopSpeedTimer(taskId);
      return;
    }
    final bytes = samples.fold<int>(0, (sum, sample) => sum + sample.bytes);
    final elapsedMs = max(1000, now - samples.first.atMs);
    _tasks[taskId] = task.copyWith(
      speedBytesPerSecond: (bytes * 1000 / elapsedMs).round(),
    );
    _scheduleProgressEmit();
  }

  void _stopSpeedTimer(String taskId) {
    _speedTimers.remove(taskId)?.cancel();
    _speedSamples.remove(taskId);
    final task = _tasks[taskId];
    if (task != null && task.speedBytesPerSecond != 0) {
      _tasks[taskId] = task.copyWith(speedBytesPerSecond: 0);
      _emit();
    }
  }

  Future<DownloadTask> _set(DownloadTask task) async {
    final updated = task.copyWith(
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _tasks[task.taskId] = updated;
    await _persist();
    _emit();
    return updated;
  }

  Future<void> _persist() async {
    final next = _persistTail.then<void>((_) async {
      await writeJsonAtomic(File('${store.root.path}/$downloadTaskFileName'), {
        'schemaVersion': 1,
        'tasks': _tasks.values.map((task) => task.toJson()).toList(),
      });
    });
    _persistTail = next.catchError((_) {});
    await next;
  }

  void _emit() {
    _progressEmitTimer?.cancel();
    _progressEmitTimer = null;
    if (!_changes.isClosed) _changes.add(tasks);
  }

  /// 合并网络块、分片完成和多任务速度更新，避免下载页随每个数据块重建。
  /// 状态切换仍通过 [_emit] 立即发布。
  void _scheduleProgressEmit() {
    if (_changes.isClosed || _progressEmitTimer != null) return;
    _progressEmitTimer = Timer(const Duration(milliseconds: 500), () {
      _progressEmitTimer = null;
      _emit();
    });
  }

  Future<void> _saveTimeline(
    String contentKeyHash,
    String revisionKeyHash,
    String fingerprint,
    TimelineMapping? mapping,
    double? confidence,
  ) async {
    final file = File(
      '${store.entryDir(contentKeyHash, revisionKeyHash).path}/$cacheTimelineFileName',
    );
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'schemaVersion': 1,
        'manifestFingerprint': fingerprint,
        'filterVersion': downloadFilterVersion,
        'timelineVersion': mapping == null ? 0 : adTimelineVersion,
        'confidence': confidence,
        'removedRanges': [
          for (final range in mapping?.ranges ?? const <RemovedRange>[])
            {'startMs': range.startMs, 'endMs': range.endMs},
        ],
      }),
      flush: true,
    );
  }

  static ContentKey _contentKey(PlaybackSelection selection) =>
      ContentKeyBuilder().build(
        ContentKeyParts(
          sourceId: selection.sourceId,
          sourceVideoId: selection.sourceVideoId,
          playbackLineIdentity: selection.playbackLineIdentity,
          episodeIdentity: selection.episodeIdentity,
        ),
      );

  static DownloadFailureReason _reasonForManifest(String? reason) {
    final text = reason ?? '';
    if (text.contains('直播')) return DownloadFailureReason.liveStream;
    if (text.contains('加密')) return DownloadFailureReason.encryptedStream;
    if (text.contains('标签') || text.contains('变体')) {
      return DownloadFailureReason.unsupportedHls;
    }
    if (text.contains('请求') || text.contains('HTTP')) {
      return DownloadFailureReason.manifestRequestFailed;
    }
    return DownloadFailureReason.unsupportedHls;
  }

  static String _proxyToken() {
    final random = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}

class _DownloadException implements Exception {
  const _DownloadException(this.reason);
  final DownloadFailureReason reason;
}

class _DownloadInterrupted implements Exception {
  const _DownloadInterrupted();
}

class _DownloadAttempt extends http.BaseClient {
  _DownloadAttempt(this.client, {required this.ownsClient});

  final http.Client client;
  final bool ownsClient;
  final Completer<void> _cancelled = Completer<void>();
  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get cancelled => _cancelled.future;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (isCancelled) throw const _DownloadInterrupted();
    return client.send(request);
  }

  Future<T> run<T>(Future<T> Function() work, Duration timeout) {
    if (isCancelled) throw const _DownloadInterrupted();
    return Future.any<T>([
      work(),
      _cancelled.future.then<T>((_) => throw const _DownloadInterrupted()),
    ]).timeout(
      timeout,
      onTimeout: () {
        cancel();
        throw TimeoutException('下载请求超时', timeout);
      },
    );
  }

  Future<void> drain(
    Stream<List<int>> body, {
    required Duration idleTimeout,
    required Duration totalTimeout,
  }) async {
    final completed = Completer<void>();
    final subscription = body
        .timeout(
          idleTimeout,
          onTimeout: (sink) => sink.addError(
            const _DownloadException(DownloadFailureReason.stalled),
          ),
        )
        .listen(
          (_) {},
          onError: (Object error, StackTrace stackTrace) {
            if (!completed.isCompleted) {
              completed.completeError(error, stackTrace);
            }
          },
          onDone: () {
            if (!completed.isCompleted) completed.complete();
          },
          cancelOnError: true,
        );
    try {
      await run(() => completed.future, totalTimeout);
    } finally {
      await subscription.cancel();
    }
  }

  void cancel() {
    if (_cancelled.isCompleted) return;
    _cancelled.complete();
    if (ownsClient) client.close();
  }

  @override
  void close() => cancel();
}

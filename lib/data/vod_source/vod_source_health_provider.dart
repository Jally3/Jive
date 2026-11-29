import 'dart:convert';
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/vod_source.dart';
import '../video_repository.dart';
import 'vod_source_health_service.dart';

const _healthKeyPrefix = 'source_health_';

class SourceHealth {
  SourceHealth({
    required this.ok,
    required this.latencyMs,
    required this.checkedAt,
    this.message,
    this.legacy = false,
  });

  factory SourceHealth.fromJson(Map<String, dynamic> json) => SourceHealth(
    ok: json['ok'] == true,
    latencyMs: json['latencyMs'] is int ? json['latencyMs'] as int : 0,
    checkedAt:
        DateTime.tryParse('${json['checkedAt'] ?? ''}') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    legacy: true,
    message: json['message'] is String ? json['message'] as String : null,
  );

  final bool ok;
  final int latencyMs;
  final DateTime checkedAt;
  final String? message;
  final bool legacy;

  Map<String, dynamic> toJson() => {
    'ok': ok,
    'latencyMs': latencyMs,
    'checkedAt': checkedAt.toIso8601String(),
    if (message != null) 'message': message,
  };
}

class SourceHealthState {
  SourceHealthState({
    Map<String, SourceHealth> results = const {},
    Set<String> checking = const {},
    this.unsaved = false,
  }) : results = Map.unmodifiable(results),
       checking = Set.unmodifiable(checking);
  final Map<String, SourceHealth> results;
  final Set<String> checking;
  final bool unsaved;
}

final vodSourceHealthProvider =
    AsyncNotifierProvider<VodSourceHealthNotifier, SourceHealthState>(
      VodSourceHealthNotifier.new,
    );

final vodSourceHealthPreferencesProvider = sourceHealthPreferencesProvider;

/// Historical list checks remain compatible; decisions belong to the service.
class VodSourceHealthNotifier extends AsyncNotifier<SourceHealthState> {
  final _queue = <_QueuedCheck>[];
  final _pending = <String, Future<void>>{};
  int _active = 0;

  @override
  Future<SourceHealthState> build() async {
    final service = ref.read(sourceHealthServiceProvider);
    final prefs = await ref.watch(vodSourceHealthPreferencesProvider.future);
    await service.ready;
    final results = <String, SourceHealth>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_healthKeyPrefix) ||
          key == SourceHealthService.storageKey) {
        continue;
      }
      try {
        final raw = prefs.getString(key);
        if (raw == null) continue;
        results[key.substring(_healthKeyPrefix.length)] = SourceHealth.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
      } catch (_) {
        /* Damaged legacy records are independent. */
      }
    }
    var subscribed = true;
    var updateScheduled = false;
    void update() {
      if (!subscribed || updateScheduled) return;
      updateScheduled = true;
      // Playback may finish during widget disposal. Keep service evidence
      // synchronous, but publish its provider projection after that lifecycle.
      scheduleMicrotask(() {
        updateScheduled = false;
        if (!subscribed || !ref.mounted || !state.hasValue) return;
        final current = state.requireValue;
        if (current.unsaved == service.unsaved) return;
        state = AsyncData(
          SourceHealthState(
            results: current.results,
            checking: current.checking,
            unsaved: service.unsaved,
          ),
        );
      });
    }

    service.addListener(update);
    ref.onDispose(() {
      subscribed = false;
      service.removeListener(update);
      _cancelQueuedChecks();
    });
    return SourceHealthState(results: results, unsaved: service.unsaved);
  }

  Future<void> check(VodSource source) => _enqueue(source);

  Future<void> _enqueue(
    VodSource source, {
    bool Function(VodSource)? canStart,
  }) async {
    await future;
    if (!ref.mounted) return;
    final pending = _pending[source.id];
    if (pending != null) return pending;
    final task = _QueuedCheck(source, canStart);
    _queue.add(task);
    _pending[source.id] = task.done.future;
    state = AsyncData(
      SourceHealthState(
        results: state.requireValue.results,
        checking: {...state.requireValue.checking, source.id},
        unsaved: state.requireValue.unsaved,
      ),
    );
    _drain();
    return task.done.future;
  }

  void _drain() {
    while (_active < 2 && _queue.isNotEmpty && ref.mounted) {
      final task = _queue.removeAt(0);
      if (task.canStart?.call(task.source) == false) {
        _finish(task);
        continue;
      }
      _active++;
      unawaited(_run(task));
    }
  }

  Future<void> _run(_QueuedCheck task) async {
    final source = task.source;
    final service = ref.read(sourceHealthServiceProvider);
    final repository = ref.read(videoRepositoryProvider);
    final stopwatch = Stopwatch()..start();
    var ok = false;
    SourceFailureReason? reason;
    try {
      if (repository is HealthAwareVideoRepository) {
        await (repository as HealthAwareVideoRepository).fetchPageWithHealth(
          source,
          timeout: const Duration(seconds: 8),
        );
      } else {
        await service.observe(
          source,
          SourceCapability.list,
          () => repository.fetchPage(source),
          timeout: const Duration(seconds: 8),
        );
      }
      ok = true;
    } catch (error) {
      reason = SourceHealthService.classifyError(error);
    }
    await service.flush();
    _active--;
    _finish(
      task,
      result: SourceHealth(
        ok: ok,
        latencyMs: stopwatch.elapsedMilliseconds,
        checkedAt: DateTime.now(),
        message: reason?.name,
      ),
      unsaved: service.unsaved,
    );
    _drain();
  }

  void _finish(_QueuedCheck task, {SourceHealth? result, bool? unsaved}) {
    final id = task.source.id;
    _pending.remove(id);
    if (ref.mounted) {
      final latest = state.requireValue;
      state = AsyncData(
        SourceHealthState(
          results: {...latest.results, if (result != null) id: result},
          checking: {...latest.checking}..remove(id),
          unsaved: unsaved ?? latest.unsaved,
        ),
      );
    }
    task.done.complete();
  }

  /// Active requests settle normally; tasks not started produce no sample.
  void cancelPendingChecks() {
    _cancelQueuedChecks();
    if (ref.mounted && state.hasValue) {
      state = AsyncData(
        SourceHealthState(
          results: state.requireValue.results,
          checking: _pending.keys.toSet(),
          unsaved: state.requireValue.unsaved,
        ),
      );
    }
  }

  void _cancelQueuedChecks() {
    for (final task in _queue) {
      _pending.remove(task.source.id);
      task.done.complete();
    }
    _queue.clear();
  }

  Future<void> checkAll(
    Iterable<VodSource> sources, {
    bool includeDisabled = false,
    bool Function(VodSource)? canStart,
  }) => Future.wait([
    for (final source in sources)
      if (includeDisabled || source.enabled)
        _enqueue(source, canStart: canStart),
  ]);
}

class _QueuedCheck {
  _QueuedCheck(this.source, this.canStart);
  final VodSource source;
  final bool Function(VodSource)? canStart;
  final done = Completer<void>();
}

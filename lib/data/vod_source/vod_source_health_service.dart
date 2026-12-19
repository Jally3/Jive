import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/vod_source.dart';
import '../network/diagnostic_http_client.dart';
import '../playback/trace/playback_trace_config.dart';

enum SourceCapability { list, search, detail, resolve, playback }

enum SourceHealthStatus { unknown, healthy, degraded, cooling, trial }

enum SourceHealthOutcome { success, failure, neutral }

enum SourceFailureReason {
  timeout,
  connection,
  protocol,
  rateLimited,
  denied,
  server,
  resource,
  cancelled,
  offline,
  unknown,
}

abstract interface class SourceHealthFailure {
  SourceFailureReason? get healthReason;
  Duration? get retryAfter;
}

String connectionFingerprint(VodSource source) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          source.baseUri.toString(),
          source.adapterType,
          source.pluginConfigUri?.toString(),
        ]),
      ),
    )
    .toString();

class SourceHealthOperation {
  SourceHealthOperation(
    this.operationId,
    this.key,
    this.sourceId,
    this.capability,
    this.session,
    this.startedAt,
    this.automatic,
    this.offline,
  );
  final int operationId;
  final String key, sourceId, session;
  final SourceCapability capability;
  final DateTime startedAt;
  final bool automatic, offline;
  final Stopwatch elapsed = Stopwatch()..start();
  bool completed = false;
}

class SourceHealthSample {
  const SourceHealthSample({
    required this.operationId,
    required this.startedAt,
    required this.finishedAt,
    required this.outcome,
    required this.latencyMs,
    this.reason,
    this.automatic = false,
    this.session = '',
    this.legacy = false,
  });
  final int operationId, latencyMs;
  final DateTime startedAt, finishedAt;
  final SourceHealthOutcome outcome;
  final SourceFailureReason? reason;
  final bool automatic, legacy;
  final String session;
  Map<String, Object?> toJson() => {
    'id': operationId,
    'start': startedAt.toIso8601String(),
    'end': finishedAt.toIso8601String(),
    'outcome': outcome.name,
    'latency': latencyMs,
    'reason': reason?.name,
    'automatic': automatic,
    'session': session,
    'legacy': legacy,
  };
  factory SourceHealthSample.fromJson(Map<String, dynamic> j) =>
      SourceHealthSample(
        operationId: j['id'] as int,
        startedAt: DateTime.parse(j['start'] as String),
        finishedAt: DateTime.parse(j['end'] as String),
        outcome: SourceHealthOutcome.values.byName(j['outcome'] as String),
        latencyMs: j['latency'] as int,
        reason: j['reason'] == null
            ? null
            : SourceFailureReason.values.byName(j['reason'] as String),
        automatic: j['automatic'] == true,
        session: j['session'] as String? ?? '',
        legacy: j['legacy'] == true,
      );
}

class SourceCapabilityHealth {
  const SourceCapabilityHealth({
    this.status = SourceHealthStatus.unknown,
    this.cooldownUntil,
    this.lastResult,
    this.lastManualUse,
    this.samples = const [],
    this.consecutiveFailures = 0,
    this.cooldownLevel = 0,
  });
  final SourceHealthStatus status;
  final DateTime? cooldownUntil, lastManualUse;
  final SourceHealthSample? lastResult;
  final List<SourceHealthSample> samples;
  final int consecutiveFailures, cooldownLevel;
}

class _Record {
  final List<SourceHealthSample> samples = [];
  SourceHealthSample? latest;
  DateTime? until, manual;
  Duration? deadline;
  int failures = 0, level = 0, sequence = 0;
  String session = '';
}

/// Local evidence only. Reading state never starts a network request.
class SourceHealthService extends ChangeNotifier {
  SourceHealthService({
    DateTime Function()? clock,
    Duration Function()? monotonicClock,
    Future<SharedPreferences> Function()? preferences,
  }) : _clock = clock ?? DateTime.now,
       _preferences = preferences {
    _timer.start();
    _monotonic =
        monotonicClock ??
        (clock != null
            ? () => _clock().difference(_origin)
            : () => _timer.elapsed);
    _origin = _clock();
    ready = _load();
  }
  static const storageKey = 'source_health_v1';
  final DateTime Function() _clock;
  final Future<SharedPreferences> Function()? _preferences;
  final Stopwatch _timer = Stopwatch();
  late final DateTime _origin;
  late final Duration Function() _monotonic;
  late final Future<void> ready;
  final Map<String, _Record> _records = {};
  final Set<String> _trials = {};
  String _session = 'initial';
  String? _network;
  bool _offline = false,
      unsaved = false,
      _futureSchema = false,
      _disposed = false;
  int _sequence = 0;
  Future<void> _writes = Future.value();
  String get networkSession => _session;
  bool get isOffline => _offline;
  String _key(VodSource source, SourceCapability capability) =>
      '${source.id}|${connectionFingerprint(source)}|${capability.name}';

  SourceCapabilityHealth stateFor(
    VodSource source,
    SourceCapability capability,
  ) {
    final r = _records[_key(source, capability)];
    if (r == null) {
      final legacy = capability == SourceCapability.list
          ? _records['${source.id}|legacy|list']
          : null;
      return SourceCapabilityHealth(
        samples: List.unmodifiable(
          legacy?.samples ?? const <SourceHealthSample>[],
        ),
      );
    }
    final last = r.latest;
    final valid =
        last != null &&
        r.session == _session &&
        _clock().difference(last.finishedAt) < const Duration(hours: 24) &&
        !last.finishedAt.isAfter(_clock().add(const Duration(minutes: 5)));
    var status = SourceHealthStatus.unknown;
    if (valid) {
      if (r.until != null) {
        status = _monotonic() < (r.deadline ?? Duration.zero)
            ? SourceHealthStatus.cooling
            : SourceHealthStatus.trial;
      } else if (r.failures > 0) {
        status = SourceHealthStatus.degraded;
      } else if (last.outcome == SourceHealthOutcome.success) {
        status = SourceHealthStatus.healthy;
      }
    }
    return SourceCapabilityHealth(
      status: status,
      cooldownUntil: valid ? r.until : null,
      lastResult: last,
      lastManualUse: r.manual,
      samples: List.unmodifiable(r.samples),
      consecutiveFailures: valid ? r.failures : 0,
      cooldownLevel: valid ? r.level : 0,
    );
  }

  bool canAutoRequest(VodSource source, SourceCapability capability) =>
      source.enabled &&
      (capability != SourceCapability.search || source.search) &&
      !_offline &&
      stateFor(source, capability).status != SourceHealthStatus.cooling &&
      !_trials.contains(_key(source, capability));
  bool tryAcquireTrial(VodSource source, SourceCapability capability) {
    if (!canAutoRequest(source, capability)) return false;
    if (stateFor(source, capability).status == SourceHealthStatus.trial) {
      _trials.add(_key(source, capability));
    }
    return true;
  }

  void releaseTrial(VodSource source, SourceCapability capability) =>
      _trials.remove(_key(source, capability));
  void updateNetwork(String network, {bool offline = false}) {
    if (_network == network && _offline == offline) return;
    _network = network;
    _offline = offline;
    _session = 'network-${++_sequence}';
    _trials.clear();
    _notify();
  }

  SourceHealthOperation beginOperation(
    VodSource source,
    SourceCapability capability, {
    bool automatic = false,
  }) {
    final key = _key(source, capability);
    final r = _records.putIfAbsent(key, _Record.new);
    final op = SourceHealthOperation(
      ++_sequence,
      key,
      source.id,
      capability,
      _session,
      _clock(),
      automatic,
      _offline,
    );
    r.sequence = op.operationId;
    return op;
  }

  void completeOperation(
    SourceHealthOperation op,
    SourceHealthOutcome outcome, {
    SourceFailureReason? reason,
    Duration? retryAfter,
    bool? automatic,
  }) {
    if (op.completed) return;
    op.completed = true;
    op.elapsed.stop();
    final r = _records[op.key];
    if (op.session == _session && op.operationId == r?.sequence) {
      _trials.remove(op.key);
    }
    if (r == null) return;
    if (op.offline || op.session != _session) {
      outcome = SourceHealthOutcome.neutral;
      reason = SourceFailureReason.offline;
    }
    final sample = SourceHealthSample(
      operationId: op.operationId,
      startedAt: op.startedAt,
      finishedAt: _clock(),
      outcome: outcome,
      latencyMs: op.elapsed.elapsedMilliseconds,
      reason: reason,
      automatic: automatic ?? op.automatic,
      session: op.session,
    );
    r.samples.add(sample);
    r.samples.removeWhere(
      (s) => _clock().difference(s.finishedAt) > const Duration(days: 30),
    );
    if (r.samples.length > 20) r.samples.removeRange(0, r.samples.length - 20);
    if (op.capability == SourceCapability.playback &&
        op.operationId == r.sequence &&
        op.session == _session &&
        outcome != SourceHealthOutcome.neutral) {
      r.latest = sample;
      r.session = _session;
      r.failures = 0;
      r.level = 0;
      r.until = null;
      r.deadline = null;
      _notify();
      unawaited(flush());
      return;
    }
    if (op.operationId == r.sequence &&
        op.session == _session &&
        outcome != SourceHealthOutcome.neutral &&
        reason != SourceFailureReason.resource &&
        !(outcome == SourceHealthOutcome.failure &&
            (reason == null || reason == SourceFailureReason.unknown))) {
      final previous = r.latest;
      if (r.session != _session ||
          previous == null ||
          _clock().difference(previous.finishedAt) >=
              const Duration(hours: 24)) {
        r.level = 0;
        r.failures = 0;
        r.until = null;
      }
      r.latest = sample;
      r.session = _session;
      if (!sample.automatic) r.manual = sample.finishedAt;
      if (outcome == SourceHealthOutcome.success) {
        r.level = 0;
        r.failures = 0;
        r.until = null;
        r.deadline = null;
      } else {
        if (r.until != null ||
            ++r.failures >= 2 ||
            reason == SourceFailureReason.rateLimited ||
            reason == SourceFailureReason.denied) {
          r.level = (r.level + 1).clamp(1, 3);
          final base = [
            const Duration(minutes: 10),
            const Duration(minutes: 30),
            const Duration(hours: 2),
          ][r.level - 1];
          final duration = retryAfter != null && retryAfter > base
              ? (retryAfter > const Duration(hours: 2)
                    ? const Duration(hours: 2)
                    : retryAfter)
              : base;
          r.until = _clock().add(duration);
          r.deadline = _monotonic() + duration;
          r.failures = 0;
        }
      }
    }
    _notify();
    unawaited(flush());
  }

  void restoreAutomatic(
    VodSource source, {
    SourceCapability capability = SourceCapability.search,
  }) {
    final r = _records[_key(source, capability)];
    if (r == null) return;
    r.latest = null;
    r.until = null;
    r.deadline = null;
    r.level = 0;
    r.failures = 0;
    r.sequence = ++_sequence;
    releaseTrial(source, capability);
    _notify();
    unawaited(flush());
  }

  void clearRecords(VodSource source) {
    _records.removeWhere((key, _) => key.startsWith('${source.id}|'));
    _trials.removeWhere((key) => key.startsWith('${source.id}|'));
    _notify();
    unawaited(flush());
  }

  static SourceFailureReason classifyError(Object error) {
    if (error is SourceHealthFailure && error.healthReason != null) {
      return error.healthReason!;
    }
    if (error is TimeoutException) return SourceFailureReason.timeout;
    if (error is http.RequestAbortedException) {
      return SourceFailureReason.cancelled;
    }
    if (error is SocketException ||
        error is HandshakeException ||
        error is http.ClientException) {
      return SourceFailureReason.connection;
    }
    if (error is FormatException) return SourceFailureReason.protocol;
    // Adapters expose sanitized domain messages, never store their raw text.
    final text = error.toString();
    if (RegExp(r'429|限流').hasMatch(text)) {
      return SourceFailureReason.rateLimited;
    }
    if (RegExp(r'401|403|海外 IP|签名校验').hasMatch(text)) {
      return SourceFailureReason.denied;
    }
    if (RegExp(r'404|没有找到|不存在|没有可用|未提供播放|未返回播放|匹配').hasMatch(text)) {
      return SourceFailureReason.resource;
    }
    if (RegExp(r'超时').hasMatch(text)) return SourceFailureReason.timeout;
    if (RegExp(r'网络|连接|证书').hasMatch(text)) {
      return SourceFailureReason.connection;
    }
    if (RegExp(r'5\d\d|服务器响应异常').hasMatch(text)) {
      return SourceFailureReason.server;
    }
    if (RegExp(r'解析|格式|无法识别|无效.*数据|协议').hasMatch(text)) {
      return SourceFailureReason.protocol;
    }
    return SourceFailureReason.unknown;
  }

  Future<T> observe<T>(
    VodSource source,
    SourceCapability capability,
    Future<T> Function() request, {
    bool automatic = false,
    // A shared request may gain or lose its manual subscriber while in flight.
    bool Function()? automaticAtCompletion,
    Future<void>? abortTrigger,
    Duration? timeout,
  }) async {
    // Keep startup requests from replacing persisted evidence before it loads.
    if (_preferences != null) await ready;
    final op = beginOperation(source, capability, automatic: automatic);
    try {
      var future = request();
      if (timeout != null) future = future.timeout(timeout);
      if (abortTrigger != null) {
        future = Future.any([
          future,
          abortTrigger.then<T>((_) => throw http.RequestAbortedException()),
        ]);
      }
      final result = await future;
      completeOperation(
        op,
        SourceHealthOutcome.success,
        automatic: automaticAtCompletion?.call(),
      );
      return result;
    } catch (error) {
      final reason = classifyError(error);
      if (PlaybackTraceConfig.enabled) {
        writeDiagnostic('JIVE_SOURCE_ERROR', {
          'operationId': op.operationId,
          'sourceId': source.id,
          'host': source.baseUri.host,
          'capability': capability.name,
          'networkSession': networkSession,
          'offline': isOffline,
          'elapsedMs': op.elapsed.elapsedMilliseconds,
          'timeoutMs': timeout?.inMilliseconds,
          'reason': reason.name,
          ...diagnosticErrorFields(error),
        });
      }
      completeOperation(
        op,
        reason == SourceFailureReason.cancelled
            ? SourceHealthOutcome.neutral
            : SourceHealthOutcome.failure,
        reason: reason,
        retryAfter: error is SourceHealthFailure ? error.retryAfter : null,
        automatic: automaticAtCompletion?.call(),
      );
      rethrow;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _load() async {
    if (_preferences == null) return;
    try {
      final prefs = await _preferences();
      final raw = prefs.getString(storageKey);
      final data = raw == null
          ? <String, dynamic>{
              'schemaVersion': 1,
              'records': <String, dynamic>{},
            }
          : jsonDecode(raw) as Map<String, dynamic>;
      if (data['schemaVersion'] != 1) {
        _futureSchema = true;
        return;
      }
      for (final entry in (data['records'] as Map<String, dynamic>).entries) {
        try {
          final j = entry.value as Map<String, dynamic>;
          final r = _Record();
          for (final item in j['samples'] as List) {
            try {
              final s = SourceHealthSample.fromJson(
                Map<String, dynamic>.from(item as Map),
              );
              if (_clock().difference(s.finishedAt) <=
                  const Duration(days: 30)) {
                r.samples.add(s);
              }
            } catch (_) {
              /* Ignore damaged individual sample. */
            }
          }
          if (r.samples.isEmpty) continue;
          if (r.samples.length > 20) {
            r.samples.removeRange(0, r.samples.length - 20);
          }
          r.latest = j['latest'] == null
              ? null
              : SourceHealthSample.fromJson(
                  Map<String, dynamic>.from(j['latest'] as Map),
                );
          r.failures = (j['failures'] as int).clamp(0, 1);
          r.level = (j['level'] as int).clamp(0, 3);
          r.session = _session;
          r.manual = DateTime.tryParse('${j['manual']}');
          r.until = DateTime.tryParse('${j['until']}');
          if (r.until != null) {
            var remaining = r.until!.difference(_clock());
            if (remaining > const Duration(hours: 2)) {
              remaining = const Duration(hours: 2);
            }
            if (remaining < Duration.zero) remaining = Duration.zero;
            r.until = _clock().add(remaining);
            r.deadline = _monotonic() + remaining;
          }
          final live = _records[entry.key];
          if (live == null || live.samples.isEmpty) {
            // A synchronous caller may begin an operation before ready. Load
            // its prior evidence while retaining the current operation order.
            if (live != null) r.sequence = live.sequence;
            _records[entry.key] = r;
          }
        } catch (_) {
          /* One damaged source must not hide other evidence. */
        }
      }
      if (prefs.getString('source_health_migrated_v1') != '1') {
        for (final key in prefs.getKeys().where(
          (k) =>
              k.startsWith('source_health_') &&
              k != storageKey &&
              k != 'source_health_migrated_v1',
        )) {
          try {
            final j = jsonDecode(prefs.getString(key)!) as Map<String, dynamic>;
            final date = DateTime.parse(j['checkedAt'] as String);
            if (_clock().difference(date) > const Duration(days: 30)) continue;
            final legacyKey =
                '${key.substring('source_health_'.length)}|legacy|list';
            final r = _records.putIfAbsent(legacyKey, _Record.new);
            if (r.samples.isEmpty) {
              r.samples.add(
                SourceHealthSample(
                  operationId: 0,
                  startedAt: date,
                  finishedAt: date,
                  outcome: j['ok'] == true
                      ? SourceHealthOutcome.success
                      : SourceHealthOutcome.failure,
                  latencyMs: j['latencyMs'] as int? ?? 0,
                  legacy: true,
                ),
              );
            }
          } catch (_) {
            /* Malformed old records never block migration. */
          }
        }
        await flush();
        if (!unsaved) await prefs.setString('source_health_migrated_v1', '1');
      }
      _notify();
    } catch (_) {
      /* Storage does not block business requests. */
    }
  }

  Future<void> flush() {
    if (_preferences == null) return Future.value();
    if (_futureSchema) {
      unsaved = true;
      _notify();
      return Future.value();
    }
    _writes = _writes.then((_) async {
      try {
        final prefs = await _preferences();
        final json = jsonEncode({
          'schemaVersion': 1,
          'records': {
            for (final entry in _records.entries)
              entry.key: {
                'samples': entry.value.samples.map((s) => s.toJson()).toList(),
                'latest': entry.value.latest?.toJson(),
                'failures': entry.value.failures,
                'level': entry.value.level,
                'until': entry.value.until?.toIso8601String(),
                'manual': entry.value.manual?.toIso8601String(),
              },
          },
        });
        var saved = false;
        for (var attempt = 0; attempt < 2 && !saved; attempt++) {
          try {
            saved =
                await prefs.setString(storageKey, json) &&
                prefs.getString(storageKey) == json;
          } catch (_) {
            /* bounded retry */
          }
        }
        unsaved = !saved;
      } catch (_) {
        unsaved = true;
      }
      _notify();
    });
    return _writes;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer.stop();
    super.dispose();
  }
}

final sourceHealthPreferencesProvider = FutureProvider<SharedPreferences>(
  (ref) => SharedPreferences.getInstance(),
);
final sourceHealthServiceProvider = Provider<SourceHealthService>((ref) {
  final service = SourceHealthService(
    preferences: () => ref.read(sourceHealthPreferencesProvider.future),
  );
  if (!Platform.isAndroid && !Platform.isIOS) {
    ref.onDispose(service.dispose);
    return service;
  }
  final connectivity = Connectivity();
  var initialized = false;
  void update(List<ConnectivityResult> result) {
    final sorted = result.map((v) => v.name).toList()..sort();
    if (!initialized) {
      initialized = true;
      service._network = sorted.join(',');
      service._offline = result.contains(ConnectivityResult.none);
      return;
    }
    service.updateNetwork(
      sorted.join(','),
      offline: result.contains(ConnectivityResult.none),
    );
  }

  unawaited(
    connectivity.checkConnectivity().then(update).catchError((Object _) {}),
  );
  final subscription = connectivity.onConnectivityChanged.listen(
    update,
    onError: (Object _) {},
  );
  ref.onDispose(() {
    unawaited(subscription.cancel());
    service.dispose();
  });
  return service;
});

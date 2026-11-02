import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/domain/vod_source.dart';

void main() {
  final source = VodSource(
    id: 'a',
    name: 'A',
    baseUri: Uri.parse('https://a.test'),
    adapterType: 'mac_cms_v10',
  );
  test('health service can be safely disposed repeatedly', () {
    final service = SourceHealthService();
    service.dispose();
    expect(service.dispose, returnsNormally);
  });
  test('capability cooldown escalates after trial and resets on success', () {
    var now = DateTime(2026, 10, 28);
    final service = SourceHealthService(clock: () => now);
    void finish(
      SourceHealthOutcome outcome, [
      SourceCapability cap = SourceCapability.search,
    ]) => service.completeOperation(
      service.beginOperation(source, cap),
      outcome,
      reason: SourceFailureReason.timeout,
    );
    finish(SourceHealthOutcome.failure);
    expect(
      service.stateFor(source, SourceCapability.search).status,
      SourceHealthStatus.degraded,
    );
    finish(SourceHealthOutcome.failure);
    expect(service.canAutoRequest(source, SourceCapability.search), false);
    finish(SourceHealthOutcome.success, SourceCapability.list);
    expect(service.canAutoRequest(source, SourceCapability.search), false);
    now = now.add(const Duration(minutes: 10));
    expect(
      service.stateFor(source, SourceCapability.search).status,
      SourceHealthStatus.trial,
    );
    expect(service.tryAcquireTrial(source, SourceCapability.search), true);
    expect(service.tryAcquireTrial(source, SourceCapability.search), false);
    finish(SourceHealthOutcome.failure);
    expect(
      service.stateFor(source, SourceCapability.search).cooldownUntil,
      now.add(const Duration(minutes: 30)),
    );
    finish(SourceHealthOutcome.success);
    expect(
      service.stateFor(source, SourceCapability.search).status,
      SourceHealthStatus.healthy,
    );
  });
  test(
    'old operations, neutral, network changes and connection edits do not poison decisions',
    () {
      final service = SourceHealthService();
      final old = service.beginOperation(source, SourceCapability.search);
      final latest = service.beginOperation(source, SourceCapability.search);
      service.completeOperation(latest, SourceHealthOutcome.success);
      service.completeOperation(
        old,
        SourceHealthOutcome.failure,
        reason: SourceFailureReason.timeout,
      );
      service.completeOperation(
        latest,
        SourceHealthOutcome.failure,
        reason: SourceFailureReason.timeout,
      );
      expect(
        service.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.healthy,
      );
      service.completeOperation(
        service.beginOperation(source, SourceCapability.search),
        SourceHealthOutcome.neutral,
      );
      expect(
        service.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.healthy,
      );
      final pending = service.beginOperation(source, SourceCapability.search);
      service.updateNetwork('wifi');
      service.completeOperation(
        pending,
        SourceHealthOutcome.failure,
        reason: SourceFailureReason.timeout,
      );
      expect(
        service.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.unknown,
      );
      expect(
        service
            .stateFor(
              VodSource(
                id: 'a',
                name: 'A',
                baseUri: Uri.parse('https://b.test'),
                adapterType: 'mac_cms_v10',
              ),
              SourceCapability.search,
            )
            .status,
        SourceHealthStatus.unknown,
      );
    },
  );
  test(
    'startup operations retain loaded cooldown and operation ordering',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime(2026, 10, 28);
      final seed = SourceHealthService(
        clock: () => now,
        preferences: () async => prefs,
      );
      await seed.ready;
      for (var i = 0; i < 2; i++) {
        seed.completeOperation(
          seed.beginOperation(source, SourceCapability.search),
          SourceHealthOutcome.failure,
          reason: SourceFailureReason.timeout,
        );
      }
      await seed.flush();
      seed.dispose();
      final delayedPreferences = Completer<SharedPreferences>();
      final restored = SourceHealthService(
        clock: () => now,
        preferences: () => delayedPreferences.future,
      );
      addTearDown(restored.dispose);
      final old = restored.beginOperation(source, SourceCapability.search);
      final latest = restored.beginOperation(source, SourceCapability.search);
      delayedPreferences.complete(prefs);
      await restored.ready;
      expect(
        restored.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.cooling,
      );
      expect(
        restored.stateFor(source, SourceCapability.search).samples,
        hasLength(2),
      );
      restored.completeOperation(
        latest,
        SourceHealthOutcome.failure,
        reason: SourceFailureReason.timeout,
      );
      expect(
        restored.stateFor(source, SourceCapability.search).cooldownUntil,
        now.add(const Duration(minutes: 30)),
      );
      restored.completeOperation(old, SourceHealthOutcome.success);
      expect(
        restored.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.cooling,
      );
      await restored.flush();
    },
  );
  test(
    'observed startup requests wait for persisted health evidence',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final delayedPreferences = Completer<SharedPreferences>();
      final service = SourceHealthService(
        preferences: () => delayedPreferences.future,
      );
      addTearDown(service.dispose);
      var requested = false;
      final result = service.observe(source, SourceCapability.search, () async {
        requested = true;
        return 42;
      });
      await Future<void>.delayed(Duration.zero);
      expect(requested, isFalse);
      delayedPreferences.complete(prefs);
      expect(await result, 42);
      expect(requested, isTrue);
      await service.flush();
    },
  );
  test(
    'restart restores cooldown; future schema stays untouched; failed writes retain memory',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime(2026, 10, 28);
      final service = SourceHealthService(
        clock: () => now,
        preferences: () async => prefs,
      );
      await service.ready;
      for (var i = 0; i < 2; i++) {
        service.completeOperation(
          service.beginOperation(source, SourceCapability.search),
          SourceHealthOutcome.failure,
          reason: SourceFailureReason.timeout,
        );
      }
      await service.flush();
      final restored = SourceHealthService(
        clock: () => now,
        preferences: () async => prefs,
      );
      await restored.ready;
      expect(
        restored.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.cooling,
      );
      await prefs.setString(
        SourceHealthService.storageKey,
        jsonEncode({'schemaVersion': 99, 'private': 'preserve'}),
      );
      final future = SourceHealthService(preferences: () async => prefs);
      await future.ready;
      future.completeOperation(
        future.beginOperation(source, SourceCapability.search),
        SourceHealthOutcome.success,
      );
      await future.flush();
      expect(
        jsonDecode(
          prefs.getString(SourceHealthService.storageKey)!,
        )['schemaVersion'],
        99,
      );
    },
  );
  test(
    'timeout settles once; aborted request remains neutral; old samples expire',
    () async {
      var now = DateTime(2026, 10, 28);
      final service = SourceHealthService(clock: () => now);
      final pending = Completer<int>();
      await expectLater(
        service.observe(
          source,
          SourceCapability.search,
          () => pending.future,
          timeout: Duration.zero,
        ),
        throwsA(isA<TimeoutException>()),
      );
      pending.complete(1);
      await Future<void>.delayed(Duration.zero);
      expect(
        service.stateFor(source, SourceCapability.search).samples,
        hasLength(1),
      );
      final abort = Completer<void>();
      final operation = service.observe(
        source,
        SourceCapability.search,
        () => Completer<int>().future,
        abortTrigger: abort.future,
      );
      abort.complete();
      await expectLater(operation, throwsException);
      expect(
        service.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.degraded,
      );
      now = now.add(const Duration(hours: 24));
      expect(
        service.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.unknown,
      );
    },
  );
  test(
    'legacy migration preserves list history without search credit and bounds diagnostics',
    () async {
      final now = DateTime(2026, 10, 28);
      SharedPreferences.setMockInitialValues({
        'source_health_a': jsonEncode({
          'ok': true,
          'latencyMs': 45,
          'checkedAt': now.toIso8601String(),
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final service = SourceHealthService(
        clock: () => now,
        preferences: () async => prefs,
      );
      await service.ready;
      expect(
        service.stateFor(source, SourceCapability.list).samples.single.legacy,
        true,
      );
      expect(
        service.stateFor(source, SourceCapability.list).status,
        SourceHealthStatus.unknown,
      );
      expect(
        service.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.unknown,
      );
      expect(prefs.getString('source_health_migrated_v1'), '1');
      for (var i = 0; i < 25; i++) {
        service.completeOperation(
          service.beginOperation(source, SourceCapability.list),
          SourceHealthOutcome.success,
        );
      }
      expect(
        service.stateFor(source, SourceCapability.list).samples,
        hasLength(20),
      );
      await service.flush();
    },
  );
  test(
    'cooldown uses monotonic time and playback resource failure remains visible independently',
    () {
      var now = DateTime(2026, 10, 28);
      var elapsed = Duration.zero;
      final service = SourceHealthService(
        clock: () => now,
        monotonicClock: () => elapsed,
      );
      for (var i = 0; i < 2; i++) {
        service.completeOperation(
          service.beginOperation(source, SourceCapability.search),
          SourceHealthOutcome.failure,
          reason: SourceFailureReason.timeout,
        );
      }
      now = now.add(const Duration(hours: 1));
      expect(
        service.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.cooling,
      );
      elapsed = const Duration(minutes: 10);
      expect(
        service.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.trial,
      );
      service.completeOperation(
        service.beginOperation(source, SourceCapability.playback),
        SourceHealthOutcome.failure,
        reason: SourceFailureReason.resource,
      );
      expect(
        service.stateFor(source, SourceCapability.playback).lastResult!.outcome,
        SourceHealthOutcome.failure,
      );
      expect(
        service.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.trial,
      );
    },
  );
}

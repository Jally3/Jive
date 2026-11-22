import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_health_provider.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _source = VodSource(
  id: 'a',
  name: 'A',
  baseUri: Uri.parse('https://a.example.com'),
  adapterType: 'mac_cms_v10',
);

class _Repository implements VideoRepository {
  final pending = Completer<VideoPage>();
  int calls = 0;
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) {
    calls++;
    return pending.future;
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => throw UnimplementedError();
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('health completion during widget disposal is safe', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(vodSourceHealthProvider.future);
    final service = container.read(sourceHealthServiceProvider);
    final operation = service.beginOperation(
      _source,
      SourceCapability.playback,
    );
    Widget tree(bool visible) => UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) {
            ref.watch(vodSourceHealthProvider);
            return visible
                ? _CompleteOnDispose(
                    onDispose: () => service.completeOperation(
                      operation,
                      SourceHealthOutcome.neutral,
                    ),
                  )
                : const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pumpWidget(tree(true));
    await tester.pumpWidget(tree(false));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(operation.completed, isTrue);
    expect(
      service
          .stateFor(_source, SourceCapability.playback)
          .samples
          .single
          .outcome,
      SourceHealthOutcome.neutral,
    );
  });

  test(
    'service-only changes do not republish unchanged provider state',
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(vodSourceHealthProvider.future);
      final service = container.read(sourceHealthServiceProvider);
      var publications = 0;
      container.listen(vodSourceHealthProvider, (_, _) => publications++);
      service.updateNetwork('wifi');
      service.updateNetwork('cellular');
      await Future<void>.delayed(Duration.zero);
      expect(publications, 0);
    },
  );

  test(
    'unsaved changes publish once after synchronous service notifications',
    () async {
      SharedPreferences.setMockInitialValues({
        SourceHealthService.storageKey: jsonEncode({'schemaVersion': 99}),
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(vodSourceHealthProvider.future);
      final service = container.read(sourceHealthServiceProvider);
      var publications = 0;
      container.listen(vodSourceHealthProvider, (_, _) => publications++);
      final first = service.flush();
      final second = service.flush();
      expect(
        container.read(vodSourceHealthProvider).requireValue.unsaved,
        isFalse,
      );
      await Future.wait([first, second]);
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(vodSourceHealthProvider).requireValue.unsaved,
        isTrue,
      );
      expect(publications, 1);
    },
  );

  test('disposing provider invalidates pending health projection', () async {
    SharedPreferences.setMockInitialValues({
      SourceHealthService.storageKey: jsonEncode({'schemaVersion': 99}),
    });
    final container = ProviderContainer();
    await container.read(vodSourceHealthProvider.future);
    final service = container.read(sourceHealthServiceProvider);
    var publications = 0;
    container.listen(vodSourceHealthProvider, (_, _) => publications++);
    final flush = service.flush();
    container.dispose();
    await flush;
    await Future<void>.delayed(Duration.zero);
    expect(publications, 0);
  });

  test(
    'batch checks share a two-request queue and cancelling pending creates no samples',
    () async {
      final repository = _Repository();
      final container = ProviderContainer(
        overrides: [videoRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);
      await container.read(vodSourceHealthProvider.future);
      final notifier = container.read(vodSourceHealthProvider.notifier);
      final sources = List.generate(
        5,
        (i) => VodSource(
          id: 'source-$i',
          name: 'Source $i',
          baseUri: _source.baseUri,
          adapterType: _source.adapterType,
        ),
      );
      final batch = notifier.checkAll(sources);
      await Future<void>.delayed(Duration.zero);
      expect(repository.calls, 2);
      notifier.cancelPendingChecks();
      repository.pending.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await batch;
      expect(repository.calls, 2);
      expect(
        container.read(vodSourceHealthProvider).requireValue.checking,
        isEmpty,
      );
      expect(
        container
            .read(sourceHealthServiceProvider)
            .stateFor(sources.last, SourceCapability.list)
            .samples,
        isEmpty,
      );
    },
  );

  test(
    'provider disposal releases queued checks without starting them',
    () async {
      final repository = _Repository();
      final container = ProviderContainer(
        overrides: [videoRepositoryProvider.overrideWithValue(repository)],
      );
      await container.read(vodSourceHealthProvider.future);
      final notifier = container.read(vodSourceHealthProvider.notifier);
      final batch = notifier.checkAll([
        for (var i = 0; i < 5; i++)
          VodSource(
            id: 'queued-$i',
            name: 'Source $i',
            baseUri: _source.baseUri,
            adapterType: _source.adapterType,
          ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(repository.calls, 2);
      container.dispose();
      repository.pending.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await batch.timeout(const Duration(seconds: 1));
      expect(repository.calls, 2);
    },
  );

  test(
    'batch skips sources switched off before their request starts',
    () async {
      final repository = _Repository();
      final container = ProviderContainer(
        overrides: [videoRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);
      await container.read(vodSourceHealthProvider.future);
      final sources = [
        for (var i = 0; i < 5; i++)
          VodSource(
            id: 'source-$i',
            name: 'Source $i',
            baseUri: _source.baseUri,
            adapterType: _source.adapterType,
            enabled: i != 4,
          ),
      ];
      final enabledIds = sources
          .where((s) => s.enabled)
          .map((s) => s.id)
          .toSet();
      final batch = container
          .read(vodSourceHealthProvider.notifier)
          .checkAll(
            sources,
            canStart: (source) => enabledIds.contains(source.id),
          );
      await Future<void>.delayed(Duration.zero);
      expect(repository.calls, 2);
      enabledIds.remove('source-2');
      repository.pending.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await batch;
      expect(repository.calls, 3);
      expect(
        container.read(vodSourceHealthProvider).requireValue.results.keys,
        unorderedEquals(['source-0', 'source-1', 'source-3']),
      );
    },
  );

  for (final throwsOnWrite in [false, true]) {
    test(
      'health write failure retains new in-memory result and permits retry (throws=$throwsOnWrite)',
      () async {
        SharedPreferences.setMockInitialValues({
          'source_health_a':
              '{"ok":true,"latencyMs":120,"checkedAt":"2026-10-17T12:00:00"}',
        });
        final prefs = _FailingPreferences(
          await SharedPreferences.getInstance(),
          throwsOnWrite,
        );
        final repository = _Repository();
        repository.pending.complete(
          const VideoPage(items: [], page: 1, pageCount: 1),
        );
        final container = ProviderContainer(
          overrides: [
            videoRepositoryProvider.overrideWithValue(repository),
            vodSourceHealthPreferencesProvider.overrideWith(
              (ref) async => prefs,
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(vodSourceHealthProvider.future);
        final notifier = container.read(vodSourceHealthProvider.notifier);
        await notifier.check(_source);
        final failed = container.read(vodSourceHealthProvider).requireValue;
        expect(failed.checking, isEmpty);
        expect(failed.unsaved, true);
        expect(
          failed.results['a']!.checkedAt,
          isNot(DateTime(2026, 10, 17, 12)),
        );
        prefs.fail = false;
        await notifier.check(_source);
        expect(
          container
              .read(vodSourceHealthProvider)
              .requireValue
              .results['a']!
              .checkedAt,
          isNot(DateTime(2026, 10, 17, 12)),
        );
        expect(
          container.read(vodSourceHealthProvider).requireValue.checking,
          isEmpty,
        );
      },
    );
  }

  test(
    'historical health loads independently without probing or damaged neighbors',
    () async {
      SharedPreferences.setMockInitialValues({
        'source_health_a':
            '{"ok":true,"latencyMs":120,"checkedAt":"2026-10-17T12:00:00"}',
        'source_health_b': 'broken',
        'source_health_c': 42,
      });
      final repository = _Repository();
      final container = ProviderContainer(
        overrides: [videoRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);
      final state = await container.read(vodSourceHealthProvider.future);
      expect(state.results.keys, ['a']);
      expect(state.results['a']!.latencyMs, 120);
      expect(repository.calls, 0);
    },
  );

  test(
    'shared health deduplicates checks and releases in-flight state after failure',
    () async {
      final repository = _Repository();
      final container = ProviderContainer(
        overrides: [videoRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);
      await container.read(vodSourceHealthProvider.future);
      final notifier = container.read(vodSourceHealthProvider.notifier);
      final first = notifier.check(_source);
      final duplicate = notifier.check(_source);
      await Future<void>.delayed(Duration.zero);
      expect(repository.calls, 1);
      expect(container.read(vodSourceHealthProvider).requireValue.checking, {
        'a',
      });
      repository.pending.completeError(StateError('unreachable'));
      await Future.wait([first, duplicate]);
      final state = container.read(vodSourceHealthProvider).requireValue;
      expect(state.checking, isEmpty);
      expect(state.results['a']!.ok, isFalse);
      expect(state.results['a']!.message, 'unknown');
      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(
          prefs.getString(SourceHealthService.storageKey)!,
        )['schemaVersion'],
        1,
      );
      expect(prefs.getString('selected_vod_source_id'), isNull);
    },
  );
}

class _FailingPreferences implements SharedPreferences {
  _FailingPreferences(this.delegate, this.throwsOnWrite);
  final SharedPreferences delegate;
  final bool throwsOnWrite;
  bool fail = true;
  @override
  Set<String> getKeys() => delegate.getKeys();
  @override
  String? getString(String key) => delegate.getString(key);
  @override
  Future<bool> setString(String key, String value) async {
    if (fail && throwsOnWrite) throw StateError('disk unavailable');
    if (fail) return false;
    return delegate.setString(key, value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CompleteOnDispose extends StatefulWidget {
  const _CompleteOnDispose({required this.onDispose});
  final VoidCallback onDispose;
  @override
  State<_CompleteOnDispose> createState() => _CompleteOnDisposeState();
}

class _CompleteOnDisposeState extends State<_CompleteOnDispose> {
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }
}

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/home_vod_browse_repository.dart';
import 'package:jive/data/vod_source/vod_source_adapter.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/domain/vod_source_customization.dart';
import 'package:jive/features/home/controllers/home_source_recovery.dart';
import 'package:shared_preferences/shared_preferences.dart';

VodSource _source(String id, {bool search = true, bool enabled = true}) =>
    VodSource(
      id: id,
      name: id,
      baseUri: Uri.https('$id.example.test'),
      adapterType: 'test',
      search: search,
      enabled: enabled,
    );

VideoPage _page(String id, {int page = 1, bool empty = false, int count = 1}) =>
    VideoPage(
      items: empty ? [] : [Video(id: '$page', sourceId: id, title: '$id$page')],
      page: page,
      pageCount: count,
    );

class _Adapter implements VodSourceAdapter, CancellableVodSourceAdapter {
  final calls = <String>[];
  final stopped = <String>[];
  final responses = <String, Completer<VideoPage>>{};
  final directory = Completer<List<VideoCategory>>();

  @override
  String get adapterType => 'test';
  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) =>
      directory.future;
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) {
    final key = '${source.id}$page';
    calls.add(key);
    return (responses[key] = Completer<VideoPage>()).future;
  }

  @override
  Future<VideoPage> fetchPageCancellable(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
    required Future<void>? abortTrigger,
  }) {
    abortTrigger?.then((_) => stopped.add(source.id));
    return fetchPage(source, page: page);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Adapter adapter;
  late SourceHealthService health;
  late VideoRepositoryImpl repository;
  late HomeVodBrowseRepository browse;
  late List<VodSource> sources;
  HomeVodBrowseRepository cache() => HomeVodBrowseRepository(
    readRepository: () => repository,
    health: health,
    filterEnabled: () => true,
  );
  HomeSourceRecovery recovery({List<String> pins = const []}) =>
      HomeSourceRecovery(
        source: sources.first,
        browse: browse,
        registry: () => VodSourceRegistry(sources, {'test': adapter}),
        health: health,
        settings: VodSourceCustomizations(pinnedSourceIds: pins),
      );
  void setup() {
    SharedPreferences.setMockInitialValues({});
    sources = 'ABCDEFGH'.split('').map(_source).toList();
    adapter = _Adapter();
    health = SourceHealthService();
    repository = VideoRepositoryImpl(
      adapterResolver: (_) => adapter,
      healthService: health,
    );
    browse = cache();
    addTearDown(health.dispose);
    addTearDown(repository.dispose);
  }

  testWidgets(
    'only a full failed batch admits the next three and the first valid page wins',
    (tester) async {
      setup();
      final round = recovery();
      final result = round.run();
      await tester.pump();
      expect(adapter.calls, ['B1', 'C1', 'D1']);
      adapter.responses['B1']!.complete(_page('B', empty: true));
      adapter.responses['C1']!.complete(_page('wrong'));
      await tester.pump();
      expect(round.completed, 2);
      expect(adapter.calls, hasLength(3));
      adapter.responses['D1']!.completeError(const FormatException());
      await tester.pump();
      expect(adapter.calls, ['B1', 'C1', 'D1', 'E1', 'F1', 'G1']);
      adapter.responses['F1']!.complete(_page('F'));
      adapter.responses['E1']!.complete(_page('E'));
      await tester.pump();
      expect((await result)?.source.id, 'F');
      expect(adapter.stopped, contains('G'));
      expect(round.networkRequests, 6);
      expect(round.cacheHits, 0);
      expect(
        health
            .stateFor(sources[5], SourceCapability.list)
            .lastResult
            ?.automatic,
        true,
      );
      expect(
        health.stateFor(sources[6], SourceCapability.list).consecutiveFailures,
        0,
      );
      expect(adapter.calls, hasLength(6));
    },
  );
  testWidgets('3/3/1 timeouts exhaust all sources; previous batch cannot win', (
    tester,
  ) async {
    setup();
    final round = recovery();
    final result = round.run();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(adapter.calls, hasLength(6));
    adapter.responses['B1']!.complete(_page('B'));
    await tester.pump();
    expect(round.completed, 3);
    await tester.pump(const Duration(seconds: 3));
    expect(adapter.calls.last, 'H1');
    expect(round.batch, 3);
    await tester.pump(const Duration(seconds: 3));
    expect(await result, isNull);
    expect(round.completed, 7);
    expect(adapter.stopped, hasLength(7));
    final state = health.stateFor(sources[1], SourceCapability.list);
    expect(state.samples.single.reason, SourceFailureReason.timeout);
    expect(state.consecutiveFailures, 1);
  });

  testWidgets(
    'a deadline only penalizes an exclusively owned dispatched request',
    (tester) async {
      setup();
      sources = sources.take(4).toList();
      final categories = browse.categories(sources[1]);
      await tester.pump();
      final result = recovery().run();
      await tester.pump();
      final reader = repository.fetchPage(sources[2]);
      await tester.pump(const Duration(seconds: 3));
      expect(await result, isNull);
      expect(adapter.calls, ['C1', 'D1']);
      expect(adapter.stopped, ['D']);
      expect(
        health.stateFor(sources[1], SourceCapability.list).samples,
        isEmpty,
      );
      expect(
        health.stateFor(sources[2], SourceCapability.list).samples,
        isEmpty,
      );
      expect(
        health.stateFor(sources[3], SourceCapability.list).consecutiveFailures,
        1,
      );
      adapter.directory.complete([]);
      adapter.responses['C1']!.complete(_page('C'));
      await tester.pump();
      await categories;
      expect((await reader).items.single.sourceId, 'C');
      expect(adapter.calls, ['C1', 'D1']);
      expect(
        health
            .stateFor(sources[2], SourceCapability.list)
            .samples
            .single
            .outcome,
        SourceHealthOutcome.success,
      );
    },
  );
  testWidgets('cancel retains a shared reader and drops queued requests', (
    tester,
  ) async {
    setup();
    final categories = browse.categories(sources[1]);
    await tester.pump();
    final round = recovery();
    final result = round.run();
    await tester.pump();
    expect(adapter.calls, ['C1', 'D1']);
    final shared = browse.firstPage(sources[2]);
    await tester.pump();
    round.cancel();
    await tester.pump();
    expect(await result, isNull);
    adapter.directory.complete([]);
    adapter.responses['C1']!.complete(_page('C'));
    await tester.pump();
    await categories;
    expect((await shared).value.items.single.title, 'C1');
    expect(adapter.stopped, ['D']);
    expect(adapter.calls, ['C1', 'D1']);
    expect(round.networkRequests, 2);
  });
  testWidgets(
    'empty cache recheck and same source rescue persist the correct cursor',
    (tester) async {
      setup();
      final round = recovery();
      final result = round.run(start: HomeRecoveryStep.recheck);
      await tester.pump();
      expect(adapter.calls, ['A1']);
      adapter.responses['A1']!.complete(_page('A', empty: true, count: 3));
      await tester.pump();
      expect(adapter.calls, ['A1', 'A2']);
      adapter.responses['A2']!.complete(_page('A', page: 2, count: 3));
      await tester.pump();
      final winner = (await result)!;
      expect(winner.source.id, 'A');
      await browse.rememberPage(winner.source, winner.page);
      final reopened = await cache().firstPage(sources.first);
      expect(reopened.fromCache, isTrue);
      expect(reopened.value.page, 2);
      expect(reopened.value.hasMore, isTrue);
      expect(adapter.calls, ['A1', 'A2']);
    },
  );
  testWidgets(
    'eligible, pinned and healthy sources only; a fresh page avoids the network',
    (tester) async {
      setup();
      sources[1] = _source('B', enabled: false);
      sources[2] = _source('C', search: false);
      health.completeOperation(
        health.beginOperation(sources[3], SourceCapability.list),
        SourceHealthOutcome.failure,
        reason: SourceFailureReason.rateLimited,
      );
      health.completeOperation(
        health.beginOperation(sources[6], SourceCapability.list),
        SourceHealthOutcome.success,
      );
      await browse.rememberPage(sources[7], _page('H'));
      final round = recovery(pins: ['H', 'F']);
      final result = round.run();
      await tester.pump();
      expect(round.total, 4);
      expect((await result)?.source.id, 'H');
      expect(round.cacheHits, 1);
      expect(round.networkRequests, adapter.calls.length);
      expect(
        health.stateFor(sources[7], SourceCapability.list).samples,
        isEmpty,
      );
      expect(adapter.calls, isNot(contains('H1')));
      expect(adapter.calls, isNot(contains('E1')));
    },
  );
  testWidgets(
    'network change ends a pending batch without trying later sources',
    (tester) async {
      setup();
      final round = recovery();
      final result = round.run();
      await tester.pump();
      health.updateNetwork('mobile');
      await tester.pump();
      expect(round.cancelled, isTrue);
      expect(await result, isNull);
      expect(adapter.calls, hasLength(3));
    },
  );

  testWidgets(
    'cancelling the first subscriber leaves another queued probe alive',
    (tester) async {
      setup();
      sources = sources.take(2).toList();
      final directory = browse.categories(sources.last);
      await tester.pump();
      final first = recovery();
      final second = recovery();
      final cancelled = first.run();
      await tester.pump();
      final needed = second.run();
      await tester.pump();
      first.cancel();
      await tester.pump();
      expect(await cancelled, isNull);
      adapter.directory.complete([]);
      await tester.pump();
      await directory;
      expect(adapter.calls, ['B1']);
      expect(first.networkRequests, 0);
      expect(second.networkRequests, 1);
      adapter.responses['B1']!.complete(_page('B'));
      await tester.pump();
      expect((await needed)?.source.id, 'B');
    },
  );

  testWidgets(
    'losing eligibility while queued or between batches skips only that source',
    (tester) async {
      setup();
      final directory = browse.categories(sources[1]);
      await tester.pump();
      final round = recovery();
      final result = round.run();
      expect(round.run(), same(result));
      await tester.pump();
      sources[1] = _source('B', enabled: false);
      sources[4] = _source('E', enabled: false);
      sources.add(_source('I'));
      adapter.directory.complete([]);
      adapter.responses['C1']!.complete(_page('C', empty: true));
      await tester.pump();
      await directory;
      expect(round.completed, 2);
      await tester.pump(const Duration(seconds: 3));
      expect(round.total, 7);
      expect(round.completed, 4);
      adapter.responses['D1']!.complete(_page('D'));
      adapter.responses['F1']!.complete(_page('F'));
      await tester.pump();
      expect((await result)?.source.id, 'F');
      expect(adapter.calls, ['C1', 'D1', 'F1', 'G1']);
    },
  );

  testWidgets(
    'cancel while preparing ends the round even if no frame can render',
    (tester) async {
      setup();
      final round = recovery();
      final frame = Completer<void>();
      var ended = false;
      final result = round
          .run(beforeProbe: () => frame.future)
          .whenComplete(() => ended = true);
      await tester.pump();
      round.cancel();
      await tester.pump();
      expect(ended, isTrue);
      frame.complete();
      await tester.pump();
      expect(await result, isNull);
      expect(adapter.calls, isEmpty);
    },
  );
}

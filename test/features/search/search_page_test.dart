import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/recent_playback_source.dart';
import 'package:jive/data/vod_source/vod_source_preferences.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/features/search/search_launch_request.dart';
import 'package:jive/features/search/search_mode_preferences.dart';
import 'package:jive/features/search/search_page.dart';
import 'package:jive/features/search/search_sources_sheet.dart';
import 'package:jive/features/search/multi_source_search_controller.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/shared/video_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

final sources = [
  for (final id in ['a', 'b', 'c', 'd', 'e'])
    VodSource(
      id: id,
      name: '来源$id',
      baseUri: Uri.parse('https://$id.example.com'),
      adapterType: 'mac_cms_v10',
    ),
];

List<VodSource> moreSources(int count) => List.generate(count, (index) {
  final id = String.fromCharCode(97 + index);
  return VodSource(
    id: id,
    name: '来源$id',
    baseUri: Uri.parse('https://$id.example.com'),
    adapterType: 'mac_cms_v10',
  );
});

class Repository implements VideoRepository {
  Repository({
    this.includeSourceSpecificResults = false,
    this.seasonVariants = false,
    this.failingSources = const {},
    this.emptySources = const {},
    this.gates = const {},
    this.extraResults = 0,
  });

  final bool includeSourceSpecificResults;
  final bool seasonVariants;
  final Set<String> failingSources;
  final Set<String> emptySources;
  final Map<String, Future<void>> gates;
  final int extraResults;
  final List<String> queriedSources = [];
  int requests = 0, details = 0;
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    requests++;
    queriedSources.add(source.id);
    final gate = gates[source.id];
    if (gate != null) await gate;
    if (failingSources.contains(source.id)) throw StateError('timeout');
    if (emptySources.contains(source.id)) {
      return VideoPage(items: [], page: 1, pageCount: 1);
    }
    return VideoPage(
      items: [
        Video(
          id: 'v',
          sourceId: source.id,
          title: seasonVariants
              ? (source.id == 'a' ? '现在就出发第四季' : '现在就出发第4季')
              : '流浪地球',
          year: '2019',
          category: '电影',
        ),
        for (var index = 1; index <= extraResults; index++)
          Video(
            id: 'extra$index',
            sourceId: source.id,
            title: '影片$index',
            year: '2019',
            category: '电影',
          ),
        if (includeSourceSpecificResults)
          Video(
            id: 'exclusive',
            sourceId: source.id,
            title: '来源${source.id}独有影片',
          ),
      ],
      page: 1,
      pageCount: 1,
    );
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    details++;
    return Video(id: ref.sourceVideoId, sourceId: source.id, title: '流浪地球');
  }

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

Future<ProviderContainer> launch(
  WidgetTester tester,
  Repository repo, {
  bool review = false,
  bool submit = true,
  double scale = 1,
  List<VodSource>? availableSources,
}) async {
  final container = ProviderContainer(
    overrides: [
      vodSourceRegistryProvider.overrideWith(
        (ref) async =>
            VodSourceRegistry(availableSources ?? sources.take(2).toList(), {}),
      ),
      videoRepositoryProvider.overrideWithValue(repo),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const Scaffold(body: SearchPage()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (!submit) return container;
  container
      .read(searchLaunchRequestProvider.notifier)
      .launch(
        keyword: '流浪地球',
        sourceId: 'a',
        mode: review
            ? SearchLaunchMode.reviewCurrentSource
            : SearchLaunchMode.normal,
      );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  setUp(
    () =>
        SharedPreferences.setMockInitialValues({'selected_vod_source_id': 'a'}),
  );
  testWidgets('recent source leads requests and tabs on each new search', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'selected_vod_source_id': 'a',
      SearchModePreferences.key: 'source',
      RecentPlaybackSource.key: 'c',
    });
    final repository = Repository();
    final container = await launch(
      tester,
      repository,
      availableSources: sources,
      submit: false,
    );
    final field = find.byType(TextField);
    await tester.enterText(field, '第一部');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(repository.queriedSources, ['c', 'a', 'b', 'd', 'e']);
    final recent = find.widgetWithText(FilterChip, '来源c · 上次观看 有结果');
    final defaultTab = find.widgetWithText(FilterChip, '来源a 有结果');
    expect(
      tester.getTopLeft(recent).dx,
      lessThan(tester.getTopLeft(defaultTab).dx),
    );
    expect(tester.widget<FilterChip>(recent).selected, isTrue);
    expect(container.read(selectedVodSourceProvider).value?.id, 'a');

    await tester.tap(defaultTab);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(defaultTab).selected, isTrue);
    await tester.enterText(field, '另一部');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(recent).selected, isTrue);
    expect(repository.queriedSources.skip(5), ['c', 'a', 'b', 'd', 'e']);
  });

  testWidgets('recent source leads equivalent versions in the aggregate view', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'selected_vod_source_id': 'a',
      RecentPlaybackSource.key: 'b',
    });
    final repository = Repository();
    await launch(tester, repository);
    expect(repository.queriedSources, ['b', 'a']);
    await tester.tap(find.text('流浪地球').last);
    await tester.pumpAndSettle();
    final recent = find.byKey(const ValueKey('b:v'));
    final other = find.byKey(const ValueKey('a:v'));
    expect(tester.getTopLeft(recent).dy, lessThan(tester.getTopLeft(other).dy));
    expect(repository.requests, 2);
  });

  testWidgets('review entry still searches its explicitly requested source', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'selected_vod_source_id': 'a',
      RecentPlaybackSource.key: 'b',
    });
    final repository = Repository();
    await launch(tester, repository, review: true);
    expect(repository.queriedSources, ['a']);
    expect(find.textContaining('上次观看'), findsNothing);
  });

  testWidgets(
    'a newly available source restores idle search without querying',
    (tester) async {
      final repository = Repository();
      final catalog = [sources.first.withAccess(enabled: true, search: false)];
      final container = await launch(
        tester,
        repository,
        availableSources: catalog,
        submit: false,
      );
      expect(find.text('当前开启的来源均不支持搜索'), findsOneWidget);
      catalog.add(sources[1]);
      container.invalidate(vodSourceRegistryProvider);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(repository.requests, 0);
      await tester.enterText(find.byType(TextField), '流浪地球');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(repository.queriedSources, ['b']);
    },
  );

  testWidgets(
    'typing, IME composition and leaving the field issue no requests',
    (tester) async {
      final repository = Repository();
      await launch(
        tester,
        repository,
        availableSources: moreSources(12),
        submit: false,
      );
      final field = find.byType(TextField);
      await tester.showKeyboard(field);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'liu',
          selection: TextSelection.collapsed(offset: 3),
          composing: TextRange(start: 0, end: 3),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(repository.requests, 0);
      await tester.enterText(field, '  流  ');
      await tester.tap(find.text('按来源'));
      await tester.pumpAndSettle();
      expect(repository.requests, 0);
      expect(find.text('最近搜索'), findsNothing);

      await tester.tap(find.byTooltip('提交搜索'));
      await tester.pumpAndSettle();
      expect(repository.queriedSources, moreSources(12).map((s) => s.id));

      await tester.enterText(field, '新草稿');
      await tester.pump(const Duration(seconds: 2));
      expect(repository.requests, 12);
      expect(find.text('流浪地球'), findsNothing);
      expect(find.byKey(const ValueKey('search-history-流')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-history-新草稿')), findsNothing);
    },
  );

  testWidgets(
    'source search queries every source and keeps zero tabs in place',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      SharedPreferences.setMockInitialValues({
        'selected_vod_source_id': 'a',
        SearchModePreferences.key: 'source',
      });
      final repository = Repository(emptySources: {'g'});
      await launch(tester, repository, availableSources: moreSources(20));
      expect(repository.queriedSources, moreSources(20).map((s) => s.id));
      final tabs = find.byKey(const ValueKey('search-source-tabs'));
      final first = find.widgetWithText(FilterChip, '来源a 有结果');
      final second = find.widgetWithText(FilterChip, '来源b 有结果');
      expect(tester.getRect(second).left - tester.getRect(first).right, 6);
      final more = find.text('更多来源').hitTestable();
      final morePosition = tester.getTopLeft(more);
      final target = find.widgetWithText(FilterChip, '来源g 0 条');
      await tester.scrollUntilVisible(
        target,
        200,
        scrollable: find.descendant(
          of: tabs,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(more), morePosition);
      final position = tester.getTopLeft(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(target).selected, isTrue);
      expect(tester.getTopLeft(target), position);
      expect(find.text('该来源未找到结果'), findsOneWidget);
      expect(repository.requests, 20);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'both views share all results and source mode summarizes zero results',
    (tester) async {
      final repository = Repository(emptySources: {'a', 'b', 'c', 'd', 'e'});
      await launch(tester, repository, availableSources: sources);
      expect(repository.queriedSources, ['a', 'b', 'c', 'd', 'e']);
      await tester.tap(find.text('按来源'));
      await tester.pumpAndSettle();
      expect(repository.queriedSources, ['a', 'b', 'c', 'd', 'e']);
      expect(find.text('5 个来源均未找到结果'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, '来源a 0 条'), findsOneWidget);
    },
  );

  testWidgets(
    'a failed queued tab hides, selects its neighbor and can return',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'selected_vod_source_id': 'a',
        SearchModePreferences.key: 'source',
      });
      final gate = Completer<void>();
      final repository = Repository(
        gates: {'b': gate.future, 'c': gate.future},
        failingSources: {'d'},
      );
      await launch(tester, repository, availableSources: sources);
      expect(repository.queriedSources, ['a', 'b', 'c']);
      final queued = find.widgetWithText(FilterChip, '来源d 排队中');
      await tester.tap(queued);
      await tester.pump();
      expect(tester.widget<FilterChip>(queued).selected, isTrue);
      expect(find.text('等待搜索…'), findsOneWidget);
      expect(repository.queriedSources, ['a', 'b', 'c']);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilterChip, '来源d 失败'), findsNothing);
      final neighbor = find.widgetWithText(FilterChip, '来源e 有结果');
      expect(tester.widget<FilterChip>(neighbor).selected, isTrue);
      expect(repository.queriedSources, ['a', 'b', 'c', 'd', 'e']);

      repository.failingSources.clear();
      await tester.tap(find.text('更多来源'));
      await tester.pumpAndSettle();
      final retry = find.byKey(const ValueKey('retry-search-source-d'));
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      final restored = find.widgetWithText(FilterChip, '来源d 有结果');
      expect(
        tester.getTopLeft(restored).dx,
        lessThan(tester.getTopLeft(neighbor).dx),
      );
      expect(tester.widget<FilterChip>(neighbor).selected, isTrue);
      expect(repository.queriedSources.last, 'd');
    },
  );

  testWidgets('all failed sources offer retry without showing failed tabs', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'selected_vod_source_id': 'a',
      SearchModePreferences.key: 'source',
    });
    final repository = Repository(failingSources: {'a', 'b'});
    await launch(tester, repository);
    expect(find.byType(FilterChip), findsNothing);
    expect(find.text('本次搜索未完成'), findsOneWidget);
    repository.failingSources.clear();
    await tester.tap(find.text('重试失败来源'));
    await tester.pumpAndSettle();
    expect(find.byType(FilterChip), findsNWidgets(2));
    expect(repository.requests, 4);
  });

  testWidgets('removing an earlier failed tab anchors the scrolled toolbar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'selected_vod_source_id': 'a',
      SearchModePreferences.key: 'source',
    });
    final gate = Completer<void>();
    await launch(
      tester,
      Repository(gates: {'b': gate.future}, failingSources: {'b'}),
      availableSources: moreSources(12),
    );
    final tab = find.widgetWithText(FilterChip, '来源f 有结果');
    await tester.ensureVisible(tab);
    await tester.pumpAndSettle();
    await tester.tap(tab);
    await tester.pumpAndSettle();
    final left = tester.getTopLeft(tab).dx;

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilterChip, '来源b 失败'), findsNothing);
    expect(tester.getTopLeft(tab).dx, closeTo(left, .5));
    expect(tester.widget<FilterChip>(tab).selected, isTrue);
  });

  testWidgets('switching source tabs restores each results list scroll', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'selected_vod_source_id': 'a',
      SearchModePreferences.key: 'source',
    });
    final repository = Repository(extraResults: 30);
    await launch(tester, repository);
    final grid = find.byType(CustomScrollView);
    ScrollController scroll() =>
        tester.widget<CustomScrollView>(grid).controller!;

    scroll().jumpTo(240);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, '来源b 有结果'));
    await tester.pumpAndSettle();
    expect(scroll().offset, 0);
    scroll().jumpTo(120);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, '来源a 有结果'));
    await tester.pumpAndSettle();
    expect(scroll().offset, 240);
    await tester.tap(find.widgetWithText(FilterChip, '来源b 有结果'));
    await tester.pumpAndSettle();
    expect(scroll().offset, 120);
    expect(repository.requests, 2);
  });
  testWidgets(
    'multi-select waits for submit and combines source-view results',
    (tester) async {
      final repository = Repository();
      await launch(tester, repository, review: true, availableSources: sources);
      await tester.tap(find.text('更多来源'));
      await tester.pumpAndSettle();
      expect(find.text('请选择来源'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('search-source-b')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('select-search-source-c')));
      await tester.pumpAndSettle();
      expect(repository.requests, 1);
      expect(find.text('搜索所选来源（2）'), findsOneWidget);
      await tester.tap(find.text('本次已查'));
      await tester.pumpAndSettle();
      expect(find.text('来源b'), findsNothing);
      expect(find.text('搜索所选来源（2）'), findsOneWidget);
      await tester.tap(find.text('搜索所选来源（2）'));
      await tester.pumpAndSettle();
      expect(repository.queriedSources, ['a', 'b', 'c']);
      expect(find.textContaining('已找到 3 个来源'), findsOneWidget);
      expect(
        tester
            .widget<SegmentedButton<SearchViewMode>>(
              find.byType(SegmentedButton<SearchViewMode>),
            )
            .selected,
        {SearchViewMode.aggregated},
      );
    },
  );

  testWidgets(
    'bulk selection can clear and closing discards unsubmitted choices',
    (tester) async {
      final repository = Repository();
      await launch(tester, repository, review: true, availableSources: sources);
      await tester.tap(find.text('更多来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, '未搜索'));
      await tester.pumpAndSettle();
      final selectAll = find.byKey(const ValueKey('select-all-search-sources'));
      expect(tester.widget<CheckboxListTile>(selectAll).value, isFalse);
      await tester.tap(find.byKey(const ValueKey('select-search-source-b')));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(selectAll).value, isNull);
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(selectAll).value, isTrue);
      expect(find.text('搜索所选来源（4）'), findsOneWidget);
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(selectAll).value, isFalse);
      expect(find.text('请选择来源'), findsOneWidget);
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空选择'));
      await tester.pumpAndSettle();
      expect(find.text('请选择来源'), findsOneWidget);
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('更多来源'));
      await tester.pumpAndSettle();
      expect(find.text('请选择来源'), findsOneWidget);
      expect(repository.requests, 1);
    },
  );
  testWidgets(
    'large selected batch confirms once and cancellation keeps choices',
    (tester) async {
      final repository = Repository();
      await launch(
        tester,
        repository,
        review: true,
        availableSources: moreSources(9),
      );
      await tester.tap(find.text('更多来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索所选来源（8）'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(repository.requests, 1);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('搜索所选来源（8）'), findsOneWidget);
      await tester.tap(find.text('搜索所选来源（8）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      expect(repository.requests, 9);
      expect(find.textContaining('已找到 9 个来源'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    'new search invalidates selection awaiting traffic confirmation',
    (tester) async {
      final repository = Repository();
      final container = await launch(
        tester,
        repository,
        review: true,
        availableSources: moreSources(9),
      );
      await tester.tap(find.text('更多来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索所选来源（8）'));
      await tester.pumpAndSettle();
      container
          .read(searchLaunchRequestProvider.notifier)
          .launch(
            keyword: '新关键词',
            sourceId: 'a',
            mode: SearchLaunchMode.normal,
          );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final before = repository.requests;
      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      expect(repository.requests, before);
      expect(find.text('请选择来源'), findsOneWidget);
    },
  );

  testWidgets(
    'result scrolling collapses tools and upward scrolling restores',
    (tester) async {
      final repository = Repository(extraResults: 30);
      await launch(tester, repository);
      final list = find.byKey(const PageStorageKey('aggregated-search'));
      final scroll = tester.widget<ListView>(list).controller!;
      final requests = repository.requests;
      scroll.jumpTo(180);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-compact-header')), findsNothing);
      await tester.drag(list, const Offset(0, -25));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-compact-header')), findsNothing);
      await tester.drag(list, const Offset(0, -140));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('search-compact-header')),
        findsOneWidget,
      );
      expect(find.text('综合 · 31 部 · 2 源'), findsOneWidget);
      final cardSurface = find
          .descendant(
            of: find.byType(Card).first,
            matching: find.byType(Material),
          )
          .first;
      expect(
        tester.getTopLeft(find.text('综合 · 31 部 · 2 源')).dx,
        closeTo(tester.getTopLeft(cardSurface).dx, .1),
      );
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      expect(find.byType(SegmentedButton<SearchViewMode>), findsNothing);
      expect(repository.requests, requests);
      await tester.drag(list, const Offset(0, 60));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(8));
      expect(find.byKey(const ValueKey('search-compact-header')), findsNothing);
      expect(find.byType(SegmentedButton<SearchViewMode>), findsOneWidget);
      await tester.drag(list, const Offset(0, -140));
      await tester.pumpAndSettle();
      final offset = scroll.offset;
      await tester.tap(find.byTooltip('展开搜索工具栏'));
      await tester.pumpAndSettle();
      expect(scroll.offset, closeTo(offset, 1));
      expect(find.byKey(const ValueKey('search-compact-header')), findsNothing);
      expect(repository.requests, requests);
      await tester.drag(list, const Offset(0, -140));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('search-compact-header')),
        findsOneWidget,
      );
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-compact-header')), findsNothing);
    },
  );

  testWidgets('source view collapses and compact source menu stays usable', (
    tester,
  ) async {
    final repository = Repository(extraResults: 30);
    await launch(tester, repository, review: true);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(find.text('来源a · 31 条'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('来源a · 31 条')).dx,
      closeTo(tester.getTopLeft(find.byType(VideoCard).first).dx, .1),
    );
    final requests = repository.requests;
    await tester.tap(find.text('来源'));
    await tester.pumpAndSettle();
    expect(find.text('当前查看'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(repository.requests, requests);
    await tester.enterText(find.byType(TextField), '新关键词');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search-compact-header')), findsNothing);
    expect(find.byType(SegmentedButton<SearchViewMode>), findsOneWidget);
  });

  testWidgets(
    'compact toolbar fits narrow large text and keeps problem action',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await launch(
        tester,
        Repository(extraResults: 30, failingSources: {'b'}),
        scale: 1.6,
      );
      final list = find.byKey(const PageStorageKey('aggregated-search'));
      await tester.drag(list, const Offset(0, -200));
      await tester.pumpAndSettle();
      final compact = find.byKey(const ValueKey('search-compact-header'));
      expect(tester.getSize(compact).height, 44);
      expect(tester.takeException(), isNull);
      final summaryRight = tester.getTopRight(find.text('综合')).dx;
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('search-source-problems')))
            .dx,
        inInclusiveRange(summaryRight, summaryRight + 8),
      );
      await tester.tap(find.byKey(const ValueKey('search-source-problems')));
      await tester.pumpAndSettle();
      expect(find.text('来源b'), findsOneWidget);
      expect(find.text('来源a'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('select-search-source-b')));
      await tester.pumpAndSettle();
      expect(find.text('搜索所选来源（1）'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('清空'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-compact-header')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('short results do not collapse search tools', (tester) async {
    await launch(tester, Repository());
    await tester.drag(
      find.byKey(const PageStorageKey('aggregated-search')),
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search-compact-header')), findsNothing);
  });

  testWidgets('nearly short source results keep their scroll range', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 668);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await launch(tester, Repository(extraResults: 3), review: true);
    final view = find.byType(CustomScrollView);
    final scroll = tester.widget<CustomScrollView>(view).controller!;
    expect(scroll.position.maxScrollExtent, greaterThan(64));
    await tester.drag(view, const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search-compact-header')), findsNothing);
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    expect(scroll.offset, greaterThan(0));
  });

  testWidgets(
    'source filters distinguish loading, empty, deferred and unused',
    (tester) async {
      Set<String>? searched;
      var viewed = false;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SearchSourcesSheet(
                sources: sources,
                states: const {
                  'a': SourceSearchState(queried: true, loading: true),
                  'b': SourceSearchState(queried: true, error: 'timeout'),
                  'c': SourceSearchState(queried: true, hasMore: false),
                },
                deferred: const {'d'},
                activeSourceId: 'c',
                onSearchSelected: (ids) async {
                  searched = ids;
                  return true;
                },
                onViewResults: (_) => viewed = true,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('查询中'), findsOneWidget);
      expect(find.text('已查 · 未找到结果'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('search-source-c')));
      expect(viewed, isFalse);
      expect(searched, isNull);
      await tester.tap(find.text('失败与暂缓'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('来源a'), findsNothing);
      expect(find.text('来源b'), findsOneWidget);
      expect(find.text('来源d'), findsOneWidget);
      expect(find.textContaining('本次未自动查询'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('search-source-d')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(searched, isNull);
      expect(find.text('搜索所选来源（1）'), findsOneWidget);
      await tester.tap(find.text('本次已查'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('来源b'), findsOneWidget);
      expect(find.text('来源c'), findsOneWidget);
      expect(find.text('来源d'), findsNothing);
      expect(find.text('当前查看'), findsOneWidget);
      await tester.tap(find.text('全部'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('search-source-e')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.byKey(const ValueKey('search-source-e')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('搜索所选来源（2）'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(searched, {'d', 'e'});
    },
  );

  testWidgets('automatic source progress removes stale pending selections', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final states = ValueNotifier<Map<String, SourceSearchState>>({});
      addTearDown(states.dispose);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<Map<String, SourceSearchState>>(
                valueListenable: states,
                builder: (_, value, _) => SearchSourcesSheet(
                  sources: sources.take(2).toList(),
                  states: value,
                  deferred: const {},
                  activeSourceId: '',
                  onSearchSelected: (_) async => true,
                  onViewResults: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final checkbox = find.byKey(const ValueKey('select-search-source-b'));
      expect(tester.getSemantics(checkbox).label, '来源b');
      await tester.tap(checkbox);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('搜索所选来源（1）'), findsOneWidget);
      states.value = {
        'b': const SourceSearchState(queried: true, loading: true),
      };
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('请选择来源'), findsOneWidget);
      expect(tester.widget<Checkbox>(checkbox).onChanged, isNull);
      expect(tester.widget<Checkbox>(checkbox).value, isFalse);
      states.value = {
        'b': const SourceSearchState(queried: true, hasMore: false),
      };
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<Checkbox>(checkbox).onChanged, isNull);
      expect(tester.widget<Checkbox>(checkbox).value, isTrue);
      expect(find.text('已查 · 未找到结果'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'progress hides zero states and source panel shows current view',
    (tester) async {
      await launch(tester, Repository());
      expect(find.text('已查 2 个来源'), findsOneWidget);
      expect(find.textContaining('0 个查询中'), findsNothing);
      expect(find.textContaining('0 个搜索失败'), findsNothing);
      expect(
        find.byKey(const ValueKey('search-source-problems')),
        findsNothing,
      );
      expect(find.text('已展示 1 部影片'), findsOneWidget);
      final cardSurface = find
          .descendant(
            of: find.byType(Card).first,
            matching: find.byType(Material),
          )
          .first;
      final cardLeft = tester.getTopLeft(cardSurface).dx;
      expect(
        tester.getTopLeft(find.text('已查 2 个来源')).dx,
        closeTo(cardLeft, .1),
      );
      expect(
        tester.getTopLeft(find.text('已展示 1 部影片')).dx,
        closeTo(cardLeft, .1),
      );
      await tester.tap(find.text('搜索来源'));
      await tester.pumpAndSettle();
      expect(find.text('当前查看'), findsNothing);
      for (final id in ['a', 'b']) {
        final checkbox = tester.widget<Checkbox>(
          find.byKey(ValueKey('select-search-source-$id')),
        );
        expect(checkbox.value, isTrue);
        expect(checkbox.onChanged, isNull);
      }
      await tester.tap(find.byKey(const ValueKey('view-search-source-b')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('更多来源'));
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('search-source-b'));
      expect(tester.widget<ListTile>(row).selected, isFalse);
      final currentCheckbox = tester.widget<Checkbox>(
        find.byKey(const ValueKey('select-search-source-b')),
      );
      expect(currentCheckbox.value, isTrue);
      expect(currentCheckbox.onChanged, isNull);
      expect(
        tester
            .widget<Checkbox>(
              find.byKey(const ValueKey('select-search-source-a')),
            )
            .value,
        isTrue,
      );
      expect(find.text('请选择来源'), findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.text('当前查看')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'failure shortcut identifies source and retries without duplicates',
    (tester) async {
      final failing = <String>{'b'};
      final repository = Repository(failingSources: failing);
      await launch(tester, repository, availableSources: sources);
      final problems = find.byTooltip('1 个搜索失败，点击查看');
      expect(find.text('1 个搜索失败'), findsNothing);
      expect(
        tester.getTopLeft(problems).dx,
        inInclusiveRange(
          tester.getTopRight(find.text('已查 5 个来源')).dx,
          tester.getTopRight(find.text('已查 5 个来源')).dx + 8,
        ),
      );
      expect(
        tester.getCenter(problems).dy,
        closeTo(tester.getCenter(find.text('搜索来源')).dy, 1),
      );
      await tester.tap(problems);
      await tester.pumpAndSettle();
      expect(find.text('来源b'), findsOneWidget);
      expect(find.text('来源a'), findsNothing);
      expect(find.text('搜索失败'), findsOneWidget);
      failing.clear();
      await tester.tap(find.byKey(const ValueKey('search-source-b')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索所选来源（1）'));
      await tester.pumpAndSettle();
      expect(repository.queriedSources.where((id) => id == 'b').length, 2);
      expect(find.text('1 个搜索失败'), findsNothing);
      expect(
        find.byKey(const ValueKey('search-source-problems')),
        findsNothing,
      );
      expect(find.textContaining('已找到 5 个来源'), findsOneWidget);
    },
  );

  testWidgets(
    'bulk unsearched selection skips failed and completed review sources',
    (tester) async {
      final repository = Repository(failingSources: {'b'});
      await launch(tester, repository, review: true, availableSources: sources);
      await tester.tap(find.text('更多来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('select-search-source-b')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索所选来源（1）'));
      await tester.pumpAndSettle();
      expect(repository.queriedSources, ['a', 'b']);
      await tester.tap(find.text('搜索来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, '未搜索'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索所选来源（3）'));
      await tester.pumpAndSettle();
      expect(repository.queriedSources, ['a', 'b', 'c', 'd', 'e']);
    },
  );

  testWidgets(
    'equivalent seasons render one card and retain both original versions',
    (tester) async {
      final repository = Repository(seasonVariants: true);
      await launch(tester, repository);
      expect(find.textContaining('已展示 1 部影片'), findsOneWidget);
      expect(find.textContaining('已找到 2 个来源'), findsOneWidget);
      expect(find.text('现在就出发第四季'), findsOneWidget);
      expect(find.text('现在就出发第4季'), findsNothing);
      final requests = repository.requests;
      await tester.tap(find.text('现在就出发第四季'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('a:v')), findsOneWidget);
      expect(find.byKey(const ValueKey('b:v')), findsOneWidget);
      expect(find.textContaining('现在就出发第四季 ·'), findsOneWidget);
      expect(find.textContaining('现在就出发第4季 ·'), findsOneWidget);
      expect(repository.requests, requests);
      expect(repository.details, 0);
    },
  );
  testWidgets(
    'aggregated cards open version panel; mode switching issues zero requests',
    (tester) async {
      final repository = Repository();
      await launch(tester, repository);
      expect(find.textContaining('已找到 2 个来源'), findsOneWidget);
      expect(
        DefaultTextStyle.of(tester.element(find.text('综合'))).style.fontWeight,
        FontWeight.w700,
      );
      expect(
        DefaultTextStyle.of(tester.element(find.text('按来源'))).style.fontWeight,
        FontWeight.w400,
      );
      expect(
        find.descendant(
          of: find.byType(SegmentedButton<SearchViewMode>),
          matching: find.byIcon(Icons.check),
        ),
        findsNothing,
      );
      final requests = repository.requests;
      await tester.tap(find.text('按来源'));
      await tester.pumpAndSettle();
      expect(
        DefaultTextStyle.of(tester.element(find.text('综合'))).style.fontWeight,
        FontWeight.w400,
      );
      expect(
        DefaultTextStyle.of(tester.element(find.text('按来源'))).style.fontWeight,
        FontWeight.w700,
      );
      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();
      expect(repository.requests, requests);
      await tester.tap(find.text('流浪地球').last);
      await tester.pumpAndSettle();
      expect(find.text('选择来源 / 版本'), findsOneWidget);
      expect(find.textContaining('播放未验证'), findsNothing);
      expect(find.textContaining('最近搜索成功'), findsNothing);
      expect(repository.details, 0);
      expect(
        (await SharedPreferences.getInstance()).getString(
          SearchModePreferences.key,
        ),
        'aggregated',
      );
    },
  );
  testWidgets(
    'choosing a version closes the source panel before opening detail',
    (tester) async {
      await launch(tester, Repository());
      await tester.tap(find.text('流浪地球').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('b:v')));
      await tester.pumpAndSettle();
      expect(find.text('选择来源 / 版本', skipOffstage: false), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('综合'), findsOneWidget);
    },
  );
  testWidgets(
    'aggregate shows source names and source results can be inspected',
    (tester) async {
      final repository = Repository(includeSourceSpecificResults: true);
      await launch(tester, repository);
      expect(find.textContaining('来源a、来源b'), findsOneWidget);
      final requests = repository.requests;
      await tester.tap(find.text('搜索来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('view-search-source-b')));
      await tester.pumpAndSettle();
      expect(find.text('全部来源'), findsNothing);
      expect(find.text('来源b独有影片'), findsOneWidget);
      expect(find.text('来源a独有影片'), findsNothing);
      expect(
        tester
            .widget<SegmentedButton<SearchViewMode>>(
              find.byType(SegmentedButton<SearchViewMode>),
            )
            .selected,
        {SearchViewMode.source},
      );
      expect(find.widgetWithText(FilterChip, '来源b 有结果'), findsOneWidget);
      expect(repository.requests, requests);
      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已找到 2 个来源'), findsOneWidget);
      expect(repository.requests, requests);
    },
  );

  testWidgets('last queued source is accessible in either result view', (
    tester,
  ) async {
    final repository = Repository();
    await launch(tester, repository, availableSources: moreSources(12));
    expect(find.textContaining('已找到 12 个来源'), findsOneWidget);
    expect(repository.requests, 12);
    await tester.tap(find.text('按来源'));
    await tester.pumpAndSettle();
    final tab = find.widgetWithText(FilterChip, '来源l 有结果');
    await tester.ensureVisible(tab);
    await tester.tap(tab);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(tab).selected, isTrue);
    expect(repository.requests, 12);
  });

  testWidgets(
    'review forces source view without overwriting normal preference',
    (tester) async {
      final repository = Repository();
      await launch(tester, repository, review: true);
      expect(repository.requests, 1);
      expect(find.textContaining('当前仅展示'), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString(
          SearchModePreferences.key,
        ),
        isNull,
      );
    },
  );
  testWidgets('narrow large-text aggregate and panel fit viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await launch(tester, Repository(), scale: 1.6);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('流浪地球').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('搜索来源'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('view-search-source-b')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/app/app.dart';
import 'package:jive/data/catalog/tmdb_catalog_repository.dart';
import 'package:jive/data/recommendation/recommendation_client.dart';
import 'package:jive/data/recommendation/recommendation_repository.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_preferences.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/library.dart';
import 'package:jive/domain/recommendation.dart';
import 'package:jive/domain/tmdb_catalog.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/video_feed.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/domain/watch_record.dart';
import 'package:jive/features/home/home_page.dart';
import 'package:jive/features/home/widgets/home_back_to_top_button.dart';
import 'package:jive/features/splash/splash_page.dart';
import 'package:jive/shared/video_card.dart';
import 'package:jive/shared/video_grid.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/navigation_frames.dart';

final _testSource = VodSource(
  id: 'legacy',
  name: '测试源',
  baseUri: Uri.parse('https://test.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
);

final _secondTestSource = VodSource(
  id: 'legacy-2',
  name: '测试源 2',
  baseUri: Uri.parse('https://test-2.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
);

class _FakeRepository implements VideoRepository, VideoFeedRepository {
  @override
  Set<VideoFeed> supportedFeeds(VodSource source) => const {
    VideoFeed.updated,
    VideoFeed.popular,
  };

  @override
  Future<VideoPage> fetchFeedPage(
    VodSource source, {
    required VideoFeed feed,
    int page = 1,
    int? categoryId,
  }) => fetchPage(source, page: page, categoryId: categoryId);

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => VideoPage(
    items: List.generate(
      20,
      (i) => Video(id: '$i', title: '影片$i', typeId: 1, category: '电影片'),
    ),
    page: page,
    pageCount: 99,
  );
  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => const [
    VideoCategory(id: 1, name: '电影片'),
  ];
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => const Video(id: '1', title: 't', typeId: 1, category: 'c');
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

class _EmptyRepository extends _FakeRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => const VideoPage(items: [], page: 1, pageCount: 1);
}

class _SlowCuratedSearchRepository extends _FakeRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    if (keyword != null) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return super.fetchPage(
      source,
      page: page,
      categoryId: categoryId,
      keyword: keyword,
    );
  }
}

class _ControlledRecommendationSearchRepository extends _FakeRepository {
  final _searchResult = Completer<VideoPage>();

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) {
    if (keyword != null) return _searchResult.future;
    return super.fetchPage(
      source,
      page: page,
      categoryId: categoryId,
      keyword: keyword,
    );
  }

  void completeSearch() {
    _searchResult.complete(
      const VideoPage(
        items: [Video(id: '0', title: '影片0', typeId: 1, category: '电影片')],
        page: 1,
        pageCount: 1,
      ),
    );
  }
}

class _StreamingRecommendationClient
    implements RecommendationClient, StreamingRecommendationClient {
  _StreamingRecommendationClient() {
    _controller = StreamController<RecommendationStreamEvent>(
      onListen: _listened.complete,
    );
  }

  final _listened = Completer<void>();
  late final StreamController<RecommendationStreamEvent> _controller;

  Future<void> waitUntilListened() => _listened.future;
  void add(RecommendationStreamEvent event) => _controller.add(event);
  Future<void> close() =>
      _controller.isClosed ? Future.value() : _controller.close();

  @override
  RecommendationStreamRequest recommendStream({
    required List<WatchRecord> history,
    required List<FavoriteRecord> library,
  }) => RecommendationStreamRequest(
    events: _controller.stream,
    cancel: () async {},
  );

  @override
  RecommendationStreamRequest nextPageStream(String cursor) =>
      throw UnimplementedError();

  @override
  Future<RecommendationBatch> recommend({
    required List<WatchRecord> history,
    required List<FavoriteRecord> library,
  }) => throw UnimplementedError();
}

class _FakeTmdbCatalogRepository implements TmdbCatalogRepository {
  @override
  Future<TmdbCatalogSnapshot> fetchFeed(
    VideoFeed feed, {
    bool forceRefresh = false,
  }) async {
    final items = {
      for (var index = 0; index < 20; index++)
        'tmdb:movie:$index': TmdbCatalogItem(
          tmdbId: index + 1,
          mediaType: TmdbMediaType.movie,
          category: 'movie',
          localizedTitle: '影片$index',
          originalTitle: '影片$index',
          rating: 8,
        ),
    };
    return TmdbCatalogSnapshot(
      feed: feed,
      revision: 'test',
      supportedScopes: const {
        TmdbCatalogScope.all,
        TmdbCatalogScope.movie,
        TmdbCatalogScope.animation,
      },
      groups: {
        TmdbCatalogScope.all: items.keys.toList(),
        TmdbCatalogScope.movie: items.keys.toList(),
        TmdbCatalogScope.animation: items.keys.toList(),
      },
      items: items,
    );
  }
}

class _ManyCategoryRepository extends _FakeRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return super.fetchPage(
      source,
      page: page,
      categoryId: categoryId,
      keyword: keyword,
    );
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async =>
      List.generate(
        12,
        (index) => VideoCategory(id: index + 1, name: '分类$index'),
      );
}

class _ManyNestedCategoryRepository extends _ManyCategoryRepository {
  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [
    const VideoCategory(id: 100, name: '电影'),
    ...List.generate(
      12,
      (index) => VideoCategory(id: index + 1, name: '子分类$index', parentId: 100),
    ),
  ];
}

Future<void> _pumpHome(
  WidgetTester tester, {
  VideoRepository? repository,
}) async {
  final container = ProviderContainer(
    overrides: [
      videoRepositoryProvider.overrideWithValue(
        repository ?? _FakeRepository(),
      ),
      tmdbCatalogRepositoryProvider.overrideWithValue(
        _FakeTmdbCatalogRepository(),
      ),
      vodSourceRegistryProvider.overrideWith(
        (ref) async => VodSourceRegistry([_testSource], {}),
      ),
    ],
  );
  await container.read(vodSourceRegistryProvider.future);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const JiveApp()),
  );
  await tester.pump();
  await tester.pump(splashMinHold);
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _pumpBareEmptyHome(WidgetTester tester) async {
  final container = ProviderContainer(
    overrides: [
      videoRepositoryProvider.overrideWithValue(_EmptyRepository()),
      tmdbCatalogRepositoryProvider.overrideWithValue(
        _FakeTmdbCatalogRepository(),
      ),
      vodSourceRegistryProvider.overrideWith(
        (ref) async => VodSourceRegistry([_testSource], {}),
      ),
    ],
  );
  await container.read(vodSourceRegistryProvider.future);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: HomePage())),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

ScrollableState _homeScrollState(WidgetTester tester) => tester
    .stateList<ScrollableState>(
      find.descendant(
        of: find.byType(HomePage),
        matching: find.byType(Scrollable),
      ),
    )
    .firstWhere((state) => state.position.axis == Axis.vertical);

ScrollableState _rootTabScrollState(WidgetTester tester) => tester
    .stateList<ScrollableState>(
      find.descendant(
        of: find.byKey(
          const PageStorageKey<String>('home-root-category-tabs-legacy'),
        ),
        matching: find.byType(Scrollable),
      ),
    )
    .firstWhere((state) => state.position.axis == Axis.horizontal);

/// 「全部频道」页面的滚动容器内，先把目标滚进可视区再点。
Future<void> _scrollPanelUntilVisible(WidgetTester tester, Finder target) {
  final scrollView = find.descendant(
    of: find.byKey(const ValueKey('category-channels-page')),
    matching: find.byType(SingleChildScrollView),
  );
  return tester.scrollUntilVisible(
    target,
    120,
    scrollable: find
        .descendant(of: scrollView, matching: find.byType(Scrollable))
        .first,
  );
}

/// 点分类栏右侧按钮打开「全部频道」页面，并等路由动画完成。
Future<void> _openChannelsPage(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('home-category-expand-button')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// 点 X 关闭「全部频道」页面。页面盖住时首页 offstage（finder 默认跳过），
/// tab 行的断言必须在关闭页面之后进行。
Future<void> _closeChannelsPage(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('category-channels-close')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _toggleFilterSidebar(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('home-filter-button')));
  await pumpNavigationFrames(tester);
}

Future<void> _selectHomeFeed(WidgetTester tester, String label) async {
  if (find.byKey(const ValueKey('home-filter-sidebar')).evaluate().isEmpty) {
    await _toggleFilterSidebar(tester);
  }
  await tester.tap(await _revealHomeFeed(tester, label));
  await pumpNavigationFrames(tester);
}

Future<Finder> _revealHomeFeed(WidgetTester tester, String label) async {
  final sidebar = find.byKey(const ValueKey('home-filter-sidebar'));
  final tile = find.descendant(
    of: sidebar,
    matching: find.widgetWithText(ListTile, label),
  );
  final scrollable = find.descendant(
    of: sidebar,
    matching: find.byType(Scrollable),
  );
  if (tile.evaluate().isEmpty) {
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pump();
  }
  await tester.scrollUntilVisible(tile, 48, scrollable: scrollable);
  await pumpNavigationFrames(tester);
  return tile;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'filter sidebar switches filters and restores the library selection',
    (tester) async {
      await _pumpHome(tester, repository: _ManyNestedCategoryRepository());
      final findButton = find.byKey(const ValueKey('home-filter-button'));
      final movie = find.widgetWithText(ChoiceChip, '电影');
      final leaf = find.widgetWithText(ChoiceChip, '子分类1');
      expect(findButton.hitTestable(), findsOneWidget);
      expect(find.text('综合').hitTestable(), findsOneWidget);
      expect(leaf, findsNothing);

      await tester.tap(movie);
      await pumpNavigationFrames(tester);
      await tester.tap(leaf);
      await pumpNavigationFrames(tester);
      expect(tester.widget<ChoiceChip>(leaf).selected, isTrue);

      await _selectHomeFeed(tester, '热门');
      expect(find.byKey(const ValueKey('home-filter-sidebar')), findsOneWidget);
      final hot = find.widgetWithText(ListTile, '热门');
      expect(tester.widget<ListTile>(hot).selected, isTrue);
      await tester.tap(hot);
      await pumpNavigationFrames(tester);
      expect(hot.hitTestable(), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, '动漫'));
      await pumpNavigationFrames(tester);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '动漫'))
            .selected,
        isTrue,
      );

      await _selectHomeFeed(tester, '新片');
      expect(leaf, findsNothing);

      await _selectHomeFeed(tester, '综合');
      expect(movie.hitTestable(), findsOneWidget);
      expect(leaf.hitTestable(), findsOneWidget);
      expect(tester.widget<ChoiceChip>(leaf).selected, isTrue);
    },
  );

  testWidgets('home grid extends behind the floating nav bar', (tester) async {
    await _pumpHome(tester);

    final grid = tester.getRect(find.byType(VideoGrid));
    final scaffold = tester.getRect(find.byType(Scaffold).first);
    // ignore: avoid_print
    print('grid: $grid scaffold: $scaffold');
    expect(grid.bottom, scaffold.bottom);
  });

  testWidgets('back-to-top button stays above the bottom navigation', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    await _pumpHome(tester);

    final button = tester.getRect(find.byType(HomeBackToTopButton));
    final navigation = tester.getRect(
      find.byKey(const ValueKey('floating-nav-bar')),
    );

    expect(button.bottom, lessThanOrEqualTo(navigation.top - 16));
  });

  testWidgets(
    'recommendation stream shows matching progress before the first VOD match',
    (tester) async {
      final streamClient = _StreamingRecommendationClient();
      addTearDown(streamClient.close);
      final videoRepository = _ControlledRecommendationSearchRepository();
      final container = ProviderContainer(
        overrides: [
          videoRepositoryProvider.overrideWithValue(videoRepository),
          tmdbCatalogRepositoryProvider.overrideWithValue(
            _FakeTmdbCatalogRepository(),
          ),
          recommendationRepositoryProvider.overrideWithValue(
            RecommendationRepository(
              client: streamClient,
              preferences: await SharedPreferences.getInstance(),
            ),
          ),
          vodSourceRegistryProvider.overrideWith(
            (ref) async => VodSourceRegistry([_testSource], {}),
          ),
        ],
      );
      await container.read(vodSourceRegistryProvider.future);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: ThemeData(splashFactory: NoSplash.splashFactory),
            home: const Scaffold(body: HomePage()),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await _selectHomeFeed(tester, '推荐');
      final titleBar = find.byKey(const ValueKey('home-intro-header'));
      final source = find.byKey(const ValueKey('source-indicator-button'));
      expect(
        tester.getRect(titleBar).right - tester.getRect(source).right,
        closeTo(8, 0.01),
      );
      expect(
        find.descendant(of: titleBar, matching: find.text('推荐')),
        findsNothing,
      );
      final title = find.descendant(
        of: find.byKey(const ValueKey('home-category-header')),
        matching: find.text('推荐'),
      );
      expect(title, findsOneWidget);
      await _toggleFilterSidebar(tester);
      final toggle = find.byKey(const ValueKey('home-filter-button'));
      expect(find.descendant(of: toggle, matching: title), findsOneWidget);
      expect(find.byTooltip('展开栏目筛选'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byKey(const ValueKey('home-filter-divider')), findsNothing);
      await tester.pump();
      await streamClient.waitUntilListened();
      streamClient.add(
        const RecommendationStreamStart(
          requestId: 'request',
          clientRequestId: 'client-request',
          mode: RecommendationMode.personalized,
          source: RecommendationSource.llm,
        ),
      );
      streamClient.add(
        const RecommendationStreamItem(
          index: 1,
          item: RecommendationCandidate(
            title: '影片0',
            mediaType: TmdbMediaType.movie,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 10));

      expect(
        find.byKey(const ValueKey('recommendation-matching-progress')),
        findsOneWidget,
      );
      expect(find.text('当前来源暂未找到可播放的推荐内容'), findsNothing);

      videoRepository.completeSearch();
      streamClient.add(
        RecommendationStreamDone(
          RecommendationBatch(
            requestId: 'request',
            clientRequestId: 'client-request',
            items: const [
              RecommendationCandidate(
                title: '影片0',
                mediaType: TmdbMediaType.movie,
              ),
            ],
            generatedAt: DateTime.now(),
          ),
        ),
      );
      await streamClient.close();
      await pumpNavigationFrames(tester);
    },
  );

  testWidgets('home aligns the source arrow with the channels icon', (
    tester,
  ) async {
    await _pumpHome(tester);

    expect(
      tester.getSize(find.byKey(const ValueKey('home-intro-header'))).height,
      56,
    );
    expect(find.text('Jive'), findsOneWidget);
    expect(find.text('今晚，看点好内容'), findsNothing);
    expect(
      find.byKey(const ValueKey('source-indicator-button')),
      findsOneWidget,
    );
    final expandButton = find.byKey(
      const ValueKey('home-category-expand-button'),
    );
    final channelsIcon = find.descendant(
      of: expandButton,
      matching: find.byIcon(Icons.grid_view_rounded),
    );
    expect(find.byTooltip('全部频道'), findsOneWidget);
    final sourceArrow = find.descendant(
      of: find.byKey(const ValueKey('source-indicator-button')),
      matching: find.text('▾'),
    );
    expect(
      tester.getRect(sourceArrow).right,
      closeTo(tester.getRect(channelsIcon).right, 0.01),
    );
    expect(
      find.byKey(const ValueKey('home-category-panel-expand-button')),
      findsNothing,
    );
  });

  testWidgets(
    'sidebar lists the available feeds and highlights the current one',
    (tester) async {
      await _pumpHome(tester);
      final labelInHeader = find.descendant(
        of: find.byKey(const ValueKey('home-category-header')),
        matching: find.text('综合'),
      );
      expect(labelInHeader, findsOneWidget);
      await _toggleFilterSidebar(tester);
      expect(labelInHeader, findsOneWidget);
      expect(find.byTooltip('收起栏目筛选'), findsOneWidget);
      for (final label in ['综合', '豆瓣热门', '推荐', '新片', '热门', '高分']) {
        final tile = tester.widget<ListTile>(
          await _revealHomeFeed(tester, label),
        );
        expect(tile.selected, label == '综合');
      }
      await _toggleFilterSidebar(tester);
      expect(labelInHeader, findsOneWidget);
    },
  );

  testWidgets('filter and channels stay reachable while filters scroll', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(280, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await _pumpHome(tester, repository: _ManyCategoryRepository());

    final findButton = find.byKey(const ValueKey('home-filter-button'));
    final channels = find.byKey(const ValueKey('home-category-expand-button'));
    final divider = find.byKey(const ValueKey('home-filter-divider'));
    final filters = find.byKey(
      const PageStorageKey<String>('home-root-category-tabs-legacy'),
    );
    final findOrigin = tester.getTopLeft(findButton);
    final dividerOrigin = tester.getTopLeft(divider);
    final channelsOrigin = tester.getTopLeft(channels);
    final position = _rootTabScrollState(tester).position;
    await tester.drag(filters, const Offset(-150, 0));
    await pumpNavigationFrames(tester);
    expect(position.pixels, greaterThan(0));
    expect(tester.getTopLeft(findButton), findOrigin);
    expect(tester.getTopLeft(divider), dividerOrigin);
    expect(tester.getTopLeft(channels), channelsOrigin);
    expect(findButton.hitTestable(), findsOneWidget);
    expect(channels.hitTestable(), findsOneWidget);
  });

  testWidgets('curated scope survives feed and VOD source switches', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        videoRepositoryProvider.overrideWithValue(_FakeRepository()),
        tmdbCatalogRepositoryProvider.overrideWithValue(
          _FakeTmdbCatalogRepository(),
        ),
        vodSourceRegistryProvider.overrideWith(
          (ref) async =>
              VodSourceRegistry([_testSource, _secondTestSource], {}),
        ),
      ],
    );
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: HomePage())),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    Future<void> selectOption(Type type, String label) async {
      await tester.tap(find.widgetWithText(type, label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    bool isSelected(String label) => tester
        .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label))
        .selected;

    await _selectHomeFeed(tester, '新片');
    await selectOption(ChoiceChip, '动漫');
    await _selectHomeFeed(tester, '热门');
    expect(isSelected('动漫'), isTrue);

    await _selectHomeFeed(tester, '综合');
    await _selectHomeFeed(tester, '高分');
    expect(isSelected('动漫'), isTrue);

    await container
        .read(selectedVodSourceProvider.notifier)
        .select(_secondTestSource);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-category-header')),
        matching: find.text('高分'),
      ),
      findsOneWidget,
    );
    expect(isSelected('动漫'), isTrue);
  });

  testWidgets('home category header stays aligned and pins with the grid', (
    tester,
  ) async {
    await _pumpHome(tester);
    final header = find.byKey(const ValueKey('home-category-header'));
    final categoryChip = find.widgetWithText(ChoiceChip, '全部');
    final firstCard = find.byType(VideoCard).first;
    expect(tester.getSize(header).height, 49);
    expect(
      tester.getTopLeft(firstCard).dy - tester.getBottomLeft(header).dy,
      closeTo(8, 0.01),
    );
    final scrollState = _homeScrollState(tester);
    final initialGap =
        tester.getTopLeft(firstCard).dy - tester.getBottomLeft(categoryChip).dy;

    scrollState.position.jumpTo(40);
    await tester.pump();
    final scrollingGap =
        tester.getTopLeft(firstCard).dy - tester.getBottomLeft(categoryChip).dy;
    expect(scrollingGap, closeTo(initialGap, 0.01));

    scrollState.position.jumpTo(170);
    await tester.pump();
    final pinnedTop = tester.getTopLeft(header).dy;
    scrollState.position.jumpTo(300);
    await tester.pump();
    expect(tester.getTopLeft(header).dy, closeTo(pinnedTop, 0.01));
  });

  testWidgets('switching a home category resets the grid to the top', (
    tester,
  ) async {
    await _pumpHome(tester);
    final scrollState = _homeScrollState(tester);
    scrollState.position.jumpTo(900);
    await tester.pump();
    expect(scrollState.position.pixels, closeTo(900, 0.01));

    await tester.tap(find.widgetWithText(ChoiceChip, '电影片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(_homeScrollState(tester).position.pixels, 0);
  });

  testWidgets('switching feeds restores their independent scroll positions', (
    tester,
  ) async {
    await _pumpHome(tester);
    var scrollState = _homeScrollState(tester);
    scrollState.position.jumpTo(900);
    await tester.pump();

    await _toggleFilterSidebar(tester);
    final libraryOffset = scrollState.position.pixels;
    expect(libraryOffset, greaterThan(0));

    await _selectHomeFeed(tester, '新片');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    scrollState = _homeScrollState(tester);
    expect(scrollState.position.pixels, 0);
    final latestOffset = scrollState.position.maxScrollExtent.clamp(0.0, 300.0);
    scrollState.position.jumpTo(latestOffset);
    await tester.pump();

    await _selectHomeFeed(tester, '综合');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      _homeScrollState(tester).position.pixels,
      closeTo(libraryOffset, 0.01),
    );

    await _selectHomeFeed(tester, '新片');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      _homeScrollState(tester).position.pixels,
      closeTo(latestOffset, 0.01),
    );
  });

  testWidgets('user scroll during feed loading is not reset on completion', (
    tester,
  ) async {
    await _pumpHome(tester, repository: _SlowCuratedSearchRepository());

    await _selectHomeFeed(tester, '新片');
    final loadingScroll = _homeScrollState(tester);
    await tester.drag(
      find.byWidget(loadingScroll.widget),
      const Offset(0, -120),
    );
    await tester.pump();
    final userOffset = loadingScroll.position.pixels;
    expect(userOffset, greaterThan(0));

    await tester.pump(const Duration(seconds: 3));
    await pumpNavigationFrames(tester);

    expect(_homeScrollState(tester).position.pixels, closeTo(userOffset, 0.01));
  });

  testWidgets('home category header grows with accessibility text scaling', (
    tester,
  ) async {
    tester.binding.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(
      tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
    );
    await _pumpBareEmptyHome(tester);

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byKey(const ValueKey('home-category-header'))).height,
      greaterThan(57),
    );
  });

  testWidgets('selecting a far-right category keeps the tab strip position', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await _pumpHome(tester, repository: _ManyCategoryRepository());

    final beforeState = _rootTabScrollState(tester);
    beforeState.position.jumpTo(beforeState.position.maxScrollExtent);
    await tester.pump();
    final offset = beforeState.position.pixels;
    expect(offset, greaterThan(0));

    await tester.tap(find.widgetWithText(ChoiceChip, '分类11'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(_rootTabScrollState(tester).position.pixels, closeTo(offset, 0.01));
  });

  testWidgets('nested categories are selected from an inline horizontal row', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await _pumpHome(tester, repository: _ManyNestedCategoryRepository());

    await tester.tap(find.widgetWithText(ChoiceChip, '电影'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(BottomSheet), findsNothing);
    final firstChild = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, '子分类0'),
    );
    expect(firstChild.selected, isTrue);
    expect(
      DefaultTextStyle.of(tester.element(find.text('电影'))).style.fontSize,
      16,
    );
    expect(
      DefaultTextStyle.of(tester.element(find.text('子分类0'))).style.fontSize,
      14,
    );
    final childTabs = find.byKey(
      const PageStorageKey<String>('home-child-category-tabs-legacy-100'),
    );
    expect(childTabs, findsOneWidget);
    final scrollable = find.descendant(
      of: childTabs,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    final target = find.widgetWithText(ChoiceChip, '子分类11');
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(childTabs, findsOneWidget);
    expect(tester.widget<ChoiceChip>(target).selected, isTrue);
    expect(target.hitTestable(), findsOneWidget);
  });

  testWidgets('vertical browsing collapses and restores the child filters', (
    tester,
  ) async {
    await _pumpHome(tester, repository: _ManyNestedCategoryRepository());
    final root = find.widgetWithText(ChoiceChip, '电影');
    final leaf = find.widgetWithText(ChoiceChip, '子分类0');
    final path = find.widgetWithText(ChoiceChip, '电影-子分类0');
    await tester.tap(root);
    await pumpNavigationFrames(tester);
    expect(leaf, findsOneWidget);

    Finder grid() => find.byWidget(_homeScrollState(tester).widget);
    await tester.drag(grid(), const Offset(0, -320));
    await pumpNavigationFrames(tester);
    expect(leaf, findsNothing);
    expect(path.hitTestable(), findsOneWidget);
    expect(tester.widget<ChoiceChip>(path).selected, isTrue);
    expect(
      find.byKey(const ValueKey('home-filter-button')).hitTestable(),
      findsOneWidget,
    );

    await tester.drag(grid(), const Offset(0, 160));
    await pumpNavigationFrames(tester);
    expect(tester.widget<ChoiceChip>(leaf).selected, isTrue);
    expect(path, findsNothing);
    expect(root.hitTestable(), findsOneWidget);

    await tester.tap(root);
    await pumpNavigationFrames(tester);
    await tester.drag(grid(), const Offset(0, -240));
    await pumpNavigationFrames(tester);
    await tester.drag(grid(), const Offset(0, 120));
    await pumpNavigationFrames(tester);
    expect(leaf, findsNothing);
  });

  testWidgets('inline filters resize the grid below the full-width header', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await _pumpHome(tester);
    final header = find.byKey(const ValueKey('home-category-header'));
    final sidebar = find.byKey(const ValueKey('home-filter-sidebar'));
    final card = find.byType(VideoCard).first;
    final originalWidth = tester.getSize(card).width;
    final originalHeader = tester.getRect(header);

    await _toggleFilterSidebar(tester);

    expect(tester.getRect(header), originalHeader);
    expect(
      tester.getTopLeft(sidebar).dy,
      greaterThanOrEqualTo(originalHeader.bottom),
    );
    expect(tester.getSize(sidebar).width, 56);
    expect(tester.widget<Material>(sidebar).shape, isNull);
    expect(find.byIcon(Icons.keyboard_arrow_up_rounded), findsOneWidget);
    expect(tester.getRect(sidebar).right, lessThan(tester.getRect(card).left));
    expect(tester.getSize(card).width, lessThan(originalWidth));
    expect(card.hitTestable(), findsOneWidget);

    await _toggleFilterSidebar(tester);
    expect(sidebar, findsNothing);
    expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsOneWidget);
    expect(tester.getSize(card).width, originalWidth);
  });

  testWidgets(
    'a narrow phone shows one readable film column with filters open',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(280, 650);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await _pumpHome(tester);

      final cards = find.byType(VideoCard);
      expect(
        tester.getTopLeft(cards.at(1)).dx,
        greaterThan(tester.getTopLeft(cards.first).dx),
      );
      await _toggleFilterSidebar(tester);
      expect(
        tester.getTopLeft(cards.at(1)).dx,
        tester.getTopLeft(cards.first).dx,
      );
      expect(tester.getSize(cards.first).width, greaterThanOrEqualTo(100));
      expect(find.widgetWithText(ListTile, '综合').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('toggling filters at depth keeps the same films in view', (
    tester,
  ) async {
    await _pumpHome(tester);
    final position = _homeScrollState(tester).position;
    position.jumpTo(900);
    await tester.pump();
    final card = find.byType(VideoCard).hitTestable().first;
    final video = tester.widget<VideoCard>(card).video;
    final original = find.byKey(ValueKey('video-${video.globalId}'));

    await _toggleFilterSidebar(tester);
    expect(original.hitTestable(), findsOneWidget);
    await _toggleFilterSidebar(tester);
    expect(original.hitTestable(), findsOneWidget);
    expect(position.pixels, closeTo(900, 1));
  });

  testWidgets('expand button opens the all-channels page', (tester) async {
    await _pumpHome(tester, repository: _ManyNestedCategoryRepository());
    expect(find.byKey(const ValueKey('category-channels-page')), findsNothing);

    await _openChannelsPage(tester);

    final page = find.byKey(const ValueKey('category-channels-page'));
    expect(page, findsOneWidget);
    expect(
      find.descendant(of: page, matching: find.text('全部')),
      findsOneWidget,
    );
    // 子分类按所属主分类分组展示；「电影」出现在我的频道网格和分组区头两处。
    expect(find.descendant(of: page, matching: find.text('电影')), findsWidgets);
    expect(
      find.descendant(of: page, matching: find.text('子分类5')),
      findsOneWidget,
    );
  });

  testWidgets('selecting a leaf in the page pops it and applies selection', (
    tester,
  ) async {
    await _pumpHome(tester, repository: _ManyNestedCategoryRepository());
    await _openChannelsPage(tester);

    final page = find.byKey(const ValueKey('category-channels-page'));
    final target = find.descendant(of: page, matching: find.text('子分类5'));
    await _scrollPanelUntilVisible(tester, target);
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byKey(const ValueKey('category-channels-page')), findsNothing);
    // 从全部频道选择后，首页在一行显示选中的分类路径。
    final chip = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, '电影-子分类5'),
    );
    expect(chip.selected, isTrue);
    expect(
      find.byKey(
        const PageStorageKey<String>('home-child-category-tabs-legacy-100'),
      ),
      findsNothing,
    );
  });

  testWidgets('selecting a childless root in the page selects that category', (
    tester,
  ) async {
    await _pumpHome(tester, repository: _ManyCategoryRepository());
    await _openChannelsPage(tester);

    final page = find.byKey(const ValueKey('category-channels-page'));
    // 「分类3」在页面里出现两处（我的频道网格 + 自身分组），点任一均可选中。
    await tester.tap(
      find.descendant(of: page, matching: find.text('分类3')).first,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byKey(const ValueKey('category-channels-page')), findsNothing);
    final chip = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, '分类3'),
    );
    expect(chip.selected, isTrue);
  });

  testWidgets('edit mode removes a channel from my channels and persists', (
    tester,
  ) async {
    await _pumpHome(tester, repository: _ManyCategoryRepository());
    await _openChannelsPage(tester);

    final page = find.byKey(const ValueKey('category-channels-page'));
    await tester.tap(find.descendant(of: page, matching: find.text('编辑')));
    await tester.pump();

    // 编辑态点我的频道里的「分类0」（id 1）移除它。
    await tester.tap(
      find.descendant(of: page, matching: find.text('分类0')).first,
    );
    await tester.pump();

    await _closeChannelsPage(tester);

    // tab 行的 chip 消失。
    expect(find.widgetWithText(ChoiceChip, '分类0'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getStringList('home_my_channels_legacy'),
      isNot(contains('1')),
    );
  });

  testWidgets('edit mode adds a hidden channel back to the tab row', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'home_my_channels_legacy': ['1', '2', '3'],
    });
    await _pumpHome(tester, repository: _ManyCategoryRepository());
    // 定制生效：tab 行只保留前三个分类。
    expect(find.widgetWithText(ChoiceChip, '分类3'), findsNothing);

    await _openChannelsPage(tester);
    final page = find.byKey(const ValueKey('category-channels-page'));
    await tester.tap(find.descendant(of: page, matching: find.text('编辑')));
    await tester.pump();

    // 第一个「+ 添加」属于「分类3」（id 4）的分组区头。
    final addAction = find
        .descendant(of: page, matching: find.text('+ 添加'))
        .first;
    await _scrollPanelUntilVisible(tester, addAction);
    await tester.tap(addAction);
    await tester.pump();
    await _closeChannelsPage(tester);

    expect(find.widgetWithText(ChoiceChip, '分类3'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('home_my_channels_legacy'), contains('4'));
  });

  testWidgets('edit mode drag reorders my channels and persists the order', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'home_my_channels_legacy': ['1', '2', '3', '4'],
    });
    await _pumpHome(tester, repository: _ManyCategoryRepository());
    await _openChannelsPage(tester);

    final page = find.byKey(const ValueKey('category-channels-page'));
    await tester.tap(find.descendant(of: page, matching: find.text('编辑')));
    await tester.pump();

    // 长按「分类0」（id 1）拖到「分类2」（id 3）的位置。
    // key 同时挂在 ReorderableItemView 与内部 pill 上，取 .first（外层）。
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('my-channel-1')).first),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveTo(
      tester.getCenter(find.byKey(const ValueKey('my-channel-3')).first),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));

    // 顺序持久化：「分类0」被移到了「分类1」「分类2」之后。
    final prefs = await SharedPreferences.getInstance();
    final ids = prefs.getStringList('home_my_channels_legacy');
    expect(ids, isNotNull);
    expect(ids!.length, 4);
    expect(ids.indexOf('1'), greaterThan(ids.indexOf('3')));
  });

  testWidgets('reset restores all channels and clears the saved record', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'home_my_channels_legacy': ['1', '2'],
    });
    await _pumpHome(tester, repository: _ManyCategoryRepository());
    // 定制后「分类2」（id 3）不在 tab 行。
    expect(find.widgetWithText(ChoiceChip, '分类2'), findsNothing);

    await _openChannelsPage(tester);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('category-channels-page')),
        matching: find.text('恢复默认'),
      ),
    );
    await tester.pump();
    await _closeChannelsPage(tester);

    // 恢复后回到 tab 行（用靠前的分类断言：横滑列表是懒构建，屏幕外的不在树里）。
    expect(find.widgetWithText(ChoiceChip, '分类2'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('home_my_channels_legacy'), isNull);
  });

  testWidgets('close button pops the page', (tester) async {
    await _pumpHome(tester, repository: _ManyNestedCategoryRepository());
    await _openChannelsPage(tester);
    expect(
      find.byKey(const ValueKey('category-channels-page')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('category-channels-close')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('category-channels-page')), findsNothing);
  });
}

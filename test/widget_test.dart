import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/app/app.dart';
import 'package:jive/data/catalog/home_discovery_repository.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/features/splash/splash_page.dart';
import 'package:jive/features/search/search_launch_request.dart';
import 'package:jive/features/settings/source_management_page.dart';
import 'package:jive/data/vod_source/vod_source_preferences.dart';
import 'package:jive/data/vod_source/vod_source_customization_store.dart';
import 'package:jive/data/download/download_providers.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/download/ios_download_presentation.dart';
import 'package:jive/features/download/download_management_page.dart';
import 'package:jive/data/library_repository.dart';
import 'package:jive/data/theme_mode_preferences.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/library.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/domain/watch_record.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures/home_discovery_fixture.dart';
import 'support/navigation_frames.dart';

final _testSource = VodSource(
  id: 'legacy',
  name: '测试源',
  baseUri: Uri.parse('https://test.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
  featuredCategoryIds: {20, 30},
);

final _altSource = VodSource(
  id: 'alt',
  name: '备用源',
  baseUri: Uri.parse('https://alt.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
  featuredCategoryIds: {20, 30},
);

class _FakeRepository implements VideoRepository {
  static const video = Video(
    id: '1',
    title: '测试影片',
    typeId: 20,
    category: '电影片',
    remarks: 'HD',
  );
  static const altVideo = Video(
    id: '1',
    title: '备用源影片',
    typeId: 20,
    category: '电影片',
    remarks: 'HD',
    sourceId: 'alt',
  );
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => keyword == '不存在'
      ? const VideoPage(items: [], page: 1, pageCount: 1)
      : VideoPage(
          items: [source.id == 'alt' ? altVideo : video],
          page: 1,
          pageCount: 1,
        );
  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => const [
    VideoCategory(id: 20, name: '电影片'),
    VideoCategory(id: 30, name: '连续剧'),
  ];
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => const Video(
    id: '1',
    title: '测试影片',
    typeId: 20,
    category: '电影片',
    remarks: 'HD',
    description: '完整简介',
    episodes: [
      Episode(id: '1', name: '第1集', url: 'https://example.com/1.m3u8'),
      Episode(id: '2', name: '第2集', url: 'https://example.com/2.m3u8'),
    ],
  );
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

class _DiscoveryFailureRepository extends _FakeRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    if (keyword == '谷雨') {
      if (source.id == _testSource.id) throw const VideoDataException('网络连接失败');
      return VideoPage(
        page: 1,
        pageCount: 1,
        items: [
          Video(
            id: 'rain',
            sourceId: source.id,
            title: '谷雨',
            category: '国产剧',
            remarks: '全30集',
          ),
        ],
      );
    }
    return super.fetchPage(
      source,
      page: page,
      categoryId: categoryId,
      keyword: keyword,
    );
  }
}

class _TreeCategoryRepository extends _FakeRepository {
  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => const [
    VideoCategory(id: 1, name: '电影片'),
    VideoCategory(id: 6, name: '动作片', parentId: 1),
    VideoCategory(id: 7, name: '喜剧片', parentId: 1),
    VideoCategory(id: 36, name: '体育'),
  ];
}

final _testOverrides = [
  videoRepositoryProvider.overrideWithValue(_FakeRepository()),
  ..._appOverrides,
];

final _appOverrides = [
  vodSourceRegistryProvider.overrideWith(
    (ref) async => VodSourceRegistry([_testSource, _altSource], {}),
  ),
  downloadTasksProvider.overrideWith(
    (ref) => Stream.value(const <DownloadTask>[]),
  ),
];

class _LifecycleDownloads extends Fake implements DownloadTaskManager {
  int pauses = 0;
  int resumes = 0;

  @override
  List<DownloadTask> get tasks => const [];

  @override
  Stream<List<DownloadTask>> get changes => const Stream.empty();

  @override
  Future<void> pauseForBackground() async => pauses++;

  @override
  Future<void> resumeFromForeground() async => resumes++;
}

Future<void> _pumpReadyApp(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const JiveApp()),
  );
  await tester.pump();
  await tester.pump(splashMinHold);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('downloads continue through transient focus loss', (
    tester,
  ) async {
    final downloads = _LifecycleDownloads();
    final container = ProviderContainer(
      overrides: [
        ..._testOverrides,
        downloadManagerProvider.overrideWith((_) async => downloads),
      ],
    );
    addTearDown(container.dispose);
    await container.read(downloadManagerProvider.future);
    await _pumpReadyApp(tester, container);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(downloads.pauses, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(downloads.pauses, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(downloads.resumes, 1);
  });

  testWidgets('重复下载通知只打开一个当前页，继续点播后仍能再次进入下载管理', (tester) async {
    final container = ProviderContainer(
      overrides: [
        ..._testOverrides,
        iosDownloadPresentationEnabledProvider.overrideWithValue(true),
        downloadManagerProvider.overrideWith(
          (_) async => _LifecycleDownloads(),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(vodSourceRegistryProvider.future);
    await _pumpReadyApp(tester, container);
    const channel = IosDownloadPresentation.channel;
    Future<void> notify() async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('open')),
        (_) {},
      );
    }

    await notify();
    await notify();
    await pumpNavigationFrames(tester);
    final downloads = find.byType(DownloadManagementPage);
    final first = tester.element(downloads);
    final navigator = Navigator.of(first);
    expect(
      find.byType(DownloadManagementPage, skipOffstage: false),
      findsOneWidget,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('点播中')),
      ),
    );
    await pumpNavigationFrames(tester);
    await notify();
    await notify();
    await pumpNavigationFrames(tester);
    expect(downloads, findsOneWidget);
    navigator.pop();
    await pumpNavigationFrames(tester);
    expect(find.text('点播中'), findsOneWidget);
    navigator.pop();
    await pumpNavigationFrames(tester);
    await notify();
    await pumpNavigationFrames(tester);
    expect(tester.element(downloads), same(first));
    navigator.pop();
    await pumpNavigationFrames(tester);
    await tester.tap(find.text('我的'));
    await pumpNavigationFrames(tester);
    await tester.tap(find.text('离线下载'));
    await pumpNavigationFrames(tester);
    final fromProfile = tester.element(downloads);
    await notify();
    await pumpNavigationFrames(tester);
    expect(tester.element(downloads), same(fromProfile));
    expect(
      find.byType(DownloadManagementPage, skipOffstage: false),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('bottom navigation adapts sizing and opacity by device and tab', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);

    final nav = find.byKey(const ValueKey('floating-nav-bar'));
    final surface = find.byKey(const ValueKey('floating-nav-surface'));
    Text navLabel(String label) => tester.widget<Text>(
      find.descendant(of: nav, matching: find.text(label)),
    );
    Icon navIcon(IconData icon) => tester.widget<Icon>(
      find.descendant(of: nav, matching: find.byIcon(icon)),
    );

    expect(tester.getSize(nav).height, 60);
    expect(navLabel('首页').style?.fontSize, 12);
    expect(navIcon(Icons.home).size, 24);
    expect(
      tester
          .widget<AnimatedContainer>(
            find.byKey(const ValueKey('bottom-nav-item-首页')),
          )
          .decoration,
      isA<BoxDecoration>().having(
        (decoration) => decoration.color,
        'selected color',
        AppPalette.light.text.withValues(alpha: 0.06),
      ),
    );
    expect(
      tester.widget<Material>(surface).color,
      AppPalette.light.surface.withValues(
        alpha: AppPalette.light.navigationHomeAlpha,
      ),
    );

    await container.read(themeModeProvider.notifier).setMode(ThemeMode.dark);
    await pumpNavigationFrames(tester);
    expect(
      tester.widget<Material>(surface).color,
      AppPalette.dark.surface.withValues(
        alpha: AppPalette.dark.navigationHomeAlpha,
      ),
    );
    expect(
      tester
          .widget<AnimatedContainer>(
            find.byKey(const ValueKey('bottom-nav-item-首页')),
          )
          .decoration,
      isA<BoxDecoration>().having(
        (decoration) => decoration.color,
        'dark selected color',
        AppPalette.dark.text.withValues(alpha: 0.08),
      ),
    );
    await container.read(themeModeProvider.notifier).setMode(ThemeMode.light);
    await pumpNavigationFrames(tester);

    await tester.tap(find.descendant(of: nav, matching: find.text('我的')));
    await tester.pump();
    expect(
      tester.widget<Material>(surface).color,
      AppPalette.light.surface.withValues(
        alpha: AppPalette.light.navigationPageAlpha,
      ),
    );

    tester.view.physicalSize = const Size(834, 1194);
    await tester.pump();
    expect(tester.getSize(nav).height, 72);
    expect(navLabel('我的').style?.fontSize, 13);
    expect(navIcon(Icons.person).size, 26);

    await tester.tap(find.descendant(of: nav, matching: find.text('首页')));
    await tester.pump();
    expect(
      tester.widget<Material>(surface).color,
      AppPalette.light.surface.withValues(
        alpha: AppPalette.light.navigationHomeAlpha,
      ),
    );
  });

  testWidgets('profile empty state opens home and preserves the last tab', (
    tester,
  ) async {
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);

    await tester.tap(find.text('我的'));
    await pumpNavigationFrames(tester);
    final emptyContent = find.ancestor(
      of: find.text('还没有追更'),
      matching: find.byType(SingleChildScrollView),
    );
    final tabArea = tester.getRect(find.byType(TabBarView));
    final bottomInset = MediaQuery.paddingOf(
      tester.element(emptyContent),
    ).bottom;
    expect(
      tester.getCenter(emptyContent).dy,
      closeTo(tabArea.center.dy - bottomInset / 2, 0.01),
    );
    await tester.tap(find.text('去首页找剧'));
    await pumpNavigationFrames(tester);
    expect(find.text('Jive'), findsOneWidget);

    await tester.tap(find.text('我的'));
    await pumpNavigationFrames(tester);
    await tester.tap(find.text('最近观看'));
    await pumpNavigationFrames(tester);
    await tester.tap(find.text('首页'));
    await pumpNavigationFrames(tester);
    await tester.tap(find.text('我的'));
    await pumpNavigationFrames(tester);
    expect(find.textContaining('还没有观看记录'), findsOneWidget);
  });

  testWidgets('returning to profile restores the history scroll position', (
    tester,
  ) async {
    final history = List.generate(
      16,
      (index) => WatchRecord(
        video: Video(
          id: 'history-$index',
          title: '历史影片 $index',
          category: '电影片',
        ),
        episodeId: '1',
        episodeName: '第1集',
        positionMs: 65000,
        durationMs: 120000,
        updatedAt: DateTime(2026, 8, 12),
      ).toJson(),
    );
    SharedPreferences.setMockInitialValues({
      'watch_history_v1': jsonEncode(history),
    });
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);

    await tester.tap(find.text('我的'));
    await pumpNavigationFrames(tester);
    await tester.tap(find.text('最近观看'));
    await pumpNavigationFrames(tester);
    final grid = find.byKey(
      const PageStorageKey<String>('profile-watch-history'),
    );
    final scrollable = find.descendant(
      of: grid,
      matching: find.byType(Scrollable),
    );
    final offset = tester.state<ScrollableState>(scrollable).position;
    offset.jumpTo(500);
    await tester.pump();

    await tester.tap(find.text('首页'));
    await pumpNavigationFrames(tester);
    await tester.tap(find.text('我的'));
    await pumpNavigationFrames(tester);
    expect(tester.state<ScrollableState>(scrollable).position.pixels, 500);
  });

  testWidgets('home and profile controls remain reachable with large text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 650);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final record = WatchRecord(
      video: const Video(id: '1', title: '历史影片', category: '电影片'),
      episodeId: '1',
      episodeName: '第1集',
      positionMs: 65000,
      durationMs: 120000,
      updatedAt: DateTime(2026, 8, 12),
    );
    SharedPreferences.setMockInitialValues({
      'watch_history_v1': jsonEncode([record.toJson()]),
    });
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await pumpNavigationFrames(tester);

    expect(
      find.byKey(const ValueKey('source-indicator-button')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('continue-watching-bar')).hitTestable(),
      findsOneWidget,
    );
    expect(find.byTooltip('隐藏继续观看').hitTestable(), findsOneWidget);
    await tester.tap(find.text('我的'));
    await pumpNavigationFrames(tester);
    for (final label in ['离线下载', '播放源', '设置']) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('loads home content and opens the complete detail page', (
    tester,
  ) async {
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Jive'), findsOneWidget);
    expect(find.text('我的'), findsOneWidget);
    expect(find.text('测试影片'), findsOneWidget);
    await tester.tap(find.text('测试影片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('视频详情'), findsOneWidget);
    expect(find.text('播放 第1集'), findsOneWidget);
    final detailScroll = tester
        .stateList<ScrollableState>(find.byType(Scrollable))
        .firstWhere(
          (state) =>
              state.position.axis == Axis.vertical &&
              state.position.maxScrollExtent > 0,
        );
    detailScroll.position.jumpTo(detailScroll.position.maxScrollExtent);
    await tester.pump();
    expect(find.text('完整简介'), findsOneWidget);
    expect(find.text('第2集'), findsOneWidget);
  });

  testWidgets('bottom navigation uses a dot for unread follow updates', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 9, 9);
    final record = FavoriteRecord(
      video: const Video(
        id: '1',
        title: '追更剧集',
        sourceId: 'legacy',
        category: '连续剧',
      ),
      createdAt: now,
      updatedAt: now,
      isFollowing: true,
      followedAt: now,
      acknowledgedEpisodeCount: 1,
      remoteEpisodeCount: 2,
      latestEpisodeLabel: '第2集',
      unreadAddedCount: 1,
    );
    SharedPreferences.setMockInitialValues({
      LibraryRepository.libraryKey: jsonEncode([record.toJson()]),
    });
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await container.read(favoriteControllerProvider.future);
    await tester.pump();

    final dot = find.byKey(const ValueKey('bottom-nav-update-dot'));
    expect(dot, findsOneWidget);
    expect(tester.getSize(dot), const Size.square(8));
    expect(find.byKey(const ValueKey('video-card-badge')), findsOneWidget);
    expect(find.text('新增1集'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('bottom-nav-item-我的')),
        matching: find.text('1'),
      ),
      findsNothing,
    );
  });

  testWidgets('switching the global source rebuilds and reloads home', (
    tester,
  ) async {
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('测试影片'), findsOneWidget);
    final sourceButton = find.byKey(const ValueKey('source-indicator-button'));
    await tester.tap(sourceButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('选择来源'), findsOneWidget);
    await tester.tap(find.text('备用源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('备用源影片'), findsOneWidget);
    expect(find.text('测试影片'), findsNothing);
    expect(
      find.descendant(of: sourceButton, matching: find.text('备用源')),
      findsOneWidget,
    );
  });

  testWidgets('source management page lists sources and checks health', (
    tester,
  ) async {
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('我的'));
    await tester.pump();
    expect(find.text('我的'), findsOneWidget);
    expect(find.text('播放源'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    await tester.tap(find.text('播放源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.descendant(
        of: find.byType(SourceManagementPage),
        matching: find.byType(TabBar),
      ),
      findsNothing,
    );
    expect(find.text('搜索尚未验证'), findsNWidgets(2));
    await tester.tap(find.text('检测已开启来源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('搜索尚未验证'), findsNWidgets(2));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('source_health_v1'), contains('legacy|'));
    expect(prefs.getString('source_health_v1'), contains('alt|'));
  });

  testWidgets(
    'source menu checks only its source without switching selection',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final container = ProviderContainer(overrides: _testOverrides);
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildLightTheme(),
            home: const SourceManagementPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final originalId = container.read(selectedVodSourceProvider).value!.id;
      final healthLabel = find.descendant(
        of: find.byKey(const ValueKey('managed-source-alt')),
        matching: find.bySemanticsLabel(RegExp('搜索尚未验证')),
      );
      expect(healthLabel, findsOneWidget);
      semantics.dispose();
      expect(find.text('检测来源'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('source-menu-alt')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检测来源'));
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('source_health_v1'), contains('alt|'));
      expect(prefs.getString('source_health_legacy'), isNull);
      expect(container.read(selectedVodSourceProvider).value!.id, originalId);
      expect(find.text('来源健康记录'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('历史记录'));
      await tester.pumpAndSettle();
      expect(find.textContaining('列表接口：成功'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(container.read(selectedVodSourceProvider).value!.id, originalId);
    },
  );

  testWidgets(
    'settings opens in management and only selection mode can switch',
    (tester) async {
      final container = ProviderContainer(overrides: _testOverrides);
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildLightTheme(),
            home: const SourceManagementPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('完成'), findsOneWidget);
      final original = container.read(selectedVodSourceProvider).value!.id;
      Finder currentBadge(String sourceId) => find.descendant(
        of: find.byKey(ValueKey('managed-source-$sourceId')),
        matching: find.text('当前'),
      );
      expect(currentBadge(original), findsOneWidget);
      expect(currentBadge('alt'), findsNothing);
      await tester.tap(find.text('备用源'));
      await tester.pumpAndSettle();
      expect(container.read(selectedVodSourceProvider).value!.id, original);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('source-menu-alt')), findsNothing);
      expect(find.text('来源管理'), findsOneWidget);
      expect(find.text('导入 JSON'), findsNothing);
      expect(find.text('检测已开启来源'), findsNothing);
      expect(find.text('管理来源'), findsOneWidget);
      await tester.tap(find.text('备用源'));
      await tester.pumpAndSettle();
      expect(container.read(selectedVodSourceProvider).value!.id, 'alt');
      expect(currentBadge('alt'), findsOneWidget);
      expect(currentBadge(original), findsNothing);
      await tester.tap(find.text('管理来源'));
      await tester.pumpAndSettle();
      expect(currentBadge('alt'), findsOneWidget);
      expect(find.byKey(const ValueKey('source-menu-alt')), findsOneWidget);
      expect(find.byType(SourceManagementPage), findsOneWidget);
    },
  );

  testWidgets(
    'settings source navigation remains available while directory loads',
    (tester) async {
      final pending = Completer<VodSourceRegistry>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            vodSourceRegistryProvider.overrideWith((ref) => pending.future),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const SourceManagementPage(),
                    ),
                  ),
                  child: const Text('打开来源设置'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开来源设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(BackButton).hitTestable(), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('打开来源设置'), findsOneWidget);
      pending.complete(VodSourceRegistry([_testSource], {}));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('settings retains personal sorting within access groups', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      VodSourceCustomizationStore.storageKey: jsonEncode({
        'schemaVersion': 1,
        'pinnedSourceIds': [_altSource.id],
        'demotedSourceIds': [_testSource.id],
      }),
    });
    final regular = VodSource(
      id: 'regular',
      name: '普通源',
      baseUri: Uri.parse('https://regular.example.com/api'),
      adapterType: 'mac_cms_v10',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vodSourceRegistryProvider.overrideWith(
            (ref) async =>
                VodSourceRegistry([_testSource, regular, _altSource], {}),
          ),
        ],
        child: const MaterialApp(home: SourceManagementPage()),
      ),
    );
    await tester.pumpAndSettle();
    final labels = [
      '其他来源 · 3',
      _altSource.name,
      regular.name,
      _testSource.name,
    ];
    for (var i = 1; i < labels.length; i++) {
      expect(
        tester.getTopLeft(find.text(labels[i])).dy,
        greaterThan(tester.getTopLeft(find.text(labels[i - 1])).dy),
      );
    }
  });

  testWidgets('source management fits six unannotated sources on a phone', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final sources = List.generate(
      6,
      (i) => VodSource(
        id: 'source$i',
        name: '测试来源$i',
        baseUri: Uri.parse('https://source$i.example.com/api'),
        adapterType: 'mac_cms_v10',
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vodSourceRegistryProvider.overrideWith(
            (ref) async => VodSourceRegistry(sources, {}),
          ),
        ],
        child: MaterialApp(
          theme: buildLightTheme(),
          home: const SourceManagementPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('其他来源'), findsNothing);
    final last = find.byKey(const ValueKey('managed-source-source5'));
    expect(last.hitTestable(), findsOneWidget);
    expect(tester.getBottomRight(last).dy, lessThanOrEqualTo(844));
    final more = find.byKey(const ValueKey('source-menu-source0'));
    expect(tester.getSize(more).shortestSide, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'source management actions fit narrow screens with large text (${brightness.name})',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 640);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        SharedPreferences.setMockInitialValues({
          VodSourceCustomizationStore.storageKey: jsonEncode({
            'schemaVersion': 1,
            'sources': {
              'legacy': {
                'displayName': '名字很长的个人专属高清电影综艺资源站',
                'tags': ['movie', 'series', 'animation', 'variety'],
                'note': '这里是一段很长的个人备注，需要截断而不能挤出屏幕',
              },
            },
            'pinnedSourceIds': ['legacy'],
          }),
        });
        final container = ProviderContainer(overrides: _testOverrides);
        addTearDown(container.dispose);
        await container.read(vodSourceRegistryProvider.future);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: brightness == Brightness.dark
                  ? buildDarkTheme()
                  : buildLightTheme(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: const SourceManagementPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        for (final label in ['完成', '导入 JSON', '检测已开启来源', '筛选']) {
          expect(find.text(label).hitTestable(), findsOneWidget, reason: label);
        }
        final firstRow = find.byKey(const ValueKey('managed-source-legacy'));
        expect(
          tester.element(firstRow).appColors.accentForeground,
          brightness == Brightness.dark
              ? const Color(0xffb4acff)
              : const Color(0xff6353b5),
        );
        await tester.tap(find.byKey(const ValueKey('source-menu-legacy')));
        await tester.pumpAndSettle();
        expect(find.text('检测来源').hitTestable(), findsOneWidget);
        expect(find.text('编辑').hitTestable(), findsOneWidget);
        await tester.tap(find.text('检测来源'));
        await tester.pumpAndSettle();
        expect(find.text('来源健康记录'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('home category chip filters the grid in place', (tester) async {
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.widgetWithText(ChoiceChip, '电影片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '电影片'))
          .selected,
      isTrue,
    );
    expect(find.text('测试影片'), findsOneWidget);
  });

  testWidgets(
    'search waits for the submit button, displays results and clears input',
    (tester) async {
      final container = ProviderContainer(overrides: _testOverrides);
      await container.read(vodSourceRegistryProvider.future);
      addTearDown(container.dispose);
      await _pumpReadyApp(tester, container);
      await tester.tap(find.text('搜索'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('搜索'), findsOneWidget);
      expect(find.text('输入片名开始搜索'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '测试');
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('测试影片'), findsNothing);
      await tester.tap(find.byTooltip('提交搜索'));
      await tester.pumpAndSettle();
      expect(find.text('测试影片'), findsOneWidget);
      await tester.tap(find.byTooltip('清空'));
      await tester.pumpAndSettle();
      expect(find.text('最近搜索'), findsOneWidget);
      expect(find.byTooltip('清空'), findsNothing);
    },
  );

  testWidgets(
    'Douban lookup failure opens normal search and finds an alternate source',
    (tester) async {
      final fixture = discoveryFixture(
        fetchedAt: DateTime.now().toUtc().toIso8601String(),
      );
      fixture['items']['douban:1'].addAll({'title': '谷雨', 'seasonNumber': 1});
      final container = ProviderContainer(
        overrides: [
          ..._appOverrides,
          videoRepositoryProvider.overrideWithValue(
            _DiscoveryFailureRepository(),
          ),
          homeDiscoveryRepositoryProvider.overrideWith(
            (_) => HomeDiscoveryRepository(
              client: MockClient(
                (_) async =>
                    http.Response.bytes(utf8.encode(jsonEncode(fixture)), 200),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await _pumpReadyApp(tester, container);
      final filter = find.byKey(const ValueKey('home-filter-button'));
      await tester.tap(filter);
      await pumpNavigationFrames(tester);
      final feed = find.widgetWithText(ListTile, '豆瓣热门');
      await tester.ensureVisible(feed);
      await tester.tap(feed);
      await pumpNavigationFrames(tester);
      await tester.tap(filter);
      await pumpNavigationFrames(tester);
      await tester.tap(find.byKey(const ValueKey('discovery-douban:1')));
      await pumpNavigationFrames(tester);
      expect(find.text('测试源查找未完成，可重试'), findsOneWidget);
      await tester.tap(find.text('前往搜索页'));
      await pumpNavigationFrames(tester);
      await pumpNavigationFrames(tester);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '谷雨',
      );
      expect(
        container.read(searchLaunchRequestProvider)?.mode,
        SearchLaunchMode.normal,
      );
      expect(find.text('谷雨'), findsWidgets);
      expect(find.textContaining('全30集'), findsWidgets);
    },
  );

  testWidgets('review request opens Search with keyword and current source', (
    tester,
  ) async {
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);

    container
        .read(searchLaunchRequestProvider.notifier)
        .launch(
          keyword: '待确认综艺',
          sourceId: _altSource.id,
          mode: SearchLaunchMode.reviewCurrentSource,
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '待确认综艺');
    expect(find.textContaining('备用源'), findsWidgets);
    expect(find.textContaining('当前仅展示所选来源'), findsOneWidget);
    expect(find.text('备用源影片'), findsOneWidget);
  });

  testWidgets('search shows the no-result state', (tester) async {
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.tap(find.text('搜索'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '不存在');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('未找到相关影片，试试其他关键词'), findsOneWidget);
  });

  testWidgets('home uses two-level category navigation', (tester) async {
    final container = ProviderContainer(
      overrides: [
        videoRepositoryProvider.overrideWithValue(_TreeCategoryRepository()),
        vodSourceRegistryProvider.overrideWith(
          (ref) async => VodSourceRegistry([
            VodSource(
              id: _FakeRepository.video.sourceId,
              name: '树形源',
              baseUri: Uri.parse(
                'https://tree.example.com/api.php/provide/vod',
              ),
              adapterType: 'mac_cms_v10',
            ),
          ], {}),
        ),
        downloadTasksProvider.overrideWith(
          (ref) => Stream.value(const <DownloadTask>[]),
        ),
      ],
    );
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.pump(const Duration(milliseconds: 500));
    // 初始只展示顶级分类 tab，子分类不展示。
    expect(find.widgetWithText(ChoiceChip, '电影片'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '体育'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '动作片'), findsNothing);
    // 选中带子分类的顶级分类：展开页内横滑子分类并选中首项。
    await tester.tap(find.widgetWithText(ChoiceChip, '电影片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '动作片'))
          .selected,
      isTrue,
    );
    expect(find.widgetWithText(ChoiceChip, '喜剧片'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '喜剧片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '喜剧片'))
          .selected,
      isTrue,
    );
    expect(find.text('测试影片'), findsOneWidget);
    // 选中无子级的顶级分类：直接按该分类查询。
    await tester.tap(find.widgetWithText(ChoiceChip, '体育'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.widgetWithText(ChoiceChip, '喜剧片'), findsNothing);
    expect(find.text('测试影片'), findsOneWidget);
  });

  testWidgets(
    'history displays progress and can be cleared with confirmation',
    (tester) async {
      final record = WatchRecord(
        video: const Video(id: '1', title: '历史影片', category: '电影片'),
        episodeId: '1',
        episodeName: '第1集',
        positionMs: 65000,
        durationMs: 120000,
        updatedAt: DateTime(2026, 8, 12),
      );
      SharedPreferences.setMockInitialValues({
        'watch_history_v1': jsonEncode([record.toJson()]),
      });
      final container = ProviderContainer(overrides: _testOverrides);
      await container.read(vodSourceRegistryProvider.future);
      addTearDown(container.dispose);
      await _pumpReadyApp(tester, container);
      await tester.tap(find.text('我的'));
      await tester.pump();
      await tester.tap(find.text('最近观看'));
      await pumpNavigationFrames(tester);
      expect(find.text('历史影片'), findsOneWidget);
      expect(find.text('继续 第1集 · 1:05'), findsOneWidget);
      final metadataBottom = tester.getBottomLeft(find.text('电影片')).dy;
      final resumeTop = tester.getTopLeft(find.text('继续 第1集 · 1:05')).dy;
      expect(resumeTop - metadataBottom, lessThanOrEqualTo(8));
      await tester.tap(find.text('清空'));
      await tester.pump();
      expect(find.text('清空观看记录？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '清空'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('还没有观看记录\n播放视频后可以从这里继续'), findsOneWidget);
    },
  );

  testWidgets('home continue watching dismisses for the session only', (
    tester,
  ) async {
    final record = WatchRecord(
      video: const Video(id: '1', title: '历史影片', category: '电影片'),
      episodeId: '1',
      episodeName: '正片',
      positionMs: 65000,
      durationMs: 120000,
      updatedAt: DateTime(2026, 8, 12),
    );
    SharedPreferences.setMockInitialValues({
      'watch_history_v1': jsonEncode([record.toJson()]),
    });
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.pump();
    await tester.pump();
    final bar = find.byKey(const ValueKey('continue-watching-bar'));
    expect(tester.getSize(bar).height, 60);
    expect(find.text('继续 正片 · 1:05'), findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.byType(LinearProgressIndicator)),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('continue-watching-dismiss')));
    await pumpNavigationFrames(tester);
    expect(find.byKey(const ValueKey('continue-watching-bar')), findsNothing);
    expect(find.text('删除观看记录？'), findsNothing);
    await tester.tap(find.text('我的'));
    await tester.pump();
    await tester.tap(find.text('最近观看'));
    await pumpNavigationFrames(tester);
    expect(find.text('历史影片'), findsOneWidget);
  });

  testWidgets('home hides continue watching after opening another video', (
    tester,
  ) async {
    final record = WatchRecord(
      video: const Video(id: '99', title: '历史影片', category: '连续剧'),
      episodeId: '1',
      episodeName: '第1集',
      positionMs: 10000,
      durationMs: 10000,
      updatedAt: DateTime(2026, 8, 12),
      completed: true,
    );
    SharedPreferences.setMockInitialValues({
      'watch_history_v1': jsonEncode([record.toJson()]),
    });
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('continue-watching-bar')), findsOneWidget);
    await tester.drag(
      find.byType(CustomScrollView).first,
      const Offset(0, -80),
    );
    await pumpNavigationFrames(tester);
    expect(find.byKey(const ValueKey('continue-watching-bar')), findsOneWidget);
    await tester.tap(find.text('测试影片'));
    await tester.pump();
    expect(find.byKey(const ValueKey('continue-watching-bar')), findsNothing);
  });

  testWidgets('home hides movies past two thirds watched', (tester) async {
    final record = WatchRecord(
      video: const Video(id: '1', title: '快看完的电影', category: '电影片'),
      episodeId: '1',
      episodeName: '正片',
      positionMs: 80000,
      durationMs: 100000,
      updatedAt: DateTime(2026, 8, 12),
    );
    SharedPreferences.setMockInitialValues({
      'watch_history_v1': jsonEncode([record.toJson()]),
    });
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('continue-watching-bar')), findsNothing);
    expect(find.text('快看完的电影'), findsNothing);
  });

  testWidgets('profile history can delete a single record', (tester) async {
    final keep = WatchRecord(
      video: const Video(id: '1', title: '留下的影片', category: '电影片'),
      episodeId: '1',
      episodeName: '第1集',
      positionMs: 10000,
      durationMs: 120000,
      updatedAt: DateTime(2026, 8, 12),
    );
    final remove = WatchRecord(
      video: const Video(id: '2', title: '删掉的影片', category: '电影片'),
      episodeId: '1',
      episodeName: '第2集',
      positionMs: 20000,
      durationMs: 120000,
      updatedAt: DateTime(2026, 8, 11),
    );
    SharedPreferences.setMockInitialValues({
      'watch_history_v1': jsonEncode([keep.toJson(), remove.toJson()]),
    });
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.tap(find.text('我的'));
    await tester.pump();
    await tester.tap(find.text('最近观看'));
    await pumpNavigationFrames(tester);
    expect(find.text('留下的影片'), findsOneWidget);
    expect(find.text('删掉的影片'), findsOneWidget);
    await tester.tap(
      find.byKey(ValueKey('history-delete-${remove.video.globalId}')),
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump();
    await tester.pump();
    expect(find.text('留下的影片'), findsOneWidget);
    expect(find.text('删掉的影片'), findsNothing);
  });

  testWidgets('search remembers submitted keywords', (tester) async {
    final container = ProviderContainer(overrides: _testOverrides);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpReadyApp(tester, container);
    await tester.tap(find.text('搜索'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('输入片名开始搜索'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '测试');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();
    expect(find.text('测试影片'), findsOneWidget);
    await tester.tap(find.byTooltip('清空'));
    await tester.pump();
    expect(find.text('最近搜索'), findsOneWidget);
    expect(find.text('测试'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('search-history-测试')));
    await tester.pump();
    expect(find.text('测试影片'), findsOneWidget);
  });
}

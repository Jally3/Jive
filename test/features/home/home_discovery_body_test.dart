import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/data/catalog/home_discovery_repository.dart';
import 'package:jive/data/vod_source/vod_source_adapter.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/watch_record.dart';
import 'package:jive/domain/home_discovery.dart';
import 'package:jive/features/home/controllers/discovery_feed_controller.dart';
import 'package:jive/features/home/widgets/home_discovery_body.dart';
import 'package:jive/features/home/widgets/discovery_video_card.dart';
import 'package:jive/features/home/widgets/home_category_header.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/home/home_page.dart';
import 'package:jive/features/detail/detail_page.dart';
import 'package:jive/shared/source_selector.dart';
import '../../fixtures/home_discovery_fixture.dart';

void main() {
  const iPadDisplay = Size(1194, 834);
  const iPhoneDisplay = Size(402, 874);
  const androidDisplay = Size(360, 800);
  for (final (platform, size, display, statusBarHeight, hasBackdrop, immersive)
      in [
        (TargetPlatform.iOS, iPadDisplay, iPadDisplay, 24.0, true, true),
        (
          TargetPlatform.iOS,
          const Size(570, 834),
          iPadDisplay,
          24.0,
          true,
          false,
        ),
        (TargetPlatform.iOS, iPadDisplay, iPadDisplay, 24.0, false, false),
        (TargetPlatform.iOS, iPhoneDisplay, iPhoneDisplay, 62.0, true, true),
        (TargetPlatform.iOS, iPhoneDisplay, iPhoneDisplay, 62.0, false, false),
        (
          TargetPlatform.android,
          androidDisplay,
          androidDisplay,
          24.0,
          true,
          true,
        ),
      ]) {
    testWidgets('home hero on $platform at $size with backdrop=$hasBackdrop', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.display.size = display;
      tester.view.padding = FakeViewPadding(top: statusBarHeight);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.display.resetSize);
      addTearDown(tester.view.resetPadding);
      final withHistory = platform == TargetPlatform.android;
      SharedPreferences.setMockInitialValues({
        if (withHistory)
          'watch_history_v1': jsonEncode([
            WatchRecord(
              video: const Video(id: 'recent', title: '最近观看'),
              episodeId: '1',
              episodeName: '第1集',
              positionMs: 60000,
              durationMs: 120000,
              updatedAt: DateTime.now(),
            ).toJson(),
          ]),
      });
      final (
        sourceId,
        fullSourceName,
        shortSourceName,
      ) = platform == TargetPlatform.android
          ? ('movie', '电影天堂', '电影')
          : ('subo', '速播资源', '速播');
      final json = discoveryFixture(
        fetchedAt: DateTime.now().toUtc().toIso8601String(),
      );
      if (hasBackdrop) {
        final now = DateTime.now().toUtc();
        json['bannerFeed'] = {
          'limit': 8,
          'items': [
            for (final (id, type, scope, overview) in [
              ('tmdb:tv:1:s2', 'tv', 'season', '本季的故事。'),
              ('tmdb:movie:2', 'movie', 'movie', '这部电影的故事。'),
            ])
              {
                'id': id,
                'title': type == 'tv' ? '示例剧' : '示例电影',
                'mediaType': type,
                'contentType': type == 'tv' ? 'domestic_tv' : 'movie',
                'seasonNumber': type == 'tv' ? 2 : null,
                'backdropUrl': 'https://image.tmdb.org/t/p/w1280/test.jpg',
                'imageSource': 'tmdb',
                'mappingVerifiedAt': now.toIso8601String(),
                'staleAt': now.add(const Duration(days: 1)).toIso8601String(),
                'expiresAt': now.add(const Duration(days: 2)).toIso8601String(),
                'ranking': <String, dynamic>{},
                'overview': overview,
                'overviewScope': scope,
              },
          ],
        };
      }
      final container = ProviderContainer(
        overrides: [
          vodSourceRegistryProvider.overrideWith(
            (_) async => VodSourceRegistry(
              [
                VodSource(
                  id: sourceId,
                  name: fullSourceName,
                  baseUri: Uri.parse('https://s.test'),
                  adapterType: 'test',
                ),
              ],
              {'test': _Adapter(videoCount: 70)},
            ),
          ),
          homeDiscoveryRepositoryProvider.overrideWith(
            (_) => HomeDiscoveryRepository(
              client: MockClient(
                (_) async =>
                    http.Response.bytes(utf8.encode(jsonEncode(json)), 200),
              ),
            ),
          ),
        ],
      );
      await container.read(vodSourceRegistryProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildLightTheme().copyWith(platform: platform),
            home: const Scaffold(body: HomePage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final carousel = find.byType(PageView);
      final intro = find.byKey(const ValueKey('home-intro-header'));
      final source = find.byKey(const ValueKey('source-indicator-button'));
      final brand = find.text('Jive');
      final sourceCapsule = find.byKey(
        const ValueKey('source-indicator-capsule'),
      );
      final isPhone = display.shortestSide < 600;
      final compact = immersive && isPhone;
      expect(tester.getTopLeft(intro).dy, statusBarHeight);
      expect(source.hitTestable(), findsOneWidget);
      expect(
        find.descendant(
          of: source,
          matching: find.text(isPhone ? shortSourceName : fullSourceName),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: source,
          matching: find.byIcon(Icons.source_outlined),
        ),
        findsNothing,
      );
      if (hasBackdrop) {
        final description = find.text('本季的故事。');
        expect(description, findsOneWidget);
        expect(
          tester.widget<Text>(description).style?.fontSize,
          compact || !immersive ? 12 : 14,
        );
      }
      if (compact) {
        final tapHeight = platform == TargetPlatform.iOS ? 44.0 : 48.0;
        final brandStyle = tester.widget<Text>(brand).style!;
        expect(brandStyle.fontSize, 18);
        expect(brandStyle.fontWeight, FontWeight.w600);
        expect(brandStyle.color, const Color(0xFFF7F4EE));
        expect(
          tester.widget<Text>(find.text(shortSourceName)).style?.fontSize,
          12,
        );
        expect(tester.getSize(intro).height, tapHeight);
        expect(tester.getSize(source).height, tapHeight);
        expect(tester.getSize(source).width, lessThan(size.width / 3));
        expect(tester.getSize(sourceCapsule).height, 28);
        expect(
          tester.getCenter(sourceCapsule).dy,
          closeTo(tester.getCenter(source).dy - 6, 1),
        );
        expect(find.bySemanticsLabel(fullSourceName), findsOneWidget);
        final hitTarget = tester.getRect(source);
        await tester.tapAt(Offset(hitTarget.center.dx, hitTarget.bottom - 2));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(SourceSelectorSheet),
            matching: find.text(fullSourceName),
          ),
          findsOneWidget,
        );
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();
      }
      if (immersive) {
        expect(tester.getTopLeft(carousel), Offset.zero);
        expect(tester.getSize(carousel).width, size.width);
        final isTablet = display.shortestSide >= 600;
        expect(
          tester.getSize(carousel).height,
          isTablet
              ? inInclusiveRange(320, 360)
              : inInclusiveRange(220 + statusBarHeight, 280 + statusBarHeight),
        );
        final edge = find.byKey(const ValueKey('home-content-top-edge'));
        expect(tester.getRect(edge).bottom, tester.getRect(carousel).bottom);
        expect(tester.getSize(edge), Size(size.width, 8));
        final historyBar = find.byKey(const ValueKey('continue-watching-bar'));
        final categoryTop = tester
            .getTopLeft(find.byType(HomeCategoryHeader))
            .dy;
        if (withHistory) {
          expect(
            tester.getTopLeft(historyBar).dy,
            tester.getRect(edge).bottom + 8,
          );
          expect(categoryTop, greaterThan(tester.getBottomLeft(historyBar).dy));
        } else {
          expect(historyBar, findsNothing);
          expect(categoryTop, tester.getRect(edge).bottom);
        }
        final brandCenter = tester.getCenter(brand);
        final sourceCenter = tester.getCenter(compact ? sourceCapsule : source);
        expect(
          brandCenter.dy,
          inInclusiveRange(statusBarHeight, statusBarHeight + 48),
        );
        expect(sourceCenter.dy, closeTo(brandCenter.dy, 1));
        expect(brandCenter.dx, lessThan(size.width / 4));
        expect(sourceCenter.dx, greaterThan(size.width * 3 / 4));
        final statusBar = find.byKey(const ValueKey('home-hero-status-bar'));
        expect(
          tester
              .widget<AnnotatedRegion<SystemUiOverlayStyle>>(statusBar)
              .value
              .statusBarBrightness,
          Brightness.dark,
        );
        if (platform == TargetPlatform.android) {
          final overlay = tester
              .widget<AnnotatedRegion<SystemUiOverlayStyle>>(statusBar)
              .value;
          expect(overlay.statusBarColor, Colors.transparent);
          expect(overlay.statusBarIconBrightness, Brightness.light);
          expect(overlay.systemStatusBarContrastEnforced, isFalse);
        }
        final statusBackdrop = find.descendant(
          of: statusBar,
          matching: find.byType(ColoredBox),
        );
        expect(tester.getSize(statusBackdrop).height, statusBarHeight);
        expect(tester.widget<ColoredBox>(statusBackdrop).color.a, 0);
        await tester.drag(carousel, Offset(-size.width * 0.67, 0));
        await tester.pumpAndSettle();
        final secondPage = find.bySemanticsLabel('第 2 张，共 2 张');
        expect(secondPage, findsOneWidget);
        expect(find.text('这部电影的故事。'), findsOneWidget);

        if (isTablet) {
          tester.view.physicalSize = const Size(570, 834);
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(carousel).dy, greaterThan(statusBarHeight));
          expect(secondPage, findsOneWidget);
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(carousel), Offset.zero);
          expect(secondPage, findsOneWidget);
        }

        final scroll = tester.widget<CustomScrollView>(
          find.byType(CustomScrollView),
        );
        final heroHeight = tester.getSize(carousel).height;
        scroll.controller!.jumpTo(heroHeight - statusBarHeight - 12);
        await tester.pumpAndSettle();
        expect(tester.widget<ColoredBox>(statusBackdrop).color.a, 0);
        scroll.controller!.jumpTo(700);
        await tester.pumpAndSettle();
        final category = find.byType(HomeCategoryHeader);
        expect(tester.getTopLeft(category).dy, closeTo(statusBarHeight, 0.1));
        expect(intro.hitTestable(), findsNothing);
        expect(edge, findsNothing);
        expect(tester.widget<HomeCategoryHeader>(category).opaque, isTrue);
        expect(tester.widget<ColoredBox>(statusBackdrop).color.a, 1);
        expect(
          tester
              .widget<AnnotatedRegion<SystemUiOverlayStyle>>(statusBar)
              .value
              .statusBarBrightness,
          Brightness.light,
        );
      } else {
        expect(tester.getTopLeft(carousel).dy, greaterThan(statusBarHeight));
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
    });
  }

  for (final sidebarWidth in [0.0, 56.0]) {
    testWidgets(
      'missing artwork keeps two poster cards with sidebar $sidebarWidth',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final json = discoveryFixture();
        for (final item in (json['items'] as Map).values) {
          item['posterUrl'] = null;
          item['matchStatus'] = 'pending';
        }
        var requests = 0;
        final controller = DiscoveryFeedController(
          HomeDiscoveryRepository(
            client: MockClient((_) async {
              requests++;
              return http.Response('', 503);
            }),
          ),
          clock: () => DateTime.utc(2026, 11, 13),
        )..bundle = HomeDiscoveryBundle.fromJson(json);
        final scroll = ScrollController();
        HomeDiscoveryItem? opened;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HomeDiscoveryBody(
                controller: controller,
                headerSlivers: const [],
                scrollController: scroll,
                sidebarWidth: sidebarWidth,
                onTap: (item) => opened = item,
              ),
            ),
          ),
        );
        final first = find.byKey(
          const ValueKey('discovery-poster-placeholder-douban:1'),
        );
        final second = find.byKey(
          const ValueKey('discovery-poster-placeholder-douban:2'),
        );
        final firstRect = tester.getRect(first);
        final secondRect = tester.getRect(second);
        expect(firstRect.left, sidebarWidth + 16);
        expect(firstRect.top, secondRect.top);
        expect(secondRect.left - firstRect.right, closeTo(12, 0.1));
        expect(firstRect.width / firstRect.height, closeTo(4 / 5, 0.01));
        expect(find.text('暂无海报'), findsNWidgets(2));
        expect(find.text('国产剧 · 豆瓣 暂无评分'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('discovery-douban:1')));
        expect(opened?.id, 'douban:1');
        expect(requests, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
        scroll.dispose();
      },
    );
  }
  for (final season in [1, 2]) {
    testWidgets(
      'banner opens or confirms the actual source candidate for season $season',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final source = VodSource(
          id: 'jszy',
          name: '极速资源',
          baseUri: Uri.parse('https://s.test'),
          adapterType: 'test',
        );
        final pending = Completer<VideoPage>();
        final adapter = _Adapter(searchResult: pending.future);
        final json = discoveryFixture(
          fetchedAt: DateTime.now().toUtc().toIso8601String(),
        );
        json['items']['douban:1'].addAll({
          'title': '今天是太阳雨',
          'seasonNumber': season,
        });
        final container = ProviderContainer(
          overrides: [
            vodSourceRegistryProvider.overrideWith(
              (_) async => VodSourceRegistry([source], {'test': adapter}),
            ),
            homeDiscoveryRepositoryProvider.overrideWith(
              (_) => HomeDiscoveryRepository(
                client: MockClient(
                  (_) async =>
                      http.Response.bytes(utf8.encode(jsonEncode(json)), 200),
                ),
              ),
            ),
          ],
        );
        await container.read(vodSourceRegistryProvider.future);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: Scaffold(body: HomePage())),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(PageView));
        final progress = find.text('正在极速资源查找《今天是太阳雨》');
        await tester.pump(const Duration(milliseconds: 399));
        expect(progress, findsNothing);
        if (season == 2) {
          await tester.pump(const Duration(milliseconds: 1));
          expect(progress, findsOneWidget);
        }
        const video = Video(
          id: '157175',
          sourceId: 'jszy',
          title: '今天是太阳雨',
          category: '内地剧',
          year: '2026',
          remarks: '第24集已完结',
        );
        pending.complete(
          const VideoPage(items: [video], page: 1, pageCount: 1),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(progress, findsNothing);
        if (season == 2) {
          expect(find.text('极速资源未标注季号，请确认作品'), findsOneWidget);
          await tester.tap(find.text('2026 · 内地剧 · 第24集已完结'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
        }
        expect(
          tester
              .widget<VideoDetailPage>(find.byType(VideoDetailPage))
              .video
              .globalId,
          'jszy:157175',
        );
        expect(adapter.searches, 1);
        await tester.pumpWidget(const SizedBox());
        container.dispose();
      },
    );
  }
  testWidgets('large text and an open sidebar reflow without overflowing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final json = discoveryFixture();
    json['items']['douban:1']['posterUrl'] = null;
    json['items']['douban:2']['posterUrl'] = null;
    final controller = DiscoveryFeedController(
      HomeDiscoveryRepository(
        client: MockClient((_) async => http.Response('', 503)),
      ),
      clock: () => DateTime.utc(2026, 11, 13),
    )..bundle = HomeDiscoveryBundle.fromJson(json);
    final scroll = ScrollController();
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 844),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: HomeDiscoveryBody(
              controller: controller,
              headerSlivers: const [],
              scrollController: scroll,
              sidebarWidth: 104,
              onTap: (_) {},
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(DiscoveryVideoCard).first).width,
      closeTo(184, 0.1),
    );
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    scroll.dispose();
  });
  testWidgets(
    'nonsearchable source browses independent metadata with no VOD search',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final source = VodSource(
        id: 's',
        name: '测试源',
        baseUri: Uri.parse('https://s.test'),
        adapterType: 'test',
        search: false,
      );
      final adapter = _Adapter();
      final container = ProviderContainer(
        overrides: [
          vodSourceRegistryProvider.overrideWith(
            (_) async => VodSourceRegistry([source], {'test': adapter}),
          ),
          homeDiscoveryRepositoryProvider.overrideWith(
            (_) => HomeDiscoveryRepository(
              client: MockClient(
                (_) async => http.Response(
                  jsonEncode(
                    discoveryFixture(
                      fetchedAt: DateTime.now().toUtc().toIso8601String(),
                    ),
                  ),
                  200,
                  headers: {'content-type': 'application/json; charset=utf-8'},
                ),
              ),
            ),
          ),
        ],
      );
      await container.read(vodSourceRegistryProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: HomePage())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(PageView), findsOneWidget);
      expect(find.text('首页轮播'), findsNothing);
      expect(find.widgetWithText(TextButton, '豆瓣热门'), findsNothing);
      final filter = find.byKey(const ValueKey('home-filter-button'));
      await tester.tap(filter);
      await tester.pumpAndSettle();
      final douban = find.widgetWithText(ListTile, '豆瓣热门');
      await tester.ensureVisible(douban);
      await tester.tap(douban);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, '豆瓣热门'), findsOneWidget);
      await tester.tap(filter);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ChoiceChip, '国产剧'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '综艺'), findsOneWidget);
      expect(find.text('示例剧 · 第2季'), findsOneWidget);
      expect(find.text('示例电影'), findsOneWidget);
      expect(adapter.searches, 0);
      final card = find.byKey(const ValueKey('discovery-douban:1'));
      final originalLeft = tester.getRect(card).left;
      await tester.tap(find.byKey(const ValueKey('home-filter-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-filter-sidebar')), findsOneWidget);
      expect(tester.getRect(card).left, greaterThan(originalLeft));
      await tester.tap(find.widgetWithText(ChoiceChip, '电影'));
      await tester.pumpAndSettle();
      expect(find.text('示例剧 · 第2季'), findsNothing);
      expect(find.text('示例电影'), findsOneWidget);
      expect(adapter.searches, 0);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
    },
  );
}

class _Adapter implements VodSourceAdapter {
  _Adapter({this.videoCount = 1, this.searchResult});
  final Future<VideoPage>? searchResult;

  final int videoCount;
  int searches = 0;
  @override
  String get adapterType => 'test';
  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    if (keyword != null) {
      searches++;
      if (searchResult != null) return searchResult!;
    }
    return VideoPage(
      items: [
        for (var index = 0; index < videoCount; index++)
          Video(id: 'demo-$index', sourceId: source.id, title: '演示视频'),
      ],
      page: 1,
      pageCount: 1,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

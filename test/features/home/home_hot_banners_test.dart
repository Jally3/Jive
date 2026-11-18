import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/domain/home_discovery.dart';
import 'package:jive/features/home/widgets/home_hot_banners.dart';
import '../../fixtures/home_discovery_fixture.dart';

Finder currentSlide(int number, {bool skipOffstage = true}) =>
    find.byWidgetPredicate(
      (widget) =>
          widget is Semantics && widget.properties.label == '第 $number 张，共 2 张',
      skipOffstage: skipOffstage,
    );

void main() {
  // Timer tests use immediately resolved placeholders; image loading has its own lifecycle.
  final fixtureWithoutImages = discoveryFixture();
  for (final item in (fixtureWithoutImages['items'] as Map).values) {
    item['posterUrl'] = null;
    item['backdropUrl'] = null;
  }
  final items = HomeDiscoveryBundle.fromJson(
    fixtureWithoutImages,
  ).items.values.toList();
  Widget host({
    required List<HomeDiscoveryItem> data,
    bool active = true,
    bool reduced = false,
    TextScaler textScaler = TextScaler.noScaling,
  }) => ProviderScope(
    child: MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(800, 600),
          disableAnimations: reduced,
          textScaler: textScaler,
        ),
        child: Scaffold(
          body: SingleChildScrollView(
            child: HomeHotBanners(items: data, active: active, onTap: (_) {}),
          ),
        ),
      ),
    ),
  );
  testWidgets('eight ranked cards wrap without displaying ranking copy', (
    tester,
  ) async {
    final ranked = List.generate(
      8,
      (i) => HomeDiscoveryItem.fromHotJson({
        'id': 'tmdb:movie:${900 + i}',
        'title': '榜外电影$i',
        'mediaType': 'movie',
        'contentType': 'movie',
        'year': 2026,
        'seasonNumber': null,
        'aliases': <String>[],
        'doubanId': null,
        'backdropUrl': 'https://image.tmdb.org/t/p/w1280/native.jpg',
        'imageSource': 'tmdb',
        'mappingVerifiedAt': '2026-11-13T00:00:00Z',
        'staleAt': '2026-11-14T16:00:00Z',
        'expiresAt': '2026-11-15T16:00:00Z',
        'ranking': {
          'sourceName': '官方榜',
          'rank': i + 1,
          'windowStart': '2026-11-12',
          'windowEnd': '2026-11-12',
        },
      }, stale: true),
    );
    await tester.pumpWidget(host(data: ranked, active: false, reduced: true));
    expect(find.textContaining('官方榜'), findsNothing);
    await tester.drag(find.byType(PageView), const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('第 8 张，共 8 张'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('第 1 张，共 8 张'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'narrow carousel shows only dots at the bottom right and hides credits',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        host(data: items, reduced: true, textScaler: TextScaler.linear(2)),
      );

      expect(find.textContaining('名单来源'), findsNothing);
      expect(find.textContaining('图片：'), findsNothing);
      expect(find.textContaining('not endorsed'), findsNothing);
      final artwork = tester.getRect(find.byType(PageView));
      final indicator = tester.getRect(currentSlide(1));
      expect(artwork.contains(indicator.center), isTrue);
      expect(indicator.center.dx, greaterThan(artwork.center.dx));
      expect(indicator.center.dy, greaterThan(artwork.center.dy));
      expect(find.text('1 / 2'), findsNothing);
      expect(find.byTooltip('上一部'), findsNothing);
      expect(find.byTooltip('下一部'), findsNothing);

      await tester.dragFrom(indicator.center, const Offset(-200, 0));
      await tester.pumpAndSettle();
      expect(currentSlide(2), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('filters season suffixes while preserving the title formatting', (
    tester,
  ) async {
    for (final (original, title) in [
      ('现在就出发 第二季', '现在就出发'),
      ('Hello World (Season 2)', 'Hello World'),
      ('今天是太阳雨 · 第１季', '今天是太阳雨'),
      ('第一季的故事', '第一季的故事'),
      ('第一季', '第一季'),
    ]) {
      final fixture = discoveryFixture();
      fixture['items']['douban:1']['title'] = original;
      final item = HomeDiscoveryBundle.fromJson(fixture).items.values.first;
      await tester.pumpWidget(host(data: [item]));

      expect(find.text(title), findsOneWidget);
    }
  });

  testWidgets(
    'long overviews remain bounded on a narrow carousel with large text',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final json =
          discoveryFixture()['items']['douban:1'] as Map<String, dynamic>;
      json['title'] = '很长的节目标题第四季新的故事继续发生';
      json['overview'] = List.filled(100, '朋友们踏上新的旅程。').join();
      json['overviewScope'] = 'series';
      await tester.pumpWidget(
        host(
          data: [HomeDiscoveryItem.fromJson(json)],
          active: false,
          textScaler: TextScaler.linear(2),
        ),
      );
      final description = tester.widget<Text>(
        find.byKey(const ValueKey('discovery-overview-douban:1')),
      );
      expect(description.maxLines, 2);
      expect(description.overflow, TextOverflow.ellipsis);
      expect(description.data, startsWith('系列介绍：'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shows the overview beneath the title without ranking or rating',
    (tester) async {
      final fixture = discoveryFixture();
      final data = fixture['items']['douban:1'];
      data['doubanRating'] = 8.0;
      data['overview'] = '一群朋友踏上了一段旅程。';
      final item = HomeDiscoveryItem.fromJson(
        data,
        ranking: {
          'sourceName': '豆瓣热门',
          'scopeLabel': '最近热门剧集 · 国产剧',
          'metric': 'douban_hot_order',
        },
        rankingStale: true,
      );
      await tester.pumpWidget(host(data: [item, items.last], active: false));

      final title = tester.getRect(find.text('示例剧'));
      expect(find.textContaining('8.0'), findsNothing);
      expect(find.text('一群朋友踏上了一段旅程。'), findsOneWidget);
      final overview = tester.getRect(find.text('一群朋友踏上了一段旅程。'));
      expect(overview.top, greaterThan(title.bottom));
      expect(overview.left, title.left);
      expect(find.textContaining('最近热门剧集'), findsNothing);
      final artwork = tester.getRect(find.byType(PageView));
      expect(title.left - artwork.left, lessThanOrEqualTo(18));
      expect(artwork.bottom - overview.bottom, lessThanOrEqualTo(18));
    },
  );

  testWidgets('zero hides and one remains static without timer', (
    tester,
  ) async {
    await tester.pumpWidget(host(data: []));
    expect(find.text('首页轮播'), findsNothing);
    await tester.pumpWidget(host(data: [items.first]));
    await tester.pump(const Duration(seconds: 12));
    expect(find.text(items.first.title), findsOneWidget);
    expect(find.byType(PageView), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'advances after six seconds and resumes ten seconds after a swipe',
    (tester) async {
      await tester.pumpWidget(host(data: items));
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(currentSlide(2), findsOneWidget);
      await tester.drag(find.byType(PageView), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(currentSlide(1), findsOneWidget);
      await tester.pump(const Duration(seconds: 9));
      expect(currentSlide(1), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(currentSlide(2), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('swipes wrap in both directions and keep the dots in sync', (
    tester,
  ) async {
    await tester.pumpWidget(host(data: items, active: false));
    final carousel = find.byType(PageView);
    for (final (offset, slide) in [
      (500.0, 2),
      (-500.0, 1),
      (-500.0, 2),
      (-500.0, 1),
    ]) {
      await tester.drag(carousel, Offset(offset, 0));
      await tester.pumpAndSettle();
      expect(currentSlide(slide), findsOneWidget);
      expect(find.text(items[slide - 1].title), findsOneWidget);
    }
  });

  testWidgets('autoplay keeps advancing after wrapping to the first slide', (
    tester,
  ) async {
    await tester.pumpWidget(host(data: items));
    for (final slide in [2, 1, 2]) {
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(currentSlide(slide), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('inactive and reduced motion stop; activation restarts', (
    tester,
  ) async {
    await tester.pumpWidget(host(data: items, active: false));
    await tester.pump(const Duration(seconds: 12));
    expect(currentSlide(1), findsOneWidget);
    await tester.pumpWidget(host(data: items, reduced: true));
    await tester.pump(const Duration(seconds: 12));
    expect(currentSlide(1), findsOneWidget);
    await tester.pumpWidget(host(data: items));
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(currentSlide(2), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('background suspends automatic advance', (tester) async {
    await tester.pumpWidget(host(data: items));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 12));
    expect(currentSlide(1), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(currentSlide(2), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('offscreen carousel stops until it returns to viewport', (
    tester,
  ) async {
    final scroll = ScrollController();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  HomeHotBanners(items: items, active: true, onTap: (_) {}),
                  const SizedBox(height: 1800),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    scroll.jumpTo(1000);
    await tester.pump(const Duration(seconds: 12));
    expect(currentSlide(1), findsOneWidget);
    scroll.jumpTo(0);
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(currentSlide(2), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    scroll.dispose();
  });
  testWidgets('route coverage pauses and return restarts the timer', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    final container = ProviderContainer();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorKey: navigator,
          navigatorObservers: [
            container.read(homeDiscoveryRouteObserverProvider),
          ],
          home: Scaffold(
            body: SingleChildScrollView(
              child: HomeHotBanners(items: items, active: true, onTap: (_) {}),
            ),
          ),
        ),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('详情'))),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 12));
    expect(currentSlide(1, skipOffstage: false), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(currentSlide(2), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:jive/domain/home_discovery.dart';
import 'package:jive/domain/video_search_target.dart';
import '../fixtures/home_discovery_fixture.dart';

void main() {
  test('overview is optional and whitespace-only text is omitted', () {
    final json = discoveryFixture();
    expect(
      HomeDiscoveryBundle.fromJson(json).items['douban:1']!.overview,
      isNull,
    );
    json['items']['douban:1']['overview'] = '  ';
    expect(
      HomeDiscoveryBundle.fromJson(json).items['douban:1']!.overview,
      isNull,
    );
    json['items']['douban:1']['overview'] = '本季的故事。';
    json['items']['douban:1']['overviewScope'] = 'season';
    final item = HomeDiscoveryBundle.fromJson(json).items['douban:1']!;
    expect(item.overview, '本季的故事。');
    expect(item.overviewScope, 'season');
  });
  test(
    'hot source metadata preserves cached lists and expires legacy banners after 72 hours',
    () {
      final json = discoveryFixture();
      for (final category in (json['categories'] as Map).values) {
        category['sourceKind'] = 'recent_hot';
        category['scopeLabel'] = '热门电影 · 全部地区';
      }
      final bundle = HomeDiscoveryBundle.fromJson(json);
      expect(bundle.categories['movie']!.sourceLabel, '豆瓣热门');
      final later = DateTime.utc(2026, 11, 16);
      expect(bundle.visibleAt(later).banners, isEmpty);
      expect(bundle.visibleAt(later).itemsFor(DiscoveryScope.all), isNotEmpty);
      expect(
        HomeDiscoveryBundle.fromJson(
          discoveryFixture(),
        ).categories['movie']!.sourceLabel,
        '豆瓣推荐',
      );
    },
  );

  test(
    'Douban hot labels do not invent a statistics window or play-volume ranking',
    () {
      final item = HomeDiscoveryItem.fromHotJson({
        'id': 'tmdb:tv:123:s4',
        'doubanId': '37816990',
        'title': '现在就出发 第四季',
        'mediaType': 'tv',
        'contentType': 'variety',
        'seasonNumber': 4,
        'year': 2026,
        'aliases': <String>[],
        'doubanRating': 8.0,
        'backdropUrl': 'https://image.tmdb.org/t/p/w1280/art.jpg',
        'imageSource': 'tmdb',
        'mappingVerifiedAt': '2026-11-13T00:00:00Z',
        'staleAt': '2026-11-14T12:00:00Z',
        'expiresAt': '2026-11-16T00:00:00Z',
        'ranking': {
          'sourceName': '豆瓣热门',
          'scopeLabel': '最近热门综艺 · 国内',
          'metric': 'douban_hot_order',
          'rank': 2,
          'fetchedAt': '2026-11-13T00:00:00Z',
          'windowStart': null,
          'windowEnd': null,
        },
      }, stale: true);
      expect(item.rankingLabel, '更新延迟 · 豆瓣热门 · 最近热门综艺 · 国内');
      expect(item.doubanRating, 8.0);
      expect(item.seasonNumber, 4);
    },
  );
  test('nullable metadata and source order remain readable', () {
    final json = discoveryFixture();
    json['items']['douban:1']['year'] = null;
    json['items']['douban:1']['matchStatus'] = 'pending';
    json['items']['douban:1']['posterUrl'] = null;
    final bundle = HomeDiscoveryBundle.fromJson(json);
    final view = bundle.visibleAt(DateTime.utc(2026, 11, 13));
    expect(view.itemsFor(DiscoveryScope.all).map((e) => e.id), [
      'douban:1',
      'douban:2',
    ]);
    expect(view.banners.map((e) => e.id), ['douban:2']);
    expect(bundle.items['douban:1']!.year, isNull);
  });
  test('rejects unknown schema and dangling references', () {
    expect(
      () => HomeDiscoveryBundle.fromJson(
        discoveryFixture()..['schemaVersion'] = 2,
      ),
      throwsFormatException,
    );
    expect(
      () => HomeDiscoveryBundle.fromJson(
        discoveryFixture()..['bannerItemIds'] = ['missing'],
      ),
      throwsFormatException,
    );
  });
  test('staleness and expiry use source time even after a rebuild', () {
    final bundle = HomeDiscoveryBundle.fromJson(discoveryFixture());
    expect(
      bundle.categories['movie']!.isStale(DateTime.utc(2026, 11, 14, 12)),
      isTrue,
    );
    expect(bundle.visibleAt(DateTime.utc(2026, 11, 20)).banners, isEmpty);
    expect(
      bundle.visibleAt(DateTime.utc(2026, 11, 20)).itemsFor(DiscoveryScope.all),
      isEmpty,
    );
  });
  test(
    'expires categories independently and deduplicates all by Douban ID',
    () {
      final json = discoveryFixture();
      json['categories']['movie']['listFetchedAt'] = '2026-11-01T00:00:00Z';
      json['categories']['variety']['itemIds'] = ['douban:1'];
      final view = HomeDiscoveryBundle.fromJson(
        json,
      ).visibleAt(DateTime.utc(2026, 11, 13));
      expect(view.itemsFor(DiscoveryScope.all).map((e) => e.id), ['douban:1']);
      expect(view.banners.map((e) => e.id), ['douban:1']);
    },
  );
  test('never uses Douban original images', () {
    final json = discoveryFixture();
    json['items']['douban:1']['posterUrl'] = 'https://img9.doubanio.com/a.jpg';
    expect(
      HomeDiscoveryBundle.fromJson(json).items['douban:1']!.posterUrl,
      isNull,
    );
  });
  test(
    'independent hot feed supports eight external identities and explicit empty',
    () {
      final json = discoveryFixture();
      json['bannerFeed'] = {
        'limit': 8,
        'items': List.generate(
          8,
          (i) => {
            'id': i < 6
                ? 'tmdb:tv:${900 + i}:s${i < 4 ? 1 : 2}'
                : 'tmdb:movie:${900 + i}',
            'title': '榜外电影$i',
            'mediaType': i < 6 ? 'tv' : 'movie',
            'contentType': i < 4
                ? 'domestic_tv'
                : i < 6
                ? 'variety'
                : 'movie',
            'year': 2026,
            'seasonNumber': i < 6 ? (i < 4 ? 1 : 2) : null,
            'aliases': <String>[],
            'doubanId': null,
            'backdropUrl': 'https://image.tmdb.org/t/p/w1280/native.jpg',
            'imageSource': 'tmdb',
            'mappingVerifiedAt': '2026-11-13T00:00:00Z',
            'staleAt': '2026-11-14T16:00:00Z',
            'expiresAt': '2026-11-15T16:00:00Z',
            'ranking': {
              'sourceName': '官方榜',
              'sourceUrl': 'https://source.example/rank',
              'scopeLabel': '网播电影正片',
              'rank': i + 1,
              'metric': 'effective_full_episode_plays',
              'windowStart': '2026-11-12',
              'windowEnd': '2026-11-12',
            },
          },
        ),
      };
      final bundle = HomeDiscoveryBundle.fromJson(json);
      expect(bundle.visibleAt(DateTime.utc(2026, 11, 13)).banners.length, 8);
      expect(
        bundle.visibleAt(DateTime.utc(2026, 11, 13)).banners.first.id,
        'tmdb:tv:900:s1',
      );
      expect(bundle.visibleAt(DateTime.utc(2026, 11, 15, 16)).banners, isEmpty);
      expect(
        bundle
            .visibleAt(DateTime.utc(2026, 11, 14, 16))
            .banners
            .first
            .rankingLabel,
        contains('旧数据'),
      );
      final target = VideoSearchTarget.fromDiscovery(
        bundle.bannerFeed!.items[4],
      );
      expect(target.latestSeasonNumber, 2);
      expect(target.category, 'variety');
      expect(target.year, '2026');
      json['bannerFeed'] = {'limit': 6, 'items': <Map<String, dynamic>>[]};
      expect(
        HomeDiscoveryBundle.fromJson(
          json,
        ).visibleAt(DateTime.utc(2026, 11, 13)).banners,
        isEmpty,
      );
    },
  );
}

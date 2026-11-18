import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/content/cross_source_search_service.dart';
import 'package:jive/data/content/video_matcher.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/home_discovery.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/video_search_target.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/home/support/discovery_item_opener.dart';
import '../../fixtures/home_discovery_fixture.dart';

void main() {
  const matcher = VideoMatcher();
  final item = HomeDiscoveryBundle.fromJson(
    discoveryFixture(),
  ).items['douban:1']!;
  final target = VideoSearchTarget.fromDiscovery(item);
  test(
    'explicit identity accepts equivalent season but rejects another season',
    () {
      expect(
        matcher.matchTarget(target, const [
          Video(id: '2', title: '示例剧 第2季', category: '电视剧', year: '2020'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
      expect(
        matcher.matchTarget(target, const [
          Video(id: '1', title: '示例剧 第一季', category: '电视剧', year: '2026'),
        ]).outcome,
        VideoMatchOutcome.notFound,
      );
      expect(
        matcher.matchTarget(target, const [
          Video(id: '2', title: '示例剧 第二季', year: '2026'),
        ]).outcome,
        VideoMatchOutcome.ambiguous,
      );
    },
  );
  test(
    'missing candidate year is allowed but conflicting alias seasons are rejected',
    () {
      expect(
        matcher.matchTarget(target, const [
          Video(id: '2', title: '示例剧 第二季', category: '电视剧'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
      final json = discoveryFixture();
      json['items']['douban:1']['aliases'] = ['另一名称 第一季'];
      final aliased = VideoSearchTarget.fromDiscovery(
        HomeDiscoveryBundle.fromJson(json).items['douban:1']!,
      );
      expect(
        matcher.matchTarget(aliased, const [
          Video(id: '2', title: '另一名称 第二季', category: '电视剧', year: '2026'),
        ]).outcome,
        VideoMatchOutcome.notFound,
      );
    },
  );
  test(
    'missing year allows exact season while an unknown season never picks a later season',
    () {
      for (final field in ['year', 'seasonNumber']) {
        final json = discoveryFixture();
        json['items']['douban:1'][field] = null;
        final incomplete = VideoSearchTarget.fromDiscovery(
          HomeDiscoveryBundle.fromJson(json).items['douban:1']!,
        );
        expect(
          matcher.matchTarget(incomplete, const [
            Video(id: '2', title: '示例剧 第二季', category: '电视剧', year: '2026'),
          ]).outcome,
          field == 'year'
              ? VideoMatchOutcome.matched
              : VideoMatchOutcome.ambiguous,
        );
      }
    },
  );
  for (final (title, category) in const [('今天是太阳雨', '国产剧'), ('后会友期', '大陆综艺')]) {
    test(
      'pending discovery $title opens its unique source candidate ($category)',
      () async {
        final json = discoveryFixture();
        json['items']['douban:1'].addAll({
          'title': title,
          'year': null,
          'seasonNumber': null,
          'matchStatus': 'pending',
        });
        final discovery = HomeDiscoveryBundle.fromJson(json).items['douban:1']!;
        final source = VodSource(
          id: 's',
          name: 's',
          baseUri: Uri.parse('https://s.test'),
          adapterType: 'test',
        );
        final repository = _Repository();
        final opener = DiscoveryItemOpener(
          CrossSourceSearchService(
            repository: repository,
            registry: VodSourceRegistry([source], const {}),
          ),
        );
        final opening = opener.open(discovery, source);
        repository.result.complete(
          VideoPage(
            page: 1,
            pageCount: 1,
            items: [
              Video(
                id: 'real',
                sourceId: 's',
                title: title,
                category: category,
                remarks: '已完结',
              ),
            ],
          ),
        );
        final result = await opening;
        expect(result?.status, CrossSourceSearchStatus.matched);
        expect(result?.candidate?.globalId, 's:real');
        expect(repository.calls, 1);
      },
    );
  }
  test('movie requires exact year; multiple identities remain ambiguous', () {
    final movie = VideoSearchTarget.fromDiscovery(
      HomeDiscoveryBundle.fromJson(discoveryFixture()).items['douban:2']!,
    );
    expect(
      matcher.matchTarget(movie, const [
        Video(id: 'old', title: '示例电影', category: '电影', year: '2025'),
      ]).outcome,
      VideoMatchOutcome.notFound,
    );
    expect(
      matcher.matchTarget(movie, const [
        Video(id: 'a', title: '示例电影', category: '电影', year: '2026'),
        Video(id: 'b', title: '示例电影', category: '电影', year: '2026'),
      ]).outcome,
      VideoMatchOutcome.ambiguous,
    );
  });
  test(
    'deduplicates in-flight clicks; source change cancels old result',
    () async {
      final source = VodSource(
        id: 's',
        name: 's',
        baseUri: Uri.parse('https://s.test'),
        adapterType: 'test',
      );
      final repository = _Repository();
      final service = CrossSourceSearchService(
        repository: repository,
        registry: VodSourceRegistry([source], const {}),
      );
      final opener = DiscoveryItemOpener(service);
      final first = opener.open(item, source);
      final second = opener.open(item, source);
      expect(repository.calls, 1);
      opener.cancel();
      repository.result.complete(
        const VideoPage(
          page: 1,
          pageCount: 1,
          items: [
            Video(id: 'real', title: '示例剧 第二季', category: '电视剧', sourceId: 's'),
          ],
        ),
      );
      expect(await first, isNull);
      expect(await second, isNull);
      expect(repository.calls, 1);
    },
  );
  test('nonsearchable source causes no VOD request', () async {
    final source = VodSource(
      id: 's',
      name: 's',
      baseUri: Uri.parse('https://s.test'),
      adapterType: 'test',
      search: false,
    );
    final repository = _Repository();
    final opener = DiscoveryItemOpener(
      CrossSourceSearchService(
        repository: repository,
        registry: VodSourceRegistry([source], const {}),
      ),
    );
    await opener.open(item, source);
    expect(repository.calls, 0);
  });
}

class _Repository implements VideoRepository {
  int calls = 0;
  final result = Completer<VideoPage>();
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) {
    calls++;
    return result.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

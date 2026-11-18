import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/content/video_matcher.dart';
import 'package:jive/domain/tmdb_catalog.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/video_search_target.dart';

void main() {
  const matcher = VideoMatcher();
  const target = VideoSearchTarget(
    title: '今天是太阳雨',
    mediaType: TmdbMediaType.tv,
    category: 'domestic_tv',
    requireExactIdentity: true,
  );
  VideoMatchResult match(List<Video> items) =>
      matcher.matchTarget(target, items);
  test(
    'first-season inference requires one complete same-year TV identity',
    () {
      const firstSeason = VideoSearchTarget(
        title: '今天是太阳雨',
        year: '2026',
        mediaType: TmdbMediaType.tv,
        latestSeasonNumber: 1,
        requireExactIdentity: true,
      );
      const video = Video(
        id: '1',
        title: '今天是太阳雨',
        category: '内地剧',
        year: '2026',
      );
      expect(
        matcher.matchTarget(firstSeason, [video]).outcome,
        VideoMatchOutcome.matched,
      );
      for (final rows in [
        [
          video,
          const Video(id: '2', title: '今天是太阳雨', category: '内地剧', year: '2026'),
        ],
        [video.copyWith(year: '')],
        [video.copyWith(year: '2025')],
        [video.copyWith(category: '电影')],
      ]) {
        expect(matcher.matchTarget(firstSeason, rows).match, isNull);
      }
      expect(
        matcher.matchDiscoveryTarget(firstSeason, [
          video,
        ], completeResults: false).match,
        isNull,
      );
    },
  );
  test(
    'unique exact title tolerates missing target and candidate year and season',
    () {
      expect(
        match(const [
          Video(id: 'one', title: '今天是太阳雨', category: '国产剧'),
        ]).match?.video.id,
        'one',
      );
      expect(
        match(const [
          Video(id: 'one', title: '今天是太阳雨', category: '国产剧', year: '2026'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
    },
  );
  test(
    'normalizes width, whitespace and quality without accepting partial titles',
    () {
      expect(
        match(const [
          Video(id: 'one', title: '今天 是太阳雨 HD', category: '国产剧'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
      expect(
        match(const [
          Video(id: 'one', title: '今天是太阳雨幕后花絮', category: '国产剧'),
        ]).outcome,
        VideoMatchOutcome.notFound,
      );
    },
  );
  test('one exact title can be chosen from unrelated search results', () {
    expect(
      match(const [
        Video(id: 'other', title: '太阳雨', category: '国产剧'),
        Video(id: 'one', title: '今天是太阳雨', category: '国产剧'),
      ]).match?.video.id,
      'one',
    );
  });
  test(
    'same-name remakes and duplicates with different IDs remain ambiguous',
    () {
      expect(
        match(const [
          Video(id: 'old', title: '今天是太阳雨', category: '国产剧', year: '2000'),
          Video(id: 'new', title: '今天是太阳雨', category: '国产剧', year: '2026'),
        ]).outcome,
        VideoMatchOutcome.ambiguous,
      );
      expect(
        match(const [
          Video(id: 'one', title: '今天是太阳雨', category: '国产剧'),
          Video(id: 'two', title: '今天是太阳雨', category: '国产剧'),
        ]).outcome,
        VideoMatchOutcome.ambiguous,
      );
    },
  );
  test(
    'repeated rows for the same source identity do not create ambiguity',
    () {
      expect(
        match(const [
          Video(id: 'one', title: '今天是太阳雨', category: '国产剧'),
          Video(id: 'one', title: '今天是太阳雨', category: '国产剧'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
    },
  );
  test(
    'unknown season never chooses a later season or chooses among multiple seasons',
    () {
      expect(
        match(const [
          Video(id: 'two', title: '今天是太阳雨 第二季', category: '国产剧'),
        ]).outcome,
        VideoMatchOutcome.ambiguous,
      );
      expect(
        match(const [
          Video(id: 'one', title: '今天是太阳雨', category: '国产剧'),
          Video(id: 'two', title: '今天是太阳雨 第二季', category: '国产剧'),
        ]).outcome,
        VideoMatchOutcome.ambiguous,
      );
      expect(
        match(const [
          Video(id: 'one', title: '今天是太阳雨 第一季', category: '国产剧'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
    },
  );
  test(
    'incompatible media types are rejected while TV subcategories are advisory',
    () {
      expect(
        match(const [
          Video(id: 'movie', title: '今天是太阳雨', category: '剧情片'),
        ]).outcome,
        VideoMatchOutcome.notFound,
      );
      expect(
        match(const [
          Video(id: 'variety', title: '今天是太阳雨', category: '大陆综艺'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
      expect(
        match(const [Video(id: 'unknown', title: '今天是太阳雨')]).outcome,
        VideoMatchOutcome.ambiguous,
      );
    },
  );
  test(
    'Hou Hui You Qi matches a unique mainland variety result from a domestic TV list',
    () {
      const subject = VideoSearchTarget(
        title: '后会友期',
        mediaType: TmdbMediaType.tv,
        category: 'domestic_tv',
        requireExactIdentity: true,
      );
      expect(
        matcher
            .matchTarget(subject, const [
              Video(
                id: 'variety',
                title: '后会友期',
                category: '大陆综艺',
                remarks: '更新至20261117',
              ),
            ])
            .match
            ?.video
            .id,
        'variety',
      );
    },
  );
  test(
    'TV list category differences do not resolve multiple same-name candidates',
    () {
      expect(
        match(const [
          Video(id: 'drama', title: '今天是太阳雨', category: '国产剧'),
          Video(id: 'variety', title: '今天是太阳雨', category: '大陆综艺'),
        ]).outcome,
        VideoMatchOutcome.ambiguous,
      );
    },
  );
  test(
    'a variety list can match a unique TV candidate despite source taxonomy',
    () {
      const subject = VideoSearchTarget(
        title: '后会友期',
        mediaType: TmdbMediaType.tv,
        category: 'variety',
        requireExactIdentity: true,
      );
      expect(
        matcher.matchTarget(subject, const [
          Video(id: 'one', title: '后会友期', category: '国产剧'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
    },
  );
  test(
    'a missing list subcategory does not block a known compatible media type',
    () {
      const subject = VideoSearchTarget(
        title: '后会友期',
        mediaType: TmdbMediaType.tv,
        requireExactIdentity: true,
      );
      expect(
        matcher.matchTarget(subject, const [
          Video(id: 'one', title: '后会友期', category: '大陆综艺'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
    },
  );
  test('no search results is not found even with incomplete metadata', () {
    expect(match([]).outcome, VideoMatchOutcome.notFound);
  });
  test(
    'known year disambiguates remakes; explicit movie year conflict is rejected',
    () {
      const movie = VideoSearchTarget(
        title: '同名电影',
        category: 'movie',
        mediaType: TmdbMediaType.movie,
        year: '2026',
        requireExactIdentity: true,
      );
      expect(
        matcher
            .matchTarget(movie, const [
              Video(id: 'old', title: '同名电影', category: '剧情片', year: '2000'),
              Video(id: 'new', title: '同名电影', category: '剧情片', year: '2026'),
            ])
            .match
            ?.video
            .id,
        'new',
      );
      expect(
        matcher.matchTarget(movie, const [
          Video(id: 'old', title: '同名电影', category: '剧情片', year: '2000'),
        ]).outcome,
        VideoMatchOutcome.notFound,
      );
    },
  );
  test(
    'a movie also permits missing year when its exact title has one compatible result',
    () {
      const movie = VideoSearchTarget(
        title: '同名电影',
        category: 'movie',
        mediaType: TmdbMediaType.movie,
        requireExactIdentity: true,
      );
      expect(
        matcher.matchTarget(movie, const [
          Video(id: 'one', title: '同名电影', category: '动作片'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
      expect(
        matcher.matchTarget(movie, const [
          Video(id: 'tv', title: '同名电影', category: '国产剧'),
        ]).outcome,
        VideoMatchOutcome.notFound,
      );
    },
  );
  test('known single-season TV year rejects a conflicting year', () {
    const tv = VideoSearchTarget(
      title: '今天是太阳雨',
      category: 'domestic_tv',
      mediaType: TmdbMediaType.tv,
      year: '2026',
      requireExactIdentity: true,
    );
    expect(
      matcher.matchTarget(tv, const [
        Video(id: 'old', title: '今天是太阳雨', category: '国产剧', year: '2000'),
      ]).outcome,
      VideoMatchOutcome.notFound,
    );
    expect(
      matcher
          .matchTarget(tv, const [
            Video(id: 'unknown', title: '今天是太阳雨', category: '国产剧'),
            Video(id: 'new', title: '今天是太阳雨', category: '国产剧', year: '2026'),
          ])
          .match
          ?.video
          .id,
      'new',
    );
  });
  test(
    'variety without season matches unique exact title but never latest-season fallback',
    () {
      const variety = VideoSearchTarget(
        title: '出发吧',
        category: 'variety',
        mediaType: TmdbMediaType.tv,
        requireExactIdentity: true,
      );
      expect(
        matcher.matchTarget(variety, const [
          Video(id: 'one', title: '出发吧', category: '综艺'),
        ]).outcome,
        VideoMatchOutcome.matched,
      );
      expect(
        matcher.matchTarget(variety, const [
          Video(id: 'two', title: '出发吧 第二季', category: '综艺'),
        ]).outcome,
        VideoMatchOutcome.ambiguous,
      );
    },
  );
}

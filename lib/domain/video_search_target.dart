import 'search_identity.dart';
import 'home_discovery.dart';
import 'tmdb_catalog.dart';
import 'video.dart';

/// 跨来源检索使用的稳定目标，不依赖某个来源已经存在的 [VideoRef]。
class VideoSearchTarget {
  const VideoSearchTarget({
    required this.title,
    this.originalTitle = '',
    this.aliases = const [],
    this.year = '',
    this.category = '',
    this.mediaType,
    this.latestSeasonNumber,
    this.requireExactIdentity = false,
  });

  factory VideoSearchTarget.fromCatalog(TmdbCatalogItem item) =>
      VideoSearchTarget(
        title: item.localizedTitle,
        originalTitle: item.originalTitle,
        aliases: item.aliases,
        year: _year(item.releaseDate).isNotEmpty
            ? _year(item.releaseDate)
            : _year(item.sortDate),
        category: item.category,
        mediaType: item.mediaType,
        latestSeasonNumber: item.latestSeasonNumber,
      );

  factory VideoSearchTarget.fromVideo(Video video) => VideoSearchTarget(
    title: video.title,
    year: _year(video.year),
    category: _catalogCategory(video),
    mediaType: _inferMediaType(video),
    latestSeasonNumber: parseVideoSeasonNumber(video.title),
  );

  final String title;
  final String originalTitle;
  final List<String> aliases;
  final String year;
  final String category;
  final TmdbMediaType? mediaType;
  final int? latestSeasonNumber;

  /// Discovery requires an exact normalized title and compatible media type.
  /// Missing year/season is allowed when one candidate remains; known conflicts
  /// and unresolved later seasons still require manual confirmation.
  final bool requireExactIdentity;

  factory VideoSearchTarget.fromDiscovery(HomeDiscoveryItem item) =>
      VideoSearchTarget(
        title: item.title,
        aliases: item.aliases,
        year: item.year?.toString() ?? '',
        category: item.contentType == 'variety' ? 'variety' : item.contentType,
        mediaType: item.mediaType == 'movie'
            ? TmdbMediaType.movie
            : TmdbMediaType.tv,
        latestSeasonNumber:
            item.seasonNumber ?? parseVideoSeasonNumber(item.title),
        requireExactIdentity: true,
      );

  List<String> get searchQueries {
    final seen = <String>{};
    return [title, originalTitle, ...aliases]
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty && seen.add(value))
        .toList(growable: false);
  }
}

String _catalogCategory(Video video) {
  final value = '${video.category} ${video.remarks}'.toLowerCase();
  return RegExp(r'综艺|variety').hasMatch(value) ? 'variety' : '';
}

TmdbMediaType? _inferMediaType(Video video) {
  final value = '${video.category} ${video.remarks}'.toLowerCase();
  if (RegExp(r'电影|movie|剧场版').hasMatch(value)) {
    return TmdbMediaType.movie;
  }
  if (RegExp(r'电视剧|连续剧|番剧|综艺|tv|series').hasMatch(value)) {
    return TmdbMediaType.tv;
  }
  return null;
}

int? parseVideoSeasonNumber(String value) =>
    parseSearchTitle(value).seasonNumber;

String _year(String value) =>
    RegExp(r'(19|20)\d{2}').firstMatch(value)?.group(0) ?? '';

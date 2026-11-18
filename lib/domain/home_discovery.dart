/// Discovery identities are metadata; they never serve as VOD playback IDs.
enum DiscoveryScope {
  all('全部', null),
  domesticTv('国产剧', 'domestic_tv'),
  variety('综艺', 'variety'),
  movie('电影', 'movie');

  const DiscoveryScope(this.label, this.key);
  final String label;
  final String? key;
}

class HomeDiscoveryItem {
  HomeDiscoveryItem.fromJson(
    Map<String, dynamic> json, {
    String? targetId,
    this.ranking,
    this.staleAt,
    this.expiresAt,
    this.rawHot,
    this.rankingStale = false,
  }) : _targetId = targetId,
       doubanId = json['doubanId'] as String?,
       overview = _overview(json['overview']),
       overviewScope = json['overviewScope'] as String?,
       title = json['title'] as String,
       mediaType = json['mediaType'] as String,
       contentType = json['contentType'] as String,
       year = (json['year'] as num?)?.toInt(),
       seasonNumber = (json['seasonNumber'] as num?)?.toInt(),
       aliases = List<String>.unmodifiable((json['aliases'] as List?) ?? []),
       doubanRating = (json['doubanRating'] as num?)?.toDouble(),
       posterUrl = _image(json['posterUrl']),
       backdropUrl = _image(json['backdropUrl']),
       imageSource = json['imageSource'] as String?,
       matchStatus = json['matchStatus'] as String,
       mappingVerifiedAt = _date(json['mappingVerifiedAt']);
  final String? doubanId;
  final String? overview, overviewScope;
  final String title, mediaType, contentType, matchStatus;
  final String? _targetId;
  final Map<String, dynamic>? ranking;
  final Map<String, dynamic>? rawHot;
  final bool rankingStale;
  final DateTime? staleAt, expiresAt;
  factory HomeDiscoveryItem.fromHotJson(
    Map<String, dynamic> json, {
    bool stale = false,
  }) {
    final id = json['id'] as String;
    final target = RegExp(
      r'^tmdb:(movie|tv):([1-9]\d*)(?::s([1-9]\d*))?$',
    ).firstMatch(id);
    final mediaType = json['mediaType'];
    final backdrop = _image(json['backdropUrl']);
    final season = (json['seasonNumber'] as num?)?.toInt();
    if (target == null ||
        target.group(1) != mediaType ||
        (mediaType == 'tv' &&
            (target.group(3) == null ||
                int.parse(target.group(3)!) != season)) ||
        (mediaType == 'movie' && (target.group(3) != null || season != null)) ||
        !['domestic_tv', 'variety', 'movie'].contains(json['contentType']) ||
        backdrop == null ||
        !backdrop.startsWith('https://image.tmdb.org/t/p/w1280/') ||
        json['imageSource'] != 'tmdb' ||
        json['mappingVerifiedAt'] == null ||
        json['expiresAt'] == null ||
        json['staleAt'] == null ||
        json['ranking'] is! Map) {
      throw const FormatException('Invalid independent banner identity');
    }
    return HomeDiscoveryItem.fromJson(
      {
        ...json,
        'posterUrl': null,
        'doubanRating': json['doubanRating'],
        'matchStatus': 'confirmed',
      },
      targetId: id,
      rawHot: Map<String, dynamic>.unmodifiable(json),
      rankingStale: stale,
      ranking: Map<String, dynamic>.unmodifiable(json['ranking'] as Map),
      staleAt: DateTime.parse(json['staleAt'] as String),
      expiresAt: DateTime.parse(json['expiresAt'] as String),
    );
  }
  String get rankingLabel {
    final source = ranking?['sourceName'];
    if (source == null) return '豆瓣推荐';
    if (ranking?['metric'] == 'douban_hot_order') {
      final scope = ranking?['scopeLabel'] ?? '';
      return '${rankingStale ? '更新延迟 · ' : ''}$source · $scope';
    }
    final start = ranking?['windowStart'];
    final end = ranking?['windowEnd'];
    final period = end == null
        ? ''
        : start == end
        ? ' · $end 单日热播'
        : ' · $start—$end';
    return '${rankingStale ? '旧数据 · ' : ''}$source$period${ranking?['rank'] == null ? '' : ' · 第${ranking!['rank']}名'}';
  }

  final int? year, seasonNumber;
  final List<String> aliases;
  final double? doubanRating;
  final String? posterUrl, backdropUrl, imageSource;
  final DateTime? mappingVerifiedAt;
  String get id => _targetId ?? 'douban:$doubanId';
  String get label =>
      '$title${seasonNumber == null ? '' : ' · 第$seasonNumber季'}';
}

class DiscoveryCategory {
  DiscoveryCategory.fromJson(Map<String, dynamic> json)
    : sourceKind = json['sourceKind'] as String?,
      scopeLabel = json['scopeLabel'] as String?,
      itemIds = List<String>.unmodifiable(json['itemIds'] as List),
      listFetchedAt = _date(json['listFetchedAt']),
      staleAt = _date(json['staleAt']),
      hideAt = _date(json['hideAt']),
      stale = json['stale'] == true,
      unavailable = json['unavailable'] == true;
  final String? sourceKind, scopeLabel;
  String get sourceLabel => sourceKind == 'recent_hot' ? '豆瓣热门' : '豆瓣推荐';
  final List<String> itemIds;
  final DateTime? listFetchedAt, staleAt, hideAt;
  final bool stale, unavailable;
  DateTime? get staleDeadline => listFetchedAt?.add(const Duration(hours: 36));
  DateTime? get hideDeadline => listFetchedAt?.add(const Duration(days: 7));
  bool visible(DateTime now) =>
      !unavailable &&
      hideDeadline != null &&
      now.isBefore(hideDeadline!) &&
      (hideAt == null || now.isBefore(hideAt!));
  bool isStale(DateTime now) =>
      stale ||
      (staleDeadline != null && !now.isBefore(staleDeadline!)) ||
      (staleAt != null && !now.isBefore(staleAt!));
}

class HotBannerFeed {
  HotBannerFeed.fromJson(Map<String, dynamic> json)
    : limit = json['limit'] as int,
      items = List<HomeDiscoveryItem>.unmodifiable(
        (json['items'] as List).map(
          (item) => HomeDiscoveryItem.fromHotJson(
            Map<String, dynamic>.from(item as Map),
          ),
        ),
      ) {
    if (![6, 8].contains(limit) ||
        items.length > limit ||
        items.map((i) => i.id).toSet().length != items.length) {
      throw const FormatException('Invalid hot banner feed');
    }
  }
  final int limit;
  final List<HomeDiscoveryItem> items;
}

class HomeDiscoveryBundle {
  HomeDiscoveryBundle.fromJson(Map<String, dynamic> json)
    : raw = Map.unmodifiable(json) {
    if (json['schemaVersion'] != 1) {
      throw const FormatException('Unsupported discovery schema');
    }
    bannerFeed = json['bannerFeed'] == null
        ? null
        : HotBannerFeed.fromJson(
            Map<String, dynamic>.from(json['bannerFeed'] as Map),
          );
    revision = json['revision'] as String;
    generatedAt = DateTime.parse(json['generatedAt'] as String);
    items = Map.unmodifiable(
      (json['items'] as Map<String, dynamic>).map(
        (key, value) => MapEntry(
          key,
          HomeDiscoveryItem.fromJson(Map<String, dynamic>.from(value as Map)),
        ),
      ),
    );
    categories = Map.unmodifiable({
      for (final key in ['domestic_tv', 'variety', 'movie'])
        key: DiscoveryCategory.fromJson(
          Map<String, dynamic>.from((json['categories'] as Map)[key] as Map),
        ),
    });
    bannerItemIds = List<String>.unmodifiable(json['bannerItemIds'] as List);
    for (final entry in items.entries) {
      if (entry.key != entry.value.id ||
          !['movie', 'tv'].contains(entry.value.mediaType) ||
          !categories.containsKey(entry.value.contentType)) {
        throw const FormatException('Invalid discovery identity');
      }
    }
    for (final id in [
      ...bannerItemIds,
      ...categories.values.expand((c) => c.itemIds),
    ]) {
      if (!items.containsKey(id)) {
        throw const FormatException('Dangling discovery reference');
      }
    }
  }
  final Map<String, dynamic> raw;
  late final HotBannerFeed? bannerFeed;
  late final String revision;
  late final DateTime generatedAt;
  late final Map<String, HomeDiscoveryItem> items;
  late final Map<String, DiscoveryCategory> categories;
  late final List<String> bannerItemIds;
  HomeDiscoveryView visibleAt(DateTime now) => HomeDiscoveryView(this, now);
}

class HomeDiscoveryView {
  HomeDiscoveryView(this.bundle, this.now);
  final HomeDiscoveryBundle bundle;
  final DateTime now;
  List<HomeDiscoveryItem> itemsFor(DiscoveryScope scope) {
    final ids = <String>{};
    for (final entry in bundle.categories.entries) {
      if ((scope.key == null || scope.key == entry.key) &&
          entry.value.visible(now)) {
        ids.addAll(entry.value.itemIds);
      }
    }
    return ids.map((id) => bundle.items[id]!).toList(growable: false);
  }

  List<HomeDiscoveryItem> get hotBanners => banners;
  List<HomeDiscoveryItem> get banners {
    final hot = bundle.bannerFeed;
    if (hot != null) {
      return hot.items
          .where(
            (item) => item.expiresAt != null && now.isBefore(item.expiresAt!),
          )
          .take(hot.limit)
          .map(
            (item) => item.rawHot == null
                ? item
                : HomeDiscoveryItem.fromHotJson(
                    item.rawHot!,
                    stale: item.staleAt != null && !now.isBefore(item.staleAt!),
                  ),
          )
          .toList(growable: false);
    }
    final visibleIds = itemsFor(DiscoveryScope.all).map((e) => e.id).toSet();
    return bundle.bannerItemIds
        .where(visibleIds.contains)
        .map((id) => bundle.items[id]!)
        .where(
          (item) =>
              (bundle.categories[item.contentType]!.sourceKind !=
                      'recent_hot' ||
                  (bundle.categories[item.contentType]!.listFetchedAt != null &&
                      now.isBefore(
                        bundle.categories[item.contentType]!.listFetchedAt!.add(
                          const Duration(hours: 72),
                        ),
                      ))) &&
              item.matchStatus == 'confirmed' &&
              (item.posterUrl != null || item.backdropUrl != null),
        )
        .take(6)
        .toList(growable: false);
  }
}

DateTime? _date(dynamic value) =>
    value == null ? null : DateTime.parse(value as String);
String? _image(dynamic value) {
  final uri = value is String ? Uri.tryParse(value) : null;
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.host == 'douban.com' ||
      uri.host.endsWith('.douban.com') ||
      uri.host == 'doubanio.com' ||
      uri.host.endsWith('.doubanio.com')) {
    return null;
  }
  return uri.toString();
}

String? _overview(dynamic value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

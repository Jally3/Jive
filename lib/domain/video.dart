import 'vod_settings.dart';

class VideoCategory {
  const VideoCategory({
    required this.id,
    required this.name,
    this.parentId = 0,
  });

  final int id;
  final String name;
  final int parentId;
}

/// Keep the entire segment label, ignoring spacing and bracket typography.
String normalizeEpisodeLabel(String name) => name
    .replaceAll(RegExp(r'\s+'), '')
    .replaceAll('（', '(')
    .replaceAll('）', ')')
    .toLowerCase();

class Episode {
  const Episode({
    required this.id,
    required this.name,
    required this.url,
    this.identity = '',
  });

  final String id;
  final String name;
  final String url;
  final String identity;

  int? get parsedEpisodeNumber {
    final match = RegExp(r'(\d+)').firstMatch(name);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  String get normalizedName =>
      name.replaceAll(RegExp(r'\s+'), '').toLowerCase();
}

class VideoRef {
  const VideoRef({required this.sourceId, required this.sourceVideoId});

  factory VideoRef.fromVideo(Video video) =>
      VideoRef(sourceId: video.sourceId, sourceVideoId: video.sourceVideoId);

  final String sourceId;
  final String sourceVideoId;

  String get globalId => '$sourceId:$sourceVideoId';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VideoRef &&
          sourceId == other.sourceId &&
          sourceVideoId == other.sourceVideoId;

  @override
  int get hashCode => Object.hash(sourceId, sourceVideoId);

  @override
  String toString() => 'VideoRef($globalId)';
}

class PlaybackLine {
  const PlaybackLine({
    required this.id,
    required this.name,
    this.episodes = const [],
    this.identity = '',
  });

  final String id;
  final String name;
  final List<Episode> episodes;
  final String identity;
}

class Video {
  const Video({
    required this.id,
    required this.title,
    String? sourceId,
    String? sourceVideoId,
    this.posterUrl = '',
    this.backupPosterUrl = '',
    this.typeId = 0,
    this.category = '',
    this.remarks = '',
    this.description = '',
    this.updatedAt = '',
    this.year = '',
    this.area = '',
    this.actors = '',
    this.director = '',
    this.rating,
    this.rank,
    this.episodes = const [],
    this.playbackLines = const [],
  }) : _sourceId = sourceId,
       sourceVideoId = sourceVideoId ?? id;

  static String get defaultSourceId => VodSettings.current.legacyId;

  final String id;
  final String title;
  final String? _sourceId;
  String get sourceId => _sourceId ?? defaultSourceId;
  final String sourceVideoId;
  final String posterUrl;
  final String backupPosterUrl;
  final int typeId;
  final String category;
  final String remarks;
  final String description;
  final String updatedAt;
  final String year;
  final String area;
  final String actors;
  final String director;
  final double? rating;
  final int? rank;
  final List<Episode> episodes;
  final List<PlaybackLine> playbackLines;

  String get globalId => '$sourceId:$sourceVideoId';

  /// Conservative first-phase classification for the relationship button.
  /// Explicit completion/single-item signals win over episodic categories.
  bool get supportsFollowUpdates {
    final text = '$category $remarks'.toLowerCase();
    const completedSignals = ['完结', '全集', '全片', '正片', '电影'];
    if (episodes.length <= 1 || completedSignals.any(text.contains)) {
      return false;
    }
    const episodicSignals = ['剧', '动漫', '动画', '番', '综艺', '真人秀'];
    return episodicSignals.any(text.contains) || episodes.length > 1;
  }

  VideoRef get ref =>
      VideoRef(sourceId: sourceId, sourceVideoId: sourceVideoId);

  Video copyWith({
    String? title,
    String? posterUrl,
    String? backupPosterUrl,
    String? description,
    String? updatedAt,
    List<Episode>? episodes,
    List<PlaybackLine>? playbackLines,
    String? year,
    String? area,
    String? actors,
    String? director,
    String? remarks,
    String? category,
    double? rating,
    int? rank,
  }) => Video(
    id: id,
    title: title ?? this.title,
    sourceId: sourceId,
    sourceVideoId: sourceVideoId,
    posterUrl: posterUrl ?? this.posterUrl,
    backupPosterUrl: backupPosterUrl ?? this.backupPosterUrl,
    typeId: typeId,
    category: category ?? this.category,
    remarks: remarks ?? this.remarks,
    description: description ?? this.description,
    updatedAt: updatedAt ?? this.updatedAt,
    year: year ?? this.year,
    area: area ?? this.area,
    actors: actors ?? this.actors,
    director: director ?? this.director,
    rating: rating ?? this.rating,
    rank: rank ?? this.rank,
    episodes: episodes ?? this.episodes,
    playbackLines: playbackLines ?? this.playbackLines,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'sourceId': sourceId,
    'sourceVideoId': sourceVideoId,
    'posterUrl': posterUrl,
    if (backupPosterUrl.isNotEmpty) 'backupPosterUrl': backupPosterUrl,
    'typeId': typeId,
    'category': category,
    'remarks': remarks,
    'description': description,
    'updatedAt': updatedAt,
    'year': year,
    'area': area,
    'actors': actors,
    'director': director,
    if (rating != null) 'rating': rating,
    if (rank != null) 'rank': rank,
  };

  factory Video.fromJson(Map<String, dynamic> json) {
    final id = '${json['id'] ?? ''}';
    final rawSourceId = '${json['sourceId'] ?? ''}';
    final rawSourceVideoId = '${json['sourceVideoId'] ?? ''}';
    return Video(
      id: id,
      title: '${json['title'] ?? '未命名视频'}',
      sourceId: rawSourceId.isEmpty ? defaultSourceId : rawSourceId,
      sourceVideoId: rawSourceVideoId.isEmpty ? id : rawSourceVideoId,
      posterUrl: '${json['posterUrl'] ?? ''}',
      backupPosterUrl: '${json['backupPosterUrl'] ?? ''}',
      typeId: _asInt(json['typeId']),
      category: '${json['category'] ?? ''}',
      remarks: '${json['remarks'] ?? ''}',
      description: '${json['description'] ?? ''}',
      updatedAt: '${json['updatedAt'] ?? ''}',
      year: '${json['year'] ?? ''}',
      area: '${json['area'] ?? ''}',
      actors: '${json['actors'] ?? ''}',
      director: '${json['director'] ?? ''}',
      rating: json['rating'] is num
          ? (json['rating'] as num).toDouble()
          : double.tryParse('${json['rating']}'),
      rank: json['rank'] is int
          ? json['rank'] as int
          : int.tryParse('${json['rank']}'),
    );
  }
}

class VideoPage {
  const VideoPage({
    required this.items,
    required this.page,
    required this.pageCount,
    this.total,
  });

  final List<Video> items;
  final int page;
  final int pageCount;
  final int? total;
  bool get hasMore => page < pageCount;
}

int _asInt(Object? value) => value is int ? value : int.tryParse('$value') ?? 0;

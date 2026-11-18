import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/video.dart';
import '../../domain/video_feed.dart';
import '../../domain/vod_source.dart';
import '../cache/single_flight.dart';
import '../content/content_filter_policy.dart';
import '../video_repository.dart';
import 'vod_source_health_service.dart';

final homeVodBrowseRepositoryProvider = Provider<HomeVodBrowseRepository>(
  (ref) => HomeVodBrowseRepository(
    readRepository: () => ref.read(videoRepositoryProvider),
    filterEnabled: () => ref.read(contentFilterEnabledProvider).value ?? true,
    health: ref.watch(sourceHealthServiceProvider),
  ),
);

typedef HomeVodBrowseResult<T> = ({T value, bool fromCache});

/// Shared by the home controllers. First pages and category directories are
/// persisted as browse metadata so they can also be reused after a restart.
class HomeVodBrowseRepository {
  HomeVodBrowseRepository({
    required VideoRepository Function() readRepository,
    required bool Function() filterEnabled,
    required SourceHealthService health,
    DateTime Function()? now,
  }) : _readRepository = readRepository,
       _filterEnabled = filterEnabled,
       _health = health,
       _now = now ?? DateTime.now;

  static const _storageKey = 'home-vod-browse/v1';
  static const _freshness = Duration(hours: 1);
  static const _maxEntries = 64;
  static const _maxStoredCharacters = 512 * 1024;

  final VideoRepository Function() _readRepository;
  final bool Function() _filterEnabled;
  final SourceHealthService _health;
  final DateTime Function() _now;
  final _snapshots = <String, _BrowseSnapshot>{};
  final _requests = SingleFlight<Object>();
  final _sourceQueues = <String, AsyncMutex>{};
  final _storageWrites = AsyncMutex();
  Future<void>? _reading;
  SharedPreferences? _preferences;

  Future<HomeVodBrowseResult<VideoPage>> firstPage(
    VodSource source, {
    int? categoryId,
    bool forceRefresh = false,
    void Function(VideoPage)? onStale,
  }) {
    final repository = _readRepository();
    return _load(
      source,
      key: _key(source, ['page', categoryId, 1]),
      forceRefresh: forceRefresh,
      onStale: onStale,
      fetch: () => repository.fetchFeedPage(
        source,
        feed: VideoFeed.updated,
        categoryId: categoryId,
      ),
      encode: _encodePage,
      decode: _decodePage,
    );
  }

  Future<HomeVodBrowseResult<List<VideoCategory>>> categories(
    VodSource source, {
    void Function(List<VideoCategory>)? onStale,
  }) {
    final repository = _readRepository();
    return _load(
      source,
      key: _key(source, ['categories']),
      onStale: onStale,
      fetch: () => repository.fetchCategories(source),
      encode: _encodeCategories,
      decode: _decodeCategories,
    );
  }

  Future<VideoPage> nextPage(
    VodSource source, {
    required int page,
    int? categoryId,
  }) async {
    final repository = _readRepository();
    return await _requests.run(
          _key(source, ['page', categoryId, page]),
          () => _request(
            source,
            () => repository.fetchFeedPage(
              source,
              feed: VideoFeed.updated,
              page: page,
              categoryId: categoryId,
            ),
          ),
        )
        as VideoPage;
  }

  String _key(VodSource source, List<Object?> query) => jsonEncode([
    source.id,
    connectionFingerprint(source),
    _filterEnabled(),
    ...query,
  ]);

  Future<HomeVodBrowseResult<T>> _load<T extends Object>(
    VodSource source, {
    required String key,
    bool forceRefresh = false,
    void Function(T)? onStale,
    required Future<T> Function() fetch,
    required Object Function(T) encode,
    required T Function(Object) decode,
  }) async {
    await (_reading ??= _read());
    final snapshot = _snapshots[key];
    if (snapshot != null) {
      T? cached;
      try {
        cached = decode(snapshot.payload);
      } on TypeError {
        _snapshots.remove(key);
      }
      if (cached != null) {
        final age = _now().difference(snapshot.fetchedAt);
        if (!forceRefresh && !age.isNegative && age < _freshness) {
          return (value: cached, fromCache: true);
        }
        onStale?.call(cached);
      }
    }

    final value = await _requests.run(key, () async {
      final value = await _request(source, fetch);
      await _save(key, _BrowseSnapshot(_now(), encode(value)));
      return value;
    });
    return (value: value as T, fromCache: false);
  }

  Future<T> _request<T>(VodSource source, Future<T> Function() fetch) {
    final queue = _sourceQueues.putIfAbsent(
      jsonEncode([source.id, connectionFingerprint(source)]),
      AsyncMutex.new,
    );
    return queue.synchronize(() async {
      await _health.ready;
      const capability = SourceCapability.list;
      if (!_health.tryAcquireTrial(source, capability)) {
        throw const VideoDataException('当前来源暂不可用，请稍后重试');
      }
      try {
        return await fetch();
      } finally {
        _health.releaseTrial(source, capability);
      }
    });
  }

  Future<void> _read() async {
    try {
      final preferences = _preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_storageKey);
      if (raw == null) return;
      final entries = jsonDecode(raw) as Map<String, dynamic>;
      for (final MapEntry(:key, :value) in entries.entries) {
        if (value is! Map<String, dynamic>) continue;
        final fetchedAt = DateTime.tryParse('${value['fetchedAt']}');
        final payload = value['payload'];
        if (fetchedAt != null && payload != null) {
          _snapshots[key] = _BrowseSnapshot(fetchedAt, payload);
        }
      }
    } catch (_) {
      // Storage is optional for browsing.
    }
  }

  Future<void> _save(String key, _BrowseSnapshot snapshot) =>
      _storageWrites.synchronize(() async {
        _snapshots.remove(key);
        _snapshots[key] = snapshot;
        while (_snapshots.length > _maxEntries) {
          _snapshots.remove(_snapshots.keys.first);
        }
        try {
          var raw = jsonEncode(_snapshots);
          while (_snapshots.length > 1 && raw.length > _maxStoredCharacters) {
            _snapshots.remove(_snapshots.keys.first);
            raw = jsonEncode(_snapshots);
          }
          await _preferences?.setString(
            _storageKey,
            raw.length <= _maxStoredCharacters ? raw : '{}',
          );
        } catch (_) {
          // Keep the in-memory snapshot when disk writes fail.
        }
      });

  static Map<String, Object?> _encodePage(VideoPage page) => {
    'page': page.page,
    'pageCount': page.pageCount,
    'total': page.total,
    'items': [for (final video in page.items) video.toJson()],
  };

  static VideoPage _decodePage(Object payload) {
    final data = payload as Map<String, dynamic>;
    return VideoPage(
      items: [
        for (final item in data['items'] as List)
          Video.fromJson(item as Map<String, dynamic>),
      ],
      page: data['page'] as int,
      pageCount: data['pageCount'] as int,
      total: data['total'] as int?,
    );
  }

  static List<Map<String, Object>> _encodeCategories(
    List<VideoCategory> categories,
  ) => [
    for (final item in categories)
      {'id': item.id, 'name': item.name, 'parentId': item.parentId},
  ];

  static List<VideoCategory> _decodeCategories(Object payload) => [
    for (final item in (payload as List).cast<Map<String, dynamic>>())
      VideoCategory(
        id: item['id'] as int,
        name: item['name'] as String,
        parentId: item['parentId'] as int,
      ),
  ];
}

class _BrowseSnapshot {
  const _BrowseSnapshot(this.fetchedAt, this.payload);

  final DateTime fetchedAt;
  final Object payload;

  Map<String, Object> toJson() => {
    'fetchedAt': fetchedAt.toUtc().toIso8601String(),
    'payload': payload,
  };
}

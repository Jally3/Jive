import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/video.dart';
import '../../domain/video_feed.dart';
import '../../domain/vod_source.dart';
import '../cache/single_flight.dart';
import '../content/category_blocklist.dart';
import '../content/content_filter_policy.dart';
import '../network/diagnostic_http_client.dart';
import '../playback/trace/playback_trace_config.dart';
import '../video_repository.dart';
import 'adapters/age_adapter.dart';
import 'adapters/olevod_adapter.dart';
import 'adapters/syncnext_plugin_adapter.dart';
import 'adapters/syncnext_plugin_models.dart';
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
  final _pages = <String, _PageFlight>{};
  final _sourceQueues = <String, AsyncMutex>{};
  final _storageWrites = AsyncMutex();
  Future<void>? _reading;
  SharedPreferences? _preferences;

  VideoPage _visiblePage(VodSource source, VideoPage page, bool filter) {
    final seen = <String>{};
    final items = page.items
        .where(
          (item) =>
              item.sourceId == source.id &&
              item.sourceVideoId.trim().isNotEmpty &&
              (source.adapterType != SyncnextPluginAdapter.adapterTypeName ||
                  isPluginDetailUrl(item.sourceVideoId)) &&
              item.title.trim().isNotEmpty &&
              item.title.trim() != '未命名视频' &&
              (!filter || !isBlockedVideo(item)) &&
              seen.add(item.globalId),
        )
        .toList(growable: false);
    if (PlaybackTraceConfig.enabled) {
      writeDiagnostic('JIVE_HOME_LIST', {
        'sourceId': source.id,
        'page': page.page,
        'received': page.items.length,
        'valid': items.length,
      });
    }
    if (items.length == page.items.length) return page;
    return VideoPage(
      items: items,
      page: page.page,
      pageCount: page.pageCount,
      total: page.total,
    );
  }

  /// Keep a recovered first *visible* page at its real pagination cursor.
  Future<void> rememberPage(VodSource source, VideoPage page) async {
    final filter = _filterEnabled();
    final key = _key(source, ['page', null, 1]);
    final visible = _visiblePage(source, page, filter);
    if (visible.items.isEmpty) return;
    await (_reading ??= _read());
    if (filter != _filterEnabled()) return;
    await _save(key, _BrowseSnapshot(_now(), _encodePage(visible)));
  }

  Future<HomeVodBrowseResult<VideoPage>> firstPage(
    VodSource source, {
    int? categoryId,
    bool forceRefresh = false,
    void Function(VideoPage)? onStale,
  }) {
    final filter = _filterEnabled();
    return _load(
      key: _key(source, ['page', categoryId, 1]),
      forceRefresh: forceRefresh,
      onStale: onStale,
      fetch: () => _page(source, page: 1, categoryId: categoryId),
      encode: _encodePage,
      decode: (payload) =>
          _visiblePage(source, _decodePage(source, payload), filter),
    );
  }

  Future<HomeVodBrowseResult<List<VideoCategory>>> categories(
    VodSource source, {
    void Function(List<VideoCategory>)? onStale,
  }) {
    final repository = _readRepository();
    return _load(
      key: _key(source, ['categories']),
      onStale: onStale,
      fetch: () => _request(source, () => repository.fetchCategories(source)),
      encode: _encodeCategories,
      decode: _decodeCategories,
    );
  }

  Future<VideoPage> nextPage(
    VodSource source, {
    required int page,
    int? categoryId,
  }) => _page(source, page: page, categoryId: categoryId);

  /// Probe without updating the saved first page until the result is accepted.
  Future<HomeVodBrowseResult<VideoPage>> probe(
    VodSource source, {
    required int page,
    required Future<SourceFailureReason> stop,
    required bool Function() active,
    bool recheck = false,
    void Function()? onRequest,
  }) async {
    final filter = _filterEnabled();
    await (_reading ??= _read());
    if (!active() || filter != _filterEnabled()) {
      throw const VideoDataException('探测已停止');
    }
    if (page == 1 && !recheck) {
      final cached = _cached(
        _key(source, ['page', null, 1]),
        (value) => _visiblePage(source, _decodePage(source, value), filter),
      );
      if (cached != null && cached.items.isNotEmpty) {
        return (value: cached, fromCache: true);
      }
    }
    final result = await _page(
      source,
      page: page,
      stop: stop,
      active: active,
      onRequest: onRequest,
    );
    return (value: result, fromCache: false);
  }

  Future<VideoPage> _page(
    VodSource source, {
    required int page,
    int? categoryId,
    Future<SourceFailureReason>? stop,
    bool Function()? active,
    void Function()? onRequest,
  }) async {
    final filter = _filterEnabled();
    final key = _key(source, [
      'page',
      categoryId,
      page,
      _health.networkSession,
    ]);
    final repository = _readRepository();
    final flight = _pages.putIfAbsent(key, () {
      final request = _PageFlight();
      request.result = _request(source, () async {
        final abort = request.abort.future;
        final Future<VideoPage> response;
        if (stop != null && repository is HealthAwareVideoRepository) {
          response = (repository as HealthAwareVideoRepository)
              .fetchPageWithHealth(
                source,
                page: page,
                automatic: true,
                abortTrigger: abort,
                timedOut: () => request.timedOut,
                onDispatch: request.recordDispatch,
              );
        } else {
          request.recordDispatch();
          response = repository.fetchFeedPage(
            source,
            feed: VideoFeed.updated,
            page: page,
            categoryId: categoryId,
          );
        }
        return Future.any([
          response,
          abort.then<VideoPage>((_) => throw const VideoDataException('探测已停止')),
        ]);
      }, active: request.hasActiveReader);
      return request;
    });
    final reader = (active: active, onRequest: onRequest);
    flight.readers.add(reader);
    var timedOut = false;
    try {
      final response = stop == null
          ? await flight.result
          : await Future.any([
              flight.result,
              stop.then<VideoPage>((reason) {
                timedOut = reason == SourceFailureReason.timeout;
                throw VideoDataException('探测已停止', healthReason: reason);
              }),
            ]);
      _checkFilter(filter);
      return _visiblePage(source, response, filter);
    } finally {
      flight.readers.remove(reader);
      if (flight.readers.isEmpty) {
        _pages.remove(key);
        if (stop != null && active?.call() == false) {
          flight.timedOut = timedOut;
          flight.abort.complete();
        }
      }
    }
  }

  void _checkFilter(bool filter) {
    if (filter != _filterEnabled()) {
      throw const VideoDataException(
        '过滤设置已变更',
        healthReason: SourceFailureReason.cancelled,
      );
    }
  }

  String _key(VodSource source, List<Object?> query) => jsonEncode([
    source.id,
    connectionFingerprint(source),
    _filterEnabled(),
    ...query,
  ]);

  T? _cached<T extends Object>(
    String key,
    T Function(Object) decode, {
    bool forceRefresh = false,
    void Function(T)? onStale,
  }) {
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
          return cached;
        }
        onStale?.call(cached);
      }
    }
    return null;
  }

  Future<HomeVodBrowseResult<T>> _load<T extends Object>({
    required String key,
    bool forceRefresh = false,
    void Function(T)? onStale,
    required Future<T> Function() fetch,
    required Object Function(T) encode,
    required T Function(Object) decode,
  }) async {
    final session = _health.networkSession;
    final filter = _filterEnabled();
    await (_reading ??= _read());
    _checkFilter(filter);
    final cached = _cached(
      key,
      decode,
      forceRefresh: forceRefresh,
      onStale: onStale,
    );
    if (cached != null) return (value: cached, fromCache: true);
    final value = await _requests.run('$session:$key', () async {
      final value = await fetch();
      _checkFilter(filter);
      if (_health.networkSession != session) {
        throw const VideoDataException('网络已切换，请重试');
      }
      if (value is! VideoPage || value.items.isNotEmpty) {
        await _save(key, _BrowseSnapshot(_now(), encode(value)));
      }
      return value;
    });
    return (value: value as T, fromCache: false);
  }

  Future<T> _request<T>(
    VodSource source,
    Future<T> Function() fetch, {
    bool Function()? active,
  }) {
    final session = _health.networkSession;
    final filter = _filterEnabled();
    final queue = _sourceQueues.putIfAbsent(
      jsonEncode([source.id, connectionFingerprint(source)]),
      AsyncMutex.new,
    );
    return queue.synchronize(() async {
      await _health.ready;
      _checkFilter(filter);
      const capability = SourceCapability.list;
      if (session != _health.networkSession ||
          active?.call() == false ||
          !_health.tryAcquireTrial(source, capability)) {
        throw const VideoDataException('当前来源暂不可用，请稍后重试');
      }
      try {
        return await fetch();
      } finally {
        if (session == _health.networkSession) {
          _health.releaseTrial(source, capability);
        }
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
    'validatedTitles': true,
    'page': page.page,
    'pageCount': page.pageCount,
    'total': page.total,
    'items': [for (final video in page.items) video.toJson()],
  };

  // Older catalogue adapters generated titles from IDs. Only those ambiguous
  // legacy cards need rechecking; a real numeric title can now be persisted.
  static bool _legacyPlaceholder(VodSource source, Video item) =>
      switch (source.adapterType) {
        AgeAdapter.adapterTypeName ||
        OlevodAdapter.adapterTypeName => item.title == item.sourceVideoId,
        SyncnextPluginAdapter.adapterTypeName =>
          item.title == pluginFallbackTitle(item.sourceVideoId),
        _ => false,
      };

  static VideoPage _decodePage(VodSource source, Object payload) {
    final data = payload as Map<String, dynamic>;
    final items = <Video>[];
    // Video.fromJson fills missing identities for legacy watch history.
    // The home cache only accepts identities saved by the list API.
    for (final item
        in (data['items'] as List).whereType<Map<String, dynamic>>()) {
      if (item['sourceId'] != source.id ||
          item['sourceVideoId'] is! String ||
          (item['sourceVideoId'] as String).trim().isEmpty ||
          item['title'] is! String) {
        continue;
      }
      final video = Video.fromJson(item);
      if (data['validatedTitles'] != true &&
          _legacyPlaceholder(source, video)) {
        continue;
      }
      items.add(video);
    }
    return VideoPage(
      items: items,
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

class _PageFlight {
  late final Future<VideoPage> result;
  final abort = Completer<void>();
  bool timedOut = false;
  // Each subscription has its own deadline and visible home context.
  // Ordinary readers wait for completion and have no cancellation predicate.
  final readers = <({bool Function()? active, void Function()? onRequest})>[];
  bool hasActiveReader() =>
      readers.any((reader) => reader.active?.call() ?? true);

  void recordDispatch() {
    for (final reader in readers) {
      if (reader.active?.call() == false) continue;
      reader.onRequest?.call();
      return;
    }
  }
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

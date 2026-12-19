import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'network/diagnostic_http_client.dart';
import 'playback/trace/playback_trace_config.dart';
import '../domain/video.dart';
import '../domain/video_feed.dart';
import '../domain/vod_source.dart';
import './vod_source/adapters/age_adapter.dart';
import './vod_source/adapters/mac_cms_v10_adapter.dart';
import './vod_source/adapters/olevod_adapter.dart';
import './vod_source/adapters/syncnext_plugin_adapter.dart';
import './content/category_blocklist.dart';
import './content/content_filter_policy.dart';
import './vod_source/vod_source_adapter.dart';
import './vod_source/vod_source_registry.dart';
import './vod_source/video_detail_cache.dart';
import './vod_source/vod_source_health_service.dart';

class VideoDataException implements Exception, SourceHealthFailure {
  const VideoDataException(
    this.message, {
    this.healthReason,
    this.retryAfter,
    this.statusCode,
  });
  factory VideoDataException.http(http.Response response, {String? message}) {
    final status = response.statusCode;
    final reason = status == 429
        ? SourceFailureReason.rateLimited
        : status == 401 || status == 403
        ? SourceFailureReason.denied
        : status == 404
        ? SourceFailureReason.resource
        : status >= 500
        ? SourceFailureReason.server
        : SourceFailureReason.unknown;
    final header = response.headers['retry-after'];
    Duration? retryAfter;
    if (header != null) {
      final seconds = int.tryParse(header.trim());
      if (seconds != null && seconds >= 0) {
        retryAfter = Duration(seconds: seconds);
      }
      if (seconds == null) {
        try {
          retryAfter = HttpDate.parse(header).difference(DateTime.now());
        } catch (_) {
          /* Invalid Retry-After does not change backoff. */
        }
      }
      if (retryAfter != null && retryAfter.isNegative) retryAfter = null;
    }
    return VideoDataException(
      message ?? '服务器响应异常（$status）',
      statusCode: status,
      healthReason: reason,
      retryAfter: retryAfter,
    );
  }
  @override
  final SourceFailureReason? healthReason;
  @override
  final Duration? retryAfter;
  final int? statusCode;
  final String message;
  @override
  String toString() => message;
}

abstract interface class VideoRepository {
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  });

  Future<List<VideoCategory>> fetchCategories(VodSource source);

  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  });

  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  });
}

abstract interface class HealthAwareVideoRepository {
  Future<VideoPage> fetchPageWithHealth(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
    int? pageSize,
    Duration? timeout,
    Future<void>? abortTrigger,
    bool Function()? timedOut,
    void Function()? onDispatch,
    bool automatic = false,
  });
}

abstract interface class CancellableVideoRepository {
  Future<VideoPage> fetchPageCancellable(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
    required Future<void> abortTrigger,
  });
}

abstract interface class VideoFeedRepository {
  Set<VideoFeed> supportedFeeds(VodSource source);

  Future<VideoPage> fetchFeedPage(
    VodSource source, {
    required VideoFeed feed,
    int page = 1,
    int? categoryId,
  });
}

extension VideoRepositoryFeeds on VideoRepository {
  Set<VideoFeed> supportedFeeds(VodSource source) {
    final repository = this;
    return repository is VideoFeedRepository
        ? (repository as VideoFeedRepository).supportedFeeds(source)
        : const {VideoFeed.updated};
  }

  Future<VideoPage> fetchFeedPage(
    VodSource source, {
    required VideoFeed feed,
    int page = 1,
    int? categoryId,
  }) {
    final repository = this;
    if (repository is VideoFeedRepository) {
      return (repository as VideoFeedRepository).fetchFeedPage(
        source,
        feed: feed,
        page: page,
        categoryId: categoryId,
      );
    }
    if (feed != VideoFeed.updated) {
      throw const VideoDataException('当前来源暂不支持此排序');
    }
    return fetchPage(source, page: page, categoryId: categoryId);
  }
}

class VideoRepositoryImpl
    implements
        VideoRepository,
        VideoFeedRepository,
        CancellableVideoRepository,
        HealthAwareVideoRepository {
  VideoRepositoryImpl({
    VodSourceAdapter? Function(VodSource source)? adapterResolver,
    this.contentFilterEnabled = true,
    VideoDetailCache? detailCache,
    this.healthService,
  }) : _adapterResolver = adapterResolver ?? _defaultAdapterResolver,
       _detailCache = detailCache ?? VideoDetailCache(),
       _ownedHealth = healthService == null ? SourceHealthService() : null;

  final VodSourceAdapter? Function(VodSource source) _adapterResolver;

  /// 敏感分类过滤开关：开启时分类列表与视频页都会过滤黑名单内容。
  final bool contentFilterEnabled;
  final VideoDetailCache _detailCache;
  final SourceHealthService? healthService;
  final SourceHealthService? _ownedHealth;

  Future<T> _observe<T>(
    VodSource source,
    SourceCapability capability,
    Future<T> Function() request, {
    bool automatic = false,
    Future<void>? abortTrigger,
    Duration? timeout,
  }) => (healthService ?? _ownedHealth!).observe(
    source,
    capability,
    request,
    automatic: automatic,
    abortTrigger: abortTrigger,
    timeout: timeout,
  );
  final Map<VideoDetailCacheKey, _DetailRequest> _detailRequests = {};
  bool _disposed = false;
  final Map<String, _PageRequest> _pageRequests = {};

  static final Map<String, VodSourceAdapter> _defaultAdapters = {
    'mac_cms_v10': MacCmsV10Adapter(createDiagnosticClient('macCms')),
    AgeAdapter.adapterTypeName: AgeAdapter(createDiagnosticClient('age')),
    OlevodAdapter.adapterTypeName: OlevodAdapter(
      createDiagnosticClient('olevod'),
    ),
    SyncnextPluginAdapter.adapterTypeName: SyncnextPluginAdapter(
      createDiagnosticClient('syncnext'),
    ),
  };

  static VodSourceAdapter? _defaultAdapterResolver(VodSource source) =>
      _defaultAdapters[source.adapterType];

  VodSourceAdapter _adapterFor(VodSource source) {
    final adapter = _adapterResolver(source);
    if (adapter == null) {
      throw ArgumentError('不支持的内容源协议 "${source.adapterType}"（源：${source.id}）');
    }
    return adapter;
  }

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    return fetchPageWithHealth(
      source,
      page: page,
      categoryId: categoryId,
      keyword: keyword,
    );
  }

  @override
  Future<VideoPage> fetchPageCancellable(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
    required Future<void> abortTrigger,
  }) => fetchPageWithHealth(
    source,
    page: page,
    categoryId: categoryId,
    keyword: keyword,
    abortTrigger: abortTrigger,
  );

  @override
  Future<VideoPage> fetchPageWithHealth(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
    int? pageSize,
    Duration? timeout,
    Future<void>? abortTrigger,
    bool Function()? timedOut,
    void Function()? onDispatch,
    bool automatic = false,
  }) {
    final key = jsonEncode([
      source.id,
      connectionFingerprint(source),
      page,
      categoryId,
      keyword,
      pageSize,
      healthService?.networkSession,
    ]);
    var pending = _pageRequests[key];
    if (pending == null) {
      pending = _PageRequest();
      _pageRequests[key] = pending;
      final request = pending;
      Future<void> load() async {
        try {
          final result = await _fetchPageObserved(
            source,
            page: page,
            categoryId: categoryId,
            keyword: keyword,
            pageSize: pageSize,
            timeout: timeout,
            request: request,
            onDispatch: onDispatch,
            automatic: automatic,
          );
          request.result.complete(result);
        } catch (error, stack) {
          request.result.completeError(error, stack);
        } finally {
          if (identical(_pageRequests[key], request)) _pageRequests.remove(key);
        }
      }

      unawaited(load());
    }
    final request = pending;
    request.subscribers++;
    Future<VideoPage> subscribe() async {
      try {
        return await (abortTrigger == null
            ? request.result.future
            : Future.any<VideoPage>([
                request.result.future,
                abortTrigger.then<VideoPage>(
                  (_) => throw http.RequestAbortedException(),
                ),
              ]));
      } finally {
        request.subscribers--;
        if (request.subscribers == 0 && !request.result.isCompleted) {
          if (identical(_pageRequests[key], request)) _pageRequests.remove(key);
          if (!request.abort.isCompleted) {
            // Only the last subscriber can terminate the physical request.
            request.timedOut = timedOut?.call() ?? false;
            request.abort.complete();
          }
        }
      }
    }

    return subscribe();
  }

  Future<VideoPage> _fetchPageObserved(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
    int? pageSize,
    Duration? timeout,
    required _PageRequest request,
    void Function()? onDispatch,
    bool automatic = false,
  }) async {
    final adapter = _adapterFor(source);
    final abortTrigger = request.abort.future;
    var dispatched = false;
    void markDispatched() {
      dispatched = true;
      onDispatch?.call();
    }

    final result = await _observe(
      source,
      keyword?.trim().isNotEmpty == true
          ? SourceCapability.search
          : SourceCapability.list,
      () {
        if (request.abort.isCompleted) throw http.RequestAbortedException();
        if (adapter is SyncnextPluginAdapter) {
          // The JS session has another queue after the browse queue.
          return adapter.fetchPageCancellable(
            source,
            page: page,
            categoryId: categoryId,
            keyword: keyword,
            abortTrigger: abortTrigger,
            onDispatch: markDispatched,
          );
        }
        markDispatched();
        if (pageSize != null && adapter is MacCmsV10Adapter) {
          return adapter.fetchPageCancellable(
            source,
            page: page,
            categoryId: categoryId,
            keyword: keyword,
            pageSize: pageSize,
            abortTrigger: abortTrigger,
          );
        }
        if (adapter is CancellableVodSourceAdapter) {
          return (adapter as CancellableVodSourceAdapter).fetchPageCancellable(
            source,
            page: page,
            categoryId: categoryId,
            keyword: keyword,
            abortTrigger: abortTrigger,
          );
        }
        return adapter.fetchPage(
          source,
          page: page,
          categoryId: categoryId,
          keyword: keyword,
        );
      },
      automatic: automatic,
      // The adapter always receives an ordinary abort signal. Only health
      // accounting treats an exclusive, dispatched deadline as a timeout.
      abortTrigger: abortTrigger.then((_) {
        if (dispatched && request.timedOut) throw TimeoutException('列表请求超时');
      }),
      timeout: timeout,
    );
    return _filterPage(
      result,
      listSource: keyword?.trim().isNotEmpty == true ? null : source.id,
    );
  }

  VideoPage _filterPage(VideoPage result, {String? listSource}) {
    final items = !contentFilterEnabled
        ? result.items
        : result.items
              .where((item) => !isBlockedVideo(item))
              .toList(growable: false);
    if (PlaybackTraceConfig.enabled && listSource != null) {
      writeDiagnostic('JIVE_LIST_FILTER', {
        'sourceId': listSource,
        'page': result.page,
        'before': result.items.length,
        'after': items.length,
      });
    }
    if (items.length == result.items.length) return result;
    return VideoPage(
      items: items,
      page: result.page,
      pageCount: result.pageCount,
      total: result.total,
    );
  }

  @override
  Set<VideoFeed> supportedFeeds(VodSource source) {
    final adapter = _adapterFor(source);
    return adapter is VideoFeedSourceAdapter
        ? (adapter as VideoFeedSourceAdapter).supportedFeeds(source)
        : const {VideoFeed.updated};
  }

  @override
  Future<VideoPage> fetchFeedPage(
    VodSource source, {
    required VideoFeed feed,
    int page = 1,
    int? categoryId,
  }) async {
    final adapter = _adapterFor(source);
    final result = await _observe(
      source,
      SourceCapability.list,
      () async => adapter is VideoFeedSourceAdapter
          ? await (adapter as VideoFeedSourceAdapter).fetchFeedPage(
              source,
              feed: feed,
              page: page,
              categoryId: categoryId,
            )
          : feed == VideoFeed.updated
          ? await adapter.fetchPage(source, page: page, categoryId: categoryId)
          : throw const VideoDataException('当前来源暂不支持此排序'),
    );
    return _filterPage(result, listSource: source.id);
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async {
    final categories = await _observe(
      source,
      SourceCapability.list,
      () => _adapterFor(source).fetchCategories(source),
    );
    if (!contentFilterEnabled) return categories;
    return categories
        .where((item) => !isBlockedCategoryName(item.name))
        .toList(growable: false);
  }

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) {
    final adapter = _adapterFor(source);
    final cacheKey = videoDetailCacheKey(source, ref);
    final pending = _detailRequests[cacheKey];
    if (pending != null && (!forceRefresh || pending.forced)) {
      return pending.completer.future;
    }
    if (!forceRefresh) {
      final cached = _detailCache.get(cacheKey);
      if (cached != null) return Future.value(cached);
    } else {
      // Never serve a known stale address after an unsuccessful refresh.
      _detailCache.remove(cacheKey);
    }
    final request = _DetailRequest(forceRefresh);
    _detailRequests[cacheKey] = request;
    Future<void> load() async {
      try {
        final video = await _observe(
          source,
          SourceCapability.detail,
          () => adapter.fetchDetail(source, ref),
        );
        if (!_disposed && identical(_detailRequests[cacheKey], request)) {
          _detailCache.put(cacheKey, video);
        }
        request.completer.complete(video);
      } catch (error, stack) {
        request.completer.completeError(error, stack);
      } finally {
        if (identical(_detailRequests[cacheKey], request)) {
          _detailRequests.remove(cacheKey);
        }
      }
    }

    unawaited(load());
    return request.completer.future;
  }

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) {
    final adapter = _adapterFor(source);
    if (adapter is ReusablePlaybackDetailAdapter) {
      final detail = fetchDetail(source, ref, forceRefresh: forceRefresh);
      final request = _detailRequests[videoDetailCacheKey(source, ref)];
      final project =
          (adapter as ReusablePlaybackDetailAdapter).playbackFromDetail;
      if (request == null) {
        // A cached detail projection performs no upstream work.
        return detail.then(project);
      }
      // Consumers of the same physical detail request share its one network
      // resolution observation as well as the detail observation.
      return request.playback ??= _observe(
        source,
        SourceCapability.resolve,
        () => detail.then(project),
      );
    }
    // Other sources still perform their normal playback/address resolution.
    return _observe(
      source,
      SourceCapability.resolve,
      () => adapter.resolvePlayback(source, ref),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _ownedHealth?.dispose();
    _detailCache.dispose();
    _detailRequests.clear();
    for (final request in _pageRequests.values) {
      if (!request.abort.isCompleted) request.abort.complete();
    }
    _pageRequests.clear();
  }
}

class _PageRequest {
  final result = Completer<VideoPage>();
  final abort = Completer<void>();
  bool timedOut = false;
  int subscribers = 0;
}

class _DetailRequest {
  _DetailRequest(this.forced);

  final bool forced;
  final completer = Completer<Video>();
  Future<Video>? playback;
}

final videoRepositoryProvider = Provider<VideoRepository>((ref) {
  final filterEnabled = ref.watch(contentFilterEnabledProvider).value ?? true;
  final registry = ref
      .watch(vodSourceRegistryProvider)
      .maybeWhen(data: (r) => r, orElse: () => null);
  final repository = VideoRepositoryImpl(
    adapterResolver: registry?.adapterFor,
    contentFilterEnabled: filterEnabled,
    healthService: ref.read(sourceHealthServiceProvider),
  );
  ref.onDispose(repository.dispose);
  return repository;
});

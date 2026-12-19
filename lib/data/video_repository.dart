import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'network/diagnostic_http_client.dart';
import '../domain/search_identity.dart';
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

extension VideoIdentityChecks on VideoRepository {
  /// Callers hold the original title; a shared request only has the source ID.
  /// Verify before publishing a detail, playback selection or history snapshot.
  Video checkedVideo(
    VodSource source,
    Video original,
    Video response, {
    bool fromListing = false,
  }) {
    if (source.id == original.sourceId && response.ref == original.ref) {
      var video = response;
      if (source.adapterType == SyncnextPluginAdapter.adapterTypeName &&
          SyncnextPluginAdapter.hasFallbackTitle(response)) {
        video = response.copyWith(
          title: original.title,
          year: response.year.isEmpty ? original.year : null,
          category: response.category.isEmpty ? original.category : null,
          remarks: response.remarks.isEmpty ? original.remarks : null,
        );
      }
      // List cards can omit edition details present on the full page.
      if (sameRecoveryVideo(original, video, fromListing: fromListing) ||
          (matchesSavedVideoTitle(original.title, video.title) &&
              original.year == video.year &&
              original.category == video.category &&
              original.remarks == video.remarks)) {
        return video;
      }
    }
    discardConflictingDetail(source, original.ref, response);
    throw const VideoDataException('无法确认刷新后仍是同一影片');
  }

  void discardConflictingDetail(
    VodSource source,
    VideoRef ref,
    Video rejected,
  ) {
    final repository = this;
    if (repository is! VideoRepositoryImpl) return;
    final key = videoDetailCacheKey(source, ref);
    final cached = repository._detailCache.get(key);
    // MacCMS projections share the original playback list. A later refresh
    // can have replaced it already and must not be evicted by a stale caller.
    if (identical(cached, rejected) ||
        (cached != null &&
            cached.playbackLines.isNotEmpty &&
            identical(cached.playbackLines, rejected.playbackLines))) {
      repository._detailCache.remove(key);
    }
  }
}

/// Cancels this caller's wait without closing the shared source client.
/// Legacy repositories keep their original API and can only discard a result.
Future<Video> resolvePlaybackCancellable(
  VideoRepository repository,
  VodSource source,
  VideoRef ref, {
  required Future<void> abortTrigger,
  bool automatic = false,
  bool forceRefresh = false,
}) async {
  // A download may have been paused during an earlier asynchronous lookup.
  // Let an already completed signal run before dispatching any network work.
  var cancelled = false;
  unawaited(
    abortTrigger.then((_) {
      cancelled = true;
    }),
  );
  await Future<void>.value();
  if (cancelled) throw http.RequestAbortedException();
  if (repository is VideoRepositoryImpl) {
    return repository._requestVideo(
      source,
      ref,
      playback: true,
      forceRefresh: forceRefresh,
      abortTrigger: abortTrigger,
      automatic: automatic,
    );
  }
  return _untilAborted(
    repository.resolvePlayback(source, ref, forceRefresh: forceRefresh),
    abortTrigger,
  );
}

Future<Video> _untilAborted(
  Future<Video> result,
  Future<void> abortTrigger, {
  void Function()? onAbort,
}) =>
    Future.any<Video>([
      result,
      abortTrigger.then<Video>((_) {
        onAbort?.call();
        throw http.RequestAbortedException();
      }),
    ]).whenComplete(() {
      onAbort = null;
    });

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
    bool Function()? automaticAtCompletion,
    Future<void>? abortTrigger,
    Duration? timeout,
  }) => (healthService ?? _ownedHealth!).observe(
    source,
    capability,
    request,
    automatic: automatic,
    automaticAtCompletion: automaticAtCompletion,
    abortTrigger: abortTrigger,
    timeout: timeout,
  );
  final Map<VideoDetailCacheKey, _VideoRequest> _detailRequests = {};
  final Map<VideoDetailCacheKey, _VideoRequest> _playbackRequests = {};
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
      pending = _PageRequest(automatic);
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
          );
          request.result.complete(result);
        } catch (error, stack) {
          // A list timeout also releases the transport before the batch advances.
          if (error is TimeoutException && !request.abort.isCompleted) {
            request.abort.complete();
          }
          request.result.completeError(error, stack);
        } finally {
          if (identical(_pageRequests[key], request)) _pageRequests.remove(key);
        }
      }

      unawaited(load());
    }
    final request = pending;
    request.subscribers++;
    if (!automatic) request.manual++;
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
        if (!automatic) request.manual--;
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
        if (request.abort.isCompleted || _disposed) {
          throw http.RequestAbortedException();
        }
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
      automatic: request.startedAutomatically,
      automaticAtCompletion: request.isAutomatic,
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
  }) => _requestVideo(source, ref, playback: false, forceRefresh: forceRefresh);

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => _requestVideo(source, ref, playback: true, forceRefresh: forceRefresh);

  Future<Video> _requestVideo(
    VodSource source,
    VideoRef ref, {
    required bool playback,
    required bool forceRefresh,
    bool automatic = false,
    Future<void>? abortTrigger,
  }) {
    final adapter = _adapterFor(source);
    final project = playback && adapter is ReusablePlaybackDetailAdapter
        ? (adapter as ReusablePlaybackDetailAdapter).playbackFromDetail
        : null;
    final detail = !playback || project != null;
    final requests = detail ? _detailRequests : _playbackRequests;
    final key = videoDetailCacheKey(source, ref);
    var pending = requests[key];
    if (pending == null ||
        pending.abort.isCompleted ||
        (forceRefresh && !pending.forced)) {
      if (detail) {
        if (forceRefresh) {
          // An unsuccessful refresh must not resurrect a known stale address.
          _detailCache.remove(key);
        } else {
          final cached = _detailCache.get(key);
          if (cached != null) {
            // A cached projection performs no upstream work.
            return Future<Video>.sync(() => project?.call(cached) ?? cached);
          }
        }
      }
      final request = _VideoRequest(forceRefresh, automatic);
      requests[key] = pending = request;
      final abort = request.abort;
      request.result =
          _observe(
                source,
                detail ? SourceCapability.detail : SourceCapability.resolve,
                () {
                  // Source health may have awaited preferences before dispatch.
                  if (abort.isCompleted || _disposed) {
                    throw http.RequestAbortedException();
                  }
                  if (adapter is CancellablePlaybackAdapter) {
                    return detail
                        ? adapter.fetchDetail(
                            source,
                            ref,
                            abortTrigger: abort.future,
                          )
                        : adapter.resolvePlayback(
                            source,
                            ref,
                            abortTrigger: abort.future,
                          );
                  }
                  return detail
                      ? adapter.fetchDetail(source, ref)
                      : adapter.resolvePlayback(source, ref);
                },
                automatic: automatic,
                automaticAtCompletion: request.isAutomatic,
                abortTrigger: abort.future,
              )
              .then((video) {
                if (detail &&
                    !_disposed &&
                    !abort.isCompleted &&
                    identical(requests[key], request)) {
                  _detailCache.put(key, video);
                }
                return video;
              })
              .whenComplete(() {
                if (identical(requests[key], request)) requests.remove(key);
              });
    }

    final request = pending;
    if (project == null) {
      return request.subscribe(
        automatic: automatic,
        abortTrigger: abortTrigger,
      );
    }
    // MacCMS has one physical detail request, but its playback observation
    // should end when the last resolver leaves, even if a detail page remains.
    var projection = request.projection;
    if (projection == null || projection.abort.isCompleted) {
      final resolving = _VideoRequest(request.forced, automatic);
      request.projection = projection = resolving;
      // Attach immediately: the detail can fail while the resolve observation
      // is still awaiting health history. Buffer either the video or the
      // original error and stack until that observation is ready to read it.
      final detailResult = request.result.asStream();
      resolving.result = _observe(
        source,
        SourceCapability.resolve,
        () => detailResult.single.then(project),
        automatic: automatic,
        automaticAtCompletion: resolving.isAutomatic,
        abortTrigger: resolving.abort.future,
      );
    }
    return projection.subscribe(
      automatic: automatic,
      abortTrigger: abortTrigger,
      detail: request,
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _ownedHealth?.dispose();
    _detailCache.dispose();
    for (final request in [
      ..._detailRequests.values,
      ..._playbackRequests.values,
    ]) {
      request.cancel();
    }
    _detailRequests.clear();
    _playbackRequests.clear();
    for (final request in _pageRequests.values) {
      if (!request.abort.isCompleted) request.abort.complete();
    }
    _pageRequests.clear();
  }
}

class _PageRequest {
  _PageRequest(this.startedAutomatically);

  final bool startedAutomatically;
  final result = Completer<VideoPage>();
  final abort = Completer<void>();
  bool timedOut = false;
  int subscribers = 0;
  int manual = 0;

  bool isAutomatic() => subscribers == 0 ? startedAutomatically : manual == 0;
}

class _VideoRequest {
  _VideoRequest(this.forced, this._startedAutomatically);

  final bool forced;
  final bool _startedAutomatically;
  final abort = Completer<void>.sync();
  late final Future<Video> result;
  _VideoRequest? projection;
  int _subscribers = 0;
  int _manual = 0;

  bool isAutomatic() =>
      _subscribers == 0 ? _startedAutomatically : _manual == 0;

  void _add(bool automatic) {
    _subscribers++;
    if (!automatic) _manual++;
  }

  void _remove(bool automatic, {_VideoRequest? detail}) {
    if (!automatic) _manual--;
    _subscribers--;
    // A synchronous abort can resume a caller that immediately retries. Release
    // both subscriptions before signalling, so it cannot join an orphaned load.
    detail?._remove(automatic);
    if (_subscribers == 0) cancel();
  }

  void cancel() {
    if (!abort.isCompleted) abort.complete();
    projection?.cancel();
  }

  Future<Video> subscribe({
    required bool automatic,
    required Future<void>? abortTrigger,
    _VideoRequest? detail,
  }) {
    _add(automatic);
    detail?._add(automatic);
    if (abortTrigger == null) return result;
    return _untilAborted(
      result,
      abortTrigger,
      onAbort: () => _remove(automatic, detail: detail),
    );
  }
}

final videoRepositoryProvider = Provider<VideoRepository>((ref) {
  final filterEnabled = ref.watch(contentFilterEnabledProvider).value ?? true;
  final adapters = ref.watch(
    vodSourceRegistryProvider.select((state) => state.value?.adapterTable),
  );
  final repository = VideoRepositoryImpl(
    adapterResolver: adapters == null
        ? null
        : (source) => adapters[source.adapterType],
    contentFilterEnabled: filterEnabled,
    healthService: ref.read(sourceHealthServiceProvider),
  );
  ref.onDispose(repository.dispose);
  return repository;
});

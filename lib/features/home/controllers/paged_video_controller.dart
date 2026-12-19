import 'package:flutter/foundation.dart';
import '../../../data/video_repository.dart';
import '../../../data/vod_source/home_vod_browse_repository.dart';
import '../../../domain/video.dart';
import '../../../domain/video_feed.dart';
import '../../../domain/vod_source.dart';

class PagedVideoController extends ChangeNotifier {
  PagedVideoController(
    this.repository,
    this.source, {
    this.browseRepository,
    this.categoryId,
    this.keyword,
  });
  final VideoRepository repository;
  final HomeVodBrowseRepository? browseRepository;
  VodSource source;
  int? categoryId;
  String? keyword;
  VideoFeed feed = VideoFeed.updated;
  final List<Video> items = [];
  int _page = 0;
  bool hasMore = true;
  bool loading = false;
  String? error;
  Object? firstPageFailure;
  bool firstPageFromCache = false;
  int get generation => _generation;
  int _generation = 0;
  bool _disposed = false;

  /// 各分类/关键词首页结果的短时缓存，避免来回切换分类时重复请求。
  final Map<String, _FirstPageSnapshot> _firstPageCache = {};
  static const _firstPageCacheDuration = Duration(minutes: 2);

  String get _cacheKey => '${feed.name}|${categoryId ?? ''}|${keyword ?? ''}';

  HomeVodBrowseRepository? get _browse =>
      feed == VideoFeed.updated && (keyword?.trim().isEmpty ?? true)
      ? browseRepository
      : null;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> loadInitial({
    int? category,
    String? search,
    VideoFeed? selectedFeed,
    bool forceRefresh = false,
  }) async {
    final sameSelection =
        categoryId == category &&
        keyword == search &&
        (selectedFeed == null || selectedFeed == feed);
    categoryId = category;
    keyword = search;
    feed = selectedFeed ?? feed;
    _generation++;
    firstPageFromCache = false;
    firstPageFailure = null;
    if (!(forceRefresh && sameSelection && _browse != null)) {
      items.clear();
      _page = 0;
      hasMore = true;
    }
    error = null;
    if (!forceRefresh && _browse == null) {
      final cached = _firstPageCache[_cacheKey];
      if (cached != null &&
          DateTime.now().difference(cached.fetchedAt) <
              _firstPageCacheDuration) {
        items.addAll(cached.items);
        _page = cached.page;
        hasMore = cached.hasMore;
        loading = false;
        _notify();
        return;
      }
    }
    loading = true;
    _notify();
    await _load(1, _generation, forceRefresh: forceRefresh);
  }

  void reset() {
    _generation++;
    items.clear();
    _page = 0;
    hasMore = true;
    error = null;
    loading = false;
    _notify();
  }

  Future<void> refresh() => loadInitial(
    category: categoryId,
    search: keyword,
    selectedFeed: feed,
    forceRefresh: true,
  );

  Future<void> selectFeed(VideoFeed value) =>
      loadInitial(category: categoryId, search: keyword, selectedFeed: value);

  Future<void> revalidate() async {
    if (_disposed || loading || _browse == null) return;
    loading = true;
    await _load(1, _generation, revalidate: true);
  }

  Future<void> loadMore() async {
    if (loading || !hasMore) return;
    loading = true;
    error = null;
    _notify();
    await _load(_page + 1, _generation);
  }

  bool _isCurrent(int generation) => !_disposed && generation == _generation;

  void installPage(VideoPage page) {
    _generation++;
    firstPageFromCache = false;
    firstPageFailure = null;
    loading = false;
    _applyPage(page, replace: true);
    _notify();
  }

  void _applyPage(VideoPage result, {required bool replace}) {
    if (replace) items.clear();
    final known = items.map((item) => item.globalId).toSet();
    items.addAll(result.items.where((item) => known.add(item.globalId)));
    _page = result.page;
    hasMore = result.hasMore;
    error = null;
  }

  Future<void> _load(
    int page,
    int generation, {
    bool forceRefresh = false,
    bool revalidate = false,
  }) async {
    try {
      final browse = _browse;
      if (browse != null) {
        if (page == 1) {
          final result = await browse.firstPage(
            source,
            categoryId: categoryId,
            forceRefresh: forceRefresh,
            onStale: categoryId == null
                ? null
                : (snapshot) {
                    if (!_isCurrent(generation) || _page != 0) return;
                    _applyPage(snapshot, replace: true);
                    _notify();
                  },
          );
          if (!_isCurrent(generation)) return;
          // Leave an already paginated list intact until the next reload.
          if (revalidate && (_page > 1 || (result.fromCache && _page != 0))) {
            return;
          }
          firstPageFromCache = result.fromCache;
          if (result.value.items.isEmpty && items.isNotEmpty) {
            error = '暂时无法更新，已保留原内容';
            return;
          }
          _applyPage(result.value, replace: true);
        } else {
          final result = await browse.nextPage(
            source,
            page: page,
            categoryId: categoryId,
          );
          if (_isCurrent(generation)) _applyPage(result, replace: false);
        }
        return;
      }

      final hasSearch = keyword?.trim().isNotEmpty ?? false;
      final result = hasSearch
          ? await repository.fetchPage(
              source,
              page: page,
              categoryId: categoryId,
              keyword: keyword,
            )
          : await repository.fetchFeedPage(
              source,
              feed: feed,
              page: page,
              categoryId: categoryId,
            );
      if (!_isCurrent(generation)) return;
      _applyPage(result, replace: page == 1);
      if (page == 1) {
        _firstPageCache[_cacheKey] = _FirstPageSnapshot(
          items: List.of(items),
          page: _page,
          hasMore: hasMore,
          fetchedAt: DateTime.now(),
        );
      }
    } catch (e) {
      if (_isCurrent(generation)) {
        if (page == 1) firstPageFailure = e;
        error = page == 1 && items.isNotEmpty && _browse != null
            ? '暂时无法更新，已保留原内容'
            : e.toString();
      }
    } finally {
      if (_isCurrent(generation)) {
        loading = false;
        _notify();
      }
    }
  }
}

class _FirstPageSnapshot {
  const _FirstPageSnapshot({
    required this.items,
    required this.page,
    required this.hasMore,
    required this.fetchedAt,
  });

  final List<Video> items;
  final int page;
  final bool hasMore;
  final DateTime fetchedAt;
}

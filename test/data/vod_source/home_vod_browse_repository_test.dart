import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/home_vod_browse_repository.dart';
import 'package:jive/data/vod_source/vod_source_adapter.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/home/controllers/paged_video_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _source = _sourceAt('https://vod.example.test');

VodSource _sourceAt(String address) => VodSource(
  id: 'source',
  name: '测试源',
  baseUri: Uri.parse(address),
  adapterType: 'test',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Adapter adapter;
  late SourceHealthService health;
  late VideoRepositoryImpl repository;
  late DateTime now;
  late bool filter;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    adapter = _Adapter();
    now = DateTime.utc(2026, 11, 18);
    filter = true;
    health = SourceHealthService(clock: () => now);
    repository = VideoRepositoryImpl(
      adapterResolver: (_) => adapter,
      healthService: health,
    );
    addTearDown(health.dispose);
    addTearDown(repository.dispose);
  });

  HomeVodBrowseRepository openCache() => HomeVodBrowseRepository(
    readRepository: () => repository,
    filterEnabled: () => filter,
    health: health,
    now: () => now,
  );

  test(
    'empty refresh keeps snapshot and cursor without renewing TTL',
    () async {
      final controller = PagedVideoController(
        repository,
        _source,
        browseRepository: openCache(),
      );
      addTearDown(controller.dispose);
      await controller.loadInitial();
      adapter.pageCount = 3;
      await controller.loadMore();
      now = now.add(const Duration(minutes: 58));
      adapter.items = const [];
      await controller.refresh();
      expect(controller.items, hasLength(2));
      expect(controller.error, contains('已保留原内容'));
      final saved = await openCache().firstPage(_source);
      expect(saved.fromCache, isTrue);
      expect(saved.value.items.single.title, '目录 null 请求 1');
      adapter.items = null;
      await controller.loadMore();
      expect(adapter.pages, [1, 2, 1, 3]);
      now = now.add(const Duration(minutes: 2));
      expect((await openCache().firstPage(_source)).fromCache, isFalse);
    },
  );

  test(
    'browse discards invalid identities, blank titles and duplicates',
    () async {
      adapter.items = const [
        Video(id: '0', title: '错误源', sourceId: 'other'),
        Video(id: ' ', title: '空标识', sourceId: 'source'),
        Video(id: '2', title: ' ', sourceId: 'source'),
        Video(id: '4', title: '未命名视频', sourceId: 'source'),
        Video(id: '3', title: '影片', sourceId: 'source'),
        Video(id: '3', title: '重复', sourceId: 'source'),
      ];
      final page = await openCache().firstPage(_source);
      expect(page.value.items.map((v) => v.title), ['影片']);
      expect((await openCache().firstPage(_source)).value.items.single.id, '3');
    },
  );

  test(
    'legacy JSON with explicit blank source video ID cannot become a valid cached page',
    () async {
      final cache = openCache();
      await cache.firstPage(_source);
      final prefs = await SharedPreferences.getInstance();
      const key = 'home-vod-browse/v1';
      final records = jsonDecode(prefs.getString(key)!) as Map<String, dynamic>;
      records.values.single['payload']['items'][0]['sourceVideoId'] = '';
      await prefs.setString(key, jsonEncode(records));
      final result = await openCache().firstPage(_source);
      expect(result.fromCache, isTrue);
      expect(result.value.items, isEmpty);
    },
  );

  test(
    'fresh pages and categories survive reopening the local cache',
    () async {
      final first = openCache();
      await first.firstPage(_source, categoryId: 3);
      await first.categories(_source);
      now = now.add(const Duration(minutes: 59));

      final reopened = openCache();
      final page = await reopened.firstPage(_source, categoryId: 3);
      final categories = await reopened.categories(_source);
      expect(page.value.items.single.title, '目录 3 请求 1');
      expect(page.value.hasMore, isTrue);
      expect(categories.value.single.name, '影视');
      expect(adapter.pageCalls, 1);
      expect(adapter.categoryCalls, 1);

      await reopened.firstPage(_source);
      await reopened.firstPage(
        _sourceAt('https://moved.example.test'),
        categoryId: 3,
      );
      filter = false;
      await reopened.firstPage(_source, categoryId: 3);
      await reopened.categories(_source);
      expect(adapter.pageCalls, 4);
      expect(adapter.categoryCalls, 2);
    },
  );

  test(
    'old generated titles and unusable plugin identities are rechecked',
    () async {
      final prefs = await SharedPreferences.getInstance();
      for (final (type, id, title) in [
        ('age_v2', '12', '12'),
        ('olevod_v1', '12', '12'),
        ('syncnext_plugin', '12', '影片'),
        ('syncnext_plugin', 'https://vod.example.test/v/12.html', '12'),
      ]) {
        final source = VodSource(
          id: _source.id,
          name: _source.name,
          baseUri: _source.baseUri,
          adapterType: type,
        );
        final key = jsonEncode([
          source.id,
          connectionFingerprint(source),
          true,
          'page',
          null,
          1,
        ]);
        await prefs.setString(
          'home-vod-browse/v1',
          jsonEncode({
            key: {
              'fetchedAt': now.toIso8601String(),
              'payload': {
                'items': [
                  Video(id: id, title: title, sourceId: source.id).toJson(),
                ],
                'page': 1,
                'pageCount': 1,
              },
            },
          }),
        );
        final page = await openCache().firstPage(source);
        expect(page.fromCache, isTrue);
        expect(page.value.items, isEmpty, reason: '$type $id');
      }
    },
  );

  test(
    'a filter change invalidates an in-flight write under the old key',
    () async {
      final unfiltered = VideoRepositoryImpl(
        contentFilterEnabled: false,
        adapterResolver: (_) => adapter,
        healthService: health,
      );
      addTearDown(unfiltered.dispose);
      filter = false;
      final cache = HomeVodBrowseRepository(
        readRepository: () => unfiltered,
        filterEnabled: () => filter,
        health: health,
      );
      adapter.items = const [
        Video(id: '1', sourceId: 'source', title: '影片'),
        Video(id: '2', sourceId: 'source', title: '其他影片', category: '午夜剧场'),
      ];
      final paused = adapter.pause = Completer<void>();
      final request = cache.firstPage(_source);
      await Future<void>.delayed(Duration.zero);
      expect(adapter.pageCalls, 1);
      filter = true;
      paused.complete();
      await request.catchError((Object e) {
        expect(
          SourceHealthService.classifyError(e),
          SourceFailureReason.cancelled,
        );
        return (
          value: const VideoPage(items: [], page: 1, pageCount: 1),
          fromCache: false,
        );
      });
      filter = false;
      final fresh = await cache.firstPage(_source);
      expect(fresh.fromCache, isFalse);
      expect(fresh.value.items, hasLength(2));
    },
  );

  test(
    'expired reads show saved data while sharing one network request',
    () async {
      final cache = openCache();
      await cache.firstPage(_source);
      now = now.add(const Duration(hours: 1));
      final pending = adapter.pause = Completer<void>();
      final stale = Completer<VideoPage>();
      final background = cache.firstPage(_source, onStale: stale.complete);
      final manual = cache.firstPage(_source, forceRefresh: true);
      expect((await stale.future).items.single.title, '目录 null 请求 1');
      pending.complete();
      expect((await background).value.items.single.title, '目录 null 请求 2');
      expect((await manual).value.items.single.title, '目录 null 请求 2');
      expect(adapter.pageCalls, 2);
    },
  );

  test(
    'pull refresh bypasses fresh data and keeps it on rate limiting',
    () async {
      final cache = openCache();
      final controller = PagedVideoController(
        repository,
        _source,
        browseRepository: cache,
      );
      addTearDown(controller.dispose);
      await controller.loadInitial();
      await controller.refresh();
      expect(controller.items.single.title, '目录 null 请求 2');

      adapter.rateLimited = true;
      await controller.refresh();
      expect(controller.items.single.title, '目录 null 请求 2');
      expect(controller.error, isNotNull);
      await controller.refresh();
      await expectLater(
        cache.categories(_source),
        throwsA(isA<VideoDataException>()),
      );
      expect(adapter.pageCalls, 3);
      expect(adapter.categoryCalls, 0);
    },
  );
}

class _Adapter implements VodSourceAdapter {
  final pages = <int>[];
  int pageCount = 2;
  List<Video>? items;
  int pageCalls = 0;
  int categoryCalls = 0;
  Completer<void>? pause;
  bool rateLimited = false;

  @override
  String get adapterType => 'test';

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    final call = ++pageCalls;
    pages.add(page);
    if (rateLimited) {
      throw const VideoDataException(
        '服务器响应异常（429）',
        healthReason: SourceFailureReason.rateLimited,
        statusCode: 429,
      );
    }
    await pause?.future;
    return VideoPage(
      items:
          items ??
          [
            Video(
              id: '$call',
              sourceId: source.id,
              title: '目录 $categoryId 请求 $call',
            ),
          ],
      page: page,
      pageCount: pageCount,
    );
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async {
    categoryCalls++;
    return const [VideoCategory(id: 3, name: '影视')];
  }

  @override
  Future<Video> fetchDetail(VodSource source, VideoRef ref) =>
      throw UnimplementedError();

  @override
  Future<Video> resolvePlayback(VodSource source, VideoRef ref) =>
      throw UnimplementedError();
}

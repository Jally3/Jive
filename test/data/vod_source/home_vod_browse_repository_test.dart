import 'dart:async';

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
    if (rateLimited) {
      throw const VideoDataException(
        '服务器响应异常（429）',
        healthReason: SourceFailureReason.rateLimited,
        statusCode: 429,
      );
    }
    await pause?.future;
    return VideoPage(
      items: [Video(id: '$call', title: '目录 $categoryId 请求 $call')],
      page: page,
      pageCount: 2,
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

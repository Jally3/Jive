import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/playback/ad_filter.dart';
import 'package:jive/data/cache/cache_index.dart';
import 'package:jive/data/cache/cache_manager.dart';
import 'package:jive/data/cache/content_key.dart';
import 'package:jive/data/playback/hls_parser.dart';
import 'package:jive/data/playback/local_proxy.dart';
import 'package:jive/data/playback/playback_session.dart';
import 'package:jive/data/playback/trace/playback_startup_trace.dart';
import 'package:jive/data/playback/trace/playback_trace_config.dart';
import 'package:jive/data/playback/trace/playback_trace_stage.dart';
import 'package:jive/features/settings/playback_trace/playback_trace_report.dart';
import 'package:jive/domain/playback_selection.dart';
import 'package:jive/domain/playback_source.dart';
import 'package:jive/domain/playback_status.dart';
import 'package:jive/domain/video.dart';

const _gb = 1 << 30;

class _FakeDiskSpace implements DiskSpaceProvider {
  @override
  Future<int> availableBytes() async => 20 * _gb;
  @override
  Future<int?> platformCacheLimitBytes() async => null;
  @override
  Future<int?> totalCapacityBytes() async => 64 * _gb;
}

final _segmentId = 'sha256:${'a' * 64}';

PlaybackSelection _selection({
  String episodeId = '1',
  String episodeIdentity = 'ep',
  String title = '影片',
  String url = 'https://cdn.example.com/a.m3u8',
}) => PlaybackSelection(
  sourceId: 's',
  sourceVideoId: 'v',
  title: title,
  playbackLineIdentity: 'line',
  episodeIdentity: episodeIdentity,
  episode: Episode(
    id: episodeId,
    name: '第$episodeId集',
    url: url,
    identity: episodeIdentity,
  ),
  playbackSource: PlaybackSource(
    url: Uri.parse(url),
    format: PlaybackFormat.hls,
  ),
);

void main() {
  late Directory tempDir;
  late CacheIndexStore store;
  late CacheManager manager;
  late LocalProxyServer proxy;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('jive_session_test');
    store = CacheIndexStore(tempDir);
    manager = CacheManager(store: store, diskSpace: _FakeDiskSpace());
    await manager.initialize();
    proxy = LocalProxyServer();
    await proxy.start();
  });

  tearDown(() async {
    await manager.flush();
    await proxy.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test(
    'manifest rejection reaches the player as a structured HTTP status',
    () async {
      final client = MockClient((_) async => http.Response('', 410));
      final preparation = await PlaybackSession.prepare(
        selection: _selection(),
        proxy: proxy,
        parser: HlsParser(client: client),
        client: client,
      );
      expect(preparation.session, isNull);
      expect(preparation.addressHttpStatusCode, 410);
    },
  );

  test('full cache offline hit does not contact the network', () async {
    final selection = _selection();
    final contentKey = ContentKeyBuilder().build(
      ContentKeyParts(
        sourceId: selection.sourceId,
        sourceVideoId: selection.sourceVideoId,
        playbackLineIdentity: selection.playbackLineIdentity,
        episodeIdentity: selection.episodeIdentity,
      ),
    );
    final entry = await manager.upsertEntry(
      CacheEntry(
        contentKeyVersion: contentKey.version,
        contentKeyHash: contentKey.hash,
        revisionKeyHash: 'rk',
        manifestFingerprint: 'fp',
        manifestBaseUrl: 'https://cdn.example.com/a.m3u8',
        sourceId: selection.sourceId,
        sourceVideoId: selection.sourceVideoId,
        title: selection.title,
        playbackLineIdentity: selection.playbackLineIdentity,
        playbackLineName: '',
        episodeIdentity: selection.episodeIdentity,
        episodeId: selection.episode.id,
        episodeName: selection.episode.name,
      ),
    );
    await manager.setExpectations(entry.key, 1);
    final lease = await manager.reserve(entry.key, 100);
    await lease?.commitResource(resourceId: _segmentId, size: 100, ext: 'ts');
    final resFile = store.resourceFile(contentKey.hash, 'rk', _segmentId, 'ts');
    await resFile.parent.create(recursive: true);
    await resFile.writeAsBytes(List.filled(100, 0));
    await store.saveProxyManifest(
      contentKey.hash,
      'rk',
      '#EXTM3U\n#EXTINF:4.0,\n/play/oldtoken/res/$_segmentId\n#EXT-X-ENDLIST\n',
    );

    // 任何网络请求都抛错：离线命中不应访问远端。
    final throwing = MockClient(
      (request) async => throw StateError('no network'),
    );
    final preparation = await PlaybackSession.prepare(
      selection: selection,
      proxy: proxy,
      parser: HlsParser(client: throwing),
      client: throwing,
      cacheManager: manager,
      store: store,
    );

    final session = preparation.session;
    expect(preparation.status.mode, PlaybackMode.cachePlayback);
    expect(session, isNotNull);
    expect(session!.route.fetcher, isNotNull);
    expect(session.proxyManifestUrl, contains(session.token));
    expect(
      session.route.proxyManifest,
      contains('/play/${session.token}/res/$_segmentId'),
    );

    // 离线会话关闭后释放缓存引用。
    await session.close(proxy);

    // Providers can reuse both the slot and the manifest path.
    for (final other in [
      _selection(title: '影片 第二季'),
      _selection(episodeId: '2'),
    ]) {
      final mismatch = await PlaybackSession.prepare(
        selection: other,
        proxy: proxy,
        parser: HlsParser(client: throwing),
        client: throwing,
        cacheManager: manager,
        store: store,
        cacheOnly: true,
      );
      await mismatch.session?.close(proxy);
      expect(mismatch.session, isNull);
      expect(mismatch.status.reason, PlaybackFallbackReason.cacheUnavailable);
    }
  });

  test('offline-only cache miss never contacts the network', () async {
    var requested = false;
    final client = MockClient((request) async {
      requested = true;
      return http.Response('unexpected', 200);
    });

    final preparation = await PlaybackSession.prepare(
      selection: _selection(),
      proxy: proxy,
      parser: HlsParser(client: client),
      client: client,
      cacheManager: manager,
      store: store,
      offlineOnly: true,
    );

    expect(preparation.session, isNull);
    expect(preparation.status.reason, PlaybackFallbackReason.cacheUnavailable);
    expect(requested, isFalse);
  });

  test('cache-only precheck does not resolve a manifest on miss', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('unexpected', 200);
    });
    for (final withCache in [true, false]) {
      final preparation = await PlaybackSession.prepare(
        selection: _selection(),
        proxy: proxy,
        parser: HlsParser(client: client),
        client: client,
        cacheManager: withCache ? manager : null,
        store: withCache ? store : null,
        cacheOnly: true,
      );
      expect(preparation.session, isNull);
      expect(
        preparation.status.reason,
        PlaybackFallbackReason.cacheUnavailable,
      );
    }
    expect(requests, 0);
  });

  test(
    'trace separates master/media network, parsing and cache preparation',
    () async {
      final selection = _selection(url: 'https://cdn.example.com/master.m3u8');
      final trace = PlaybackStartupTrace.maybeStart(
        videoTitle: selection.title,
        sourceId: selection.sourceId,
        sourceVideoId: selection.sourceVideoId,
        episode: selection.episode,
        offlineOnly: false,
      )!;
      final messages = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null) messages.add(message);
      };
      addTearDown(() => debugPrint = originalDebugPrint);
      final requests = <String>[];
      final client = MockClient((request) async {
        requests.add(request.url.path);
        return http.Response(
          request.url.path.endsWith('master.m3u8')
              ? '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=100000\nmedia.m3u8\n'
              : '#EXTM3U\n#EXTINF:4.0,\nsegment.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      });
      final parent = trace.startStage(PlaybackTraceStage.hlsSessionPrepare);
      final preparation = await PlaybackSession.prepare(
        selection: selection,
        proxy: proxy,
        parser: HlsParser(
          client: client,
          adFilter: const AdFilter(enabled: true),
          startupTrace: trace,
        ),
        client: client,
        cacheManager: manager,
        store: store,
        startupTrace: trace,
      );
      trace.finishStage(parent);
      trace.complete();
      expect(preparation.session, isNotNull);
      await preparation.session!.close(proxy);
      expect(requests, ['/master.m3u8', '/media.m3u8']);
      final report = parsePlaybackTraceLogs(messages.join('\n')).single;
      expect(
        report.stages.where(
          (stage) => stage.name == PlaybackTraceStage.hlsManifestFetch,
        ),
        hasLength(2),
      );
      expect(
        report.stages.where(
          (stage) => stage.name == PlaybackTraceStage.hlsManifestParse,
        ),
        hasLength(2),
      );
      for (final name in [
        PlaybackTraceStage.sessionCacheLookup,
        PlaybackTraceStage.hlsProxyPlan,
        PlaybackTraceStage.sessionCacheEntry,
        PlaybackTraceStage.sessionCachePersist,
        PlaybackTraceStage.sessionCacheAcquire,
      ]) {
        expect(
          report.stages.singleWhere((stage) => stage.name == name).parent,
          PlaybackTraceStage.hlsSessionPrepare,
        );
      }
      expect(
        report.stages
            .singleWhere(
              (stage) => stage.name == PlaybackTraceStage.hlsAdFilter,
            )
            .parent,
        PlaybackTraceStage.hlsManifestParse,
      );
      expect(
        jsonEncode(report.raw),
        isNot(contains('https://cdn.example.com')),
      );
      expect(
        (report.raw['stages'] as List).every(
          (stage) => stage['startedAtMs'] is num,
        ),
        isTrue,
      );
    },
    skip: !PlaybackTraceConfig.enabled,
  );

  test(
    'online prepare persists the proxy manifest for later offline use',
    () async {
      final selection = _selection();
      final client = MockClient((request) async {
        return http.Response(
          '#EXTM3U\n#EXTINF:4.0,\nhttps://cdn.example.com/seg0.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      });
      final preparation = await PlaybackSession.prepare(
        selection: selection,
        proxy: proxy,
        parser: HlsParser(client: client),
        client: client,
        cacheManager: manager,
        store: store,
      );
      final session = preparation.session;
      expect(preparation.status.mode, PlaybackMode.streamingAndCaching);
      expect(session, isNotNull);
      await session!.close(proxy);
      final conflict = await PlaybackSession.prepare(
        selection: _selection(title: '影片 第二季'),
        proxy: proxy,
        parser: HlsParser(client: client),
        client: client,
        cacheManager: manager,
        store: store,
      );
      expect(conflict.status.mode, PlaybackMode.direct);
      expect(conflict.session, isNull);
      expect((await manager.stats()).entries.single.title, '影片');
      await manager.flush();

      // 再次初始化后应能找到离线条目且代理 manifest 已落盘。
      final restored = CacheManager(store: store, diskSpace: _FakeDiskSpace());
      await restored.initialize();
      final contentKey = ContentKeyBuilder().build(
        ContentKeyParts(
          sourceId: selection.sourceId,
          sourceVideoId: selection.sourceVideoId,
          playbackLineIdentity: selection.playbackLineIdentity,
          episodeIdentity: selection.episodeIdentity,
        ),
      );
      final hit = await restored.findOffline(
        contentKey.hash,
        'https://cdn.example.com/a.m3u8',
      );
      // 未下载任何资源，不应离线可播（但条目存在）。
      expect(hit, isNull);
      expect(await restored.stats(), isNotNull);
    },
  );

  test('next episode creates and runs a fresh prefetcher', () async {
    final fetchedSegments = <String>[];
    final client = MockClient((request) async {
      if (request.url.path.endsWith('.m3u8')) {
        final episode = request.url.pathSegments.last.split('.').first;
        return http.Response(
          '#EXTM3U\n'
          '#EXT-X-TARGETDURATION:4\n'
          '#EXTINF:4.0,\n'
          'https://cdn.example.com/$episode-seg.ts\n'
          '#EXT-X-ENDLIST\n',
          200,
        );
      }
      fetchedSegments.add(request.url.path);
      return http.Response.bytes([0x47, 0, 0, 0], 200);
    });

    final firstPreparation = await PlaybackSession.prepare(
      selection: _selection(
        episodeId: '1',
        episodeIdentity: 'ep-1',
        url: 'https://cdn.example.com/ep1.m3u8',
      ),
      proxy: proxy,
      parser: HlsParser(client: client),
      client: client,
      cacheManager: manager,
      store: store,
    );
    final firstSession = firstPreparation.session!;
    final firstPrefetcher = firstSession.buildPrefetcher(
      windowSize: () => const Duration(minutes: 10),
    );
    expect(firstPrefetcher, isNotNull);
    await firstPrefetcher!.prefetch(fromPosition: Duration.zero);
    await firstSession.close(proxy);

    final secondPreparation = await PlaybackSession.prepare(
      selection: _selection(
        episodeId: '2',
        episodeIdentity: 'ep-2',
        url: 'https://cdn.example.com/ep2.m3u8',
      ),
      proxy: proxy,
      parser: HlsParser(client: client),
      client: client,
      cacheManager: manager,
      store: store,
    );
    final secondSession = secondPreparation.session!;
    final secondPrefetcher = secondSession.buildPrefetcher(
      windowSize: () => const Duration(minutes: 10),
    );
    expect(secondPrefetcher, isNotNull);
    expect(identical(firstPrefetcher, secondPrefetcher), isFalse);
    await secondPrefetcher!.prefetch(fromPosition: Duration.zero);

    expect(fetchedSegments, ['/ep1-seg.ts', '/ep2-seg.ts']);
    await secondSession.close(proxy);
  });

  test(
    'online prepare with ad filter persists filtered manifest and timeline',
    () async {
      final selection = _selection();
      const media = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXTINF:4.0,
https://cdn.example.com/movie/0000.ts
#EXTINF:4.0,
https://cdn.example.com/movie/0001.ts
#EXT-X-DISCONTINUITY
#EXTINF:1.7,
https://cdn.example.com/ads/0001.ts
#EXTINF:1.7,
https://cdn.example.com/ads/0002.ts
#EXT-X-DISCONTINUITY
#EXTINF:4.0,
https://cdn.example.com/movie/0002.ts
#EXTINF:4.0,
https://cdn.example.com/movie/0003.ts
#EXT-X-ENDLIST
''';
      final client = MockClient((request) async => http.Response(media, 200));
      final preparation = await PlaybackSession.prepare(
        selection: selection,
        proxy: proxy,
        parser: HlsParser(
          client: client,
          adFilter: const AdFilter(enabled: true),
        ),
        client: client,
        cacheManager: manager,
        store: store,
      );

      final session = preparation.session;
      expect(preparation.status.mode, PlaybackMode.streamingAndCaching);
      expect(session, isNotNull);
      final mapping = session!.timelineMapping;
      expect(mapping, isNotNull);
      expect(session.filterVersion, 1);
      expect(session.timelineVersion, adTimelineVersion);
      // 过滤后 4 个正片分片共 16000ms，移除 2 个广告分片共 3400ms。
      expect(session.originalDurationMs, 19400);
      expect(mapping!.removedMs, 3400);
      // 过滤轴 8100ms ↔ 原始轴 11500ms（广告块位于原始轴 8000~11400ms）。
      expect(
        mapping.filteredToSource(const Duration(milliseconds: 8100)),
        const Duration(milliseconds: 11500),
      );
      expect(
        mapping.sourceToFiltered(const Duration(milliseconds: 11500)),
        const Duration(milliseconds: 8100),
      );
      // 代理 manifest 为过滤版，不含广告分片地址。
      expect(session.route.proxyManifest, isNot(contains('ads/')));

      // 落盘：代理 manifest 为过滤版，源 manifest 保留广告，时间轴已保存。
      final fetcher = session.route.fetcher!;
      final ck = fetcher.contentKeyHash!;
      final rk = fetcher.revisionKeyHash!;
      final savedProxy = await store.loadProxyManifest(ck, rk);
      expect(savedProxy, isNot(contains('ads/')));
      final savedSource = await store.loadSourceManifest(ck, rk);
      expect(savedSource, contains('ads/0001.ts'));
      final timelineFile = File(
        '${store.entryDir(ck, rk).path}/$cacheTimelineFileName',
      );
      expect(await timelineFile.exists(), isTrue);

      await session.close(proxy);
    },
  );
}

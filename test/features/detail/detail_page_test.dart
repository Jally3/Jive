import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/data/download/download_providers.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/playback/prefetch_policy.dart';
import 'package:jive/data/playback/skip_policy.dart';
import 'package:jive/data/history_repository.dart';
import 'package:jive/data/library_repository.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/adapters/mac_cms_v10_adapter.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/data/vod_source/vod_source_health_provider.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/playback_selection.dart';
import 'package:jive/domain/player_exit_result.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/domain/watch_record.dart';
import 'package:jive/features/detail/detail_page.dart';
import 'package:jive/features/detail/detail_more_sources_sheet.dart';
import 'package:jive/features/detail/widgets/detail_download_sheet.dart';
import 'package:jive/features/detail/widgets/detail_source_section.dart';
import 'package:jive/features/player/player_page.dart';
import 'package:jive/shared/is_tv.dart';
import 'package:jive/shared/episode_grid.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

VodSource _src(String id, String name) => VodSource(
  id: id,
  name: name,
  baseUri: Uri.parse('https://$id.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
);

final _sources = [
  _src('legacy', '示例'),
  _src('sa', '来源A'),
  _src('sb', '来源B'),
  _src('sc', '来源C'),
  _src('sd', '来源D'),
];

const _entryVideo = Video(id: '1', title: '测试剧集', sourceId: 'legacy');

List<Episode> _episodes(int count) => List.generate(
  count,
  (i) => Episode(
    id: '${i + 1}',
    name: '第${i + 1}集',
    url: 'https://example.com/$i.m3u8',
  ),
);

class _FakeDetailRepository implements VideoRepository {
  _FakeDetailRepository({
    this.activeEpisodes = 36,
    this.failSources = const {},
  });

  final int activeEpisodes;
  final Set<String> failSources;
  Completer<Video>? resolutionGate;
  final searchGates = <String, Completer<VideoPage>>{};

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    if (searchGates[source.id] case final gate?) return gate.future;
    switch (source.id) {
      case 'sa':
        return VideoPage(
          items: [Video(id: '9', title: '测试剧集', sourceId: 'sa')],
          page: 1,
          pageCount: 1,
        );
      case 'sc':
        throw const VideoDataException('请求失败');
      default:
        return const VideoPage(items: [], page: 1, pageCount: 1);
    }
  }

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    if (failSources.contains(source.id)) {
      throw const VideoDataException('请求失败');
    }
    final episodes = _episodes(activeEpisodes);
    return Video(
      id: ref.sourceVideoId,
      title: '测试剧集',
      sourceId: source.id,
      episodes: episodes,
      playbackLines: [
        PlaybackLine(
          id: 'line',
          name: 'm3u8',
          identity: 'line',
          episodes: episodes,
        ),
      ],
    );
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => resolutionGate?.future ?? fetchDetail(source, ref);
}

class _DownloadSnapshotRepository extends _FakeDetailRepository {
  _DownloadSnapshotRepository() : super(activeEpisodes: 3);
  Completer<Video>? alternateResolutionGate;

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    final original = await super.fetchDetail(source, ref);
    var episodes = [
      for (final episode in original.episodes)
        Episode(
          id: episode.id,
          name: episode.name,
          url: episode.url,
          identity: '${source.id}:${episode.name}',
        ),
    ];
    if (source.id == 'sa') episodes = episodes.reversed.toList();
    return original.copyWith(
      episodes: episodes,
      playbackLines: [
        PlaybackLine(
          id: 'line',
          name: 'm3u8',
          identity: 'line',
          episodes: episodes,
        ),
      ],
    );
  }

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => source.id == 'legacy' && resolutionGate != null
      ? resolutionGate!.future
      : source.id == 'sa' && alternateResolutionGate != null
      ? alternateResolutionGate!.future
      : fetchDetail(source, ref);
}

class _SplitLineRepository extends _FakeDetailRepository {
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    const lower = Episode(
      id: '1',
      name: '第1集（下）',
      identity: 'lower',
      url: 'https://cdn.example.com/lower.m3u8',
    );
    const upper = Episode(
      id: '1',
      name: '第1集（上）',
      identity: 'upper',
      url: 'https://cdn.example.com/upper.m3u8',
    );
    return _entryVideo.copyWith(
      episodes: const [lower],
      playbackLines: const [
        PlaybackLine(
          id: '0',
          identity: 'preferred',
          name: 'HLS',
          episodes: [upper],
        ),
        PlaybackLine(
          id: '1',
          identity: 'original',
          name: 'HLS',
          episodes: [lower],
        ),
      ],
    );
  }

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => throw const VideoDataException('离线');
}

class _RecordingDownloadManager implements DownloadTaskManager {
  final enqueued = <PlaybackSelection>[];
  String? conflictingEpisode;
  @override
  List<DownloadTask> tasks = [];

  @override
  Future<PlaybackSelection?> selectionForTask(DownloadTask task) async =>
      task.selectionWithUrl(Uri.parse(task.playbackUrl));

  Completer<void>? firstEnqueueGate;

  @override
  Future<DownloadTask> enqueue(PlaybackSelection selection) async {
    if (selection.episode.name == conflictingEpisode) {
      throw const FormatException('已有下载使用相同标识');
    }
    enqueued.add(selection);
    if (enqueued.length == 1) await firstEnqueueGate?.future;
    return DownloadTask(
      taskId: selection.episodeIdentity,
      sourceId: selection.sourceId,
      sourceVideoId: selection.sourceVideoId,
      title: selection.title,
      playbackLineIdentity: selection.playbackLineIdentity,
      episodeIdentity: selection.episodeIdentity,
      episodeId: selection.episode.id,
      episodeName: selection.episode.name,
      status: DownloadTaskStatus.queued,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _container(
  _FakeDetailRepository repository, {
  bool delayRegistry = false,
  bool isTv = false,
  List<DownloadTask> downloadTasks = const [],
  DownloadTaskManager? downloadManager,
}) => ProviderContainer(
  overrides: [
    videoRepositoryProvider.overrideWithValue(repository),
    if (downloadManager != null)
      downloadManagerProvider.overrideWith((_) async => downloadManager),
    vodSourceRegistryProvider.overrideWith((ref) async {
      if (delayRegistry) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return VodSourceRegistry(_sources, const {});
    }),
    isTvProvider.overrideWith((ref) async => isTv),
    downloadTasksProvider.overrideWith((ref) => Stream.value(downloadTasks)),
  ],
);

Future<void> _pumpDetailPage(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: VideoDetailPage(video: _entryVideo)),
    ),
  );
  await tester.pump();
}

Future<void> _scrollDetailTo(WidgetTester tester, double offset) async {
  final scrollable = tester
      .stateList<ScrollableState>(find.byType(Scrollable))
      .firstWhere(
        (state) =>
            state.position.axis == Axis.vertical &&
            state.position.maxScrollExtent > 0,
      );
  scrollable.position.jumpTo(
    offset.clamp(0, scrollable.position.maxScrollExtent).toDouble(),
  );
  await tester.pump();
}

Future<void> _scrollDetailToBottom(WidgetTester tester) =>
    _scrollDetailTo(tester, double.infinity);

class _FakeHistoryRepository extends HistoryRepository {
  @override
  Future<List<WatchRecord>> load() async => const [];

  @override
  Future<void> save(WatchRecord record) async {}

  @override
  Future<void> remove(String globalId) async {}

  @override
  Future<void> clear() async {}
}

class _FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  final List<DataSource> dataSources = [];
  final Map<int, StreamController<VideoEvent>> _streams = {};
  int _nextPlayerId = 0;

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final playerId = _nextPlayerId++;
    final stream = StreamController<VideoEvent>();
    _streams[playerId] = stream;
    dataSources.add(options.dataSource);
    stream.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        size: const Size(160, 90),
        duration: const Duration(minutes: 10),
      ),
    );
    return playerId;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> init() async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => ColoredBox(
    key: ValueKey('fake-video-${options.playerId}'),
    color: Colors.black,
  );
}

class _FakeWakelockPlatform extends WakelockPlusPlatformInterface {
  @override
  Future<bool> get enabled async => false;

  @override
  Future<void> toggle({required bool enable}) async {}
}

({_FakeVideoPlayerPlatform video, VoidCallback restore})
_installPlayerPlatforms() {
  final originalVideo = VideoPlayerPlatform.instance;
  final originalWakelock = WakelockPlusPlatformInterface.instance;
  final video = _FakeVideoPlayerPlatform();
  VideoPlayerPlatform.instance = video;
  WakelockPlusPlatformInterface.instance = _FakeWakelockPlatform();
  return (
    video: video,
    restore: () {
      VideoPlayerPlatform.instance = originalVideo;
      WakelockPlusPlatformInterface.instance = originalWakelock;
    },
  );
}

ProviderContainer _playerAwareContainer(
  VideoRepository repository, {
  HistoryRepository? history,
  DownloadTaskManager? downloads,
}) => ProviderContainer(
  overrides: [
    videoRepositoryProvider.overrideWithValue(repository),
    historyRepositoryProvider.overrideWithValue(
      history ?? _FakeHistoryRepository(),
    ),
    vodSourceRegistryProvider.overrideWith(
      (ref) async => VodSourceRegistry(_sources, const {}),
    ),
    downloadTasksProvider.overrideWith(
      (ref) => Stream.value(const <DownloadTask>[]),
    ),
    downloadManagerProvider.overrideWith(
      (ref) async => downloads ?? (throw StateError('unused')),
    ),
    prefetchAheadProvider.overrideWithValue(Duration.zero),
  ],
);

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition was not reached',
}) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  if (!condition()) fail(reason);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'pending playback information shows progress and failure clears it',
    (tester) async {
      final repository = _FakeDetailRepository(activeEpisodes: 2);
      repository.resolutionGate = Completer<Video>();
      final container = _playerAwareContainer(repository);
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await _pumpDetailPage(tester, container);
      await tester.pump();
      await tester.tap(find.text('播放 第1集'));
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        find.byKey(const ValueKey('detail-playback-loading')),
        findsNothing,
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('正在获取播放信息…'), findsOneWidget);
      repository.resolutionGate!.completeError(
        const VideoDataException('连接失败'),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('detail-playback-loading')),
        findsNothing,
      );
      expect(find.byType(PlayerPage), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('leaving detail cancels pending playback progress updates', (
    tester,
  ) async {
    final repository = _FakeDetailRepository(activeEpisodes: 2);
    repository.resolutionGate = Completer<Video>();
    final container = _playerAwareContainer(repository);
    addTearDown(container.dispose);
    await container.read(vodSourceRegistryProvider.future);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    await tester.tap(find.text('播放 第1集'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox.shrink());
    repository.resolutionGate!.completeError(const VideoDataException('连接失败'));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('detail-playback-loading')), findsNothing);
  });

  testWidgets(
    'Syncnext retains the selected card title across detail and playback',
    (tester) async {
      final platforms = _installPlayerPlatforms();
      addTearDown(platforms.restore);
      final plugin = VodSource(
        id: 'legacy',
        name: 'plugin',
        baseUri: _sources.first.baseUri,
        adapterType: 'syncnext_plugin',
      );
      final repository = _DownloadSnapshotRepository();
      final response = (await repository.fetchDetail(
        plugin,
        _entryVideo.ref,
      )).copyWith(title: '1');
      repository.resolutionGate = Completer<Video>()..complete(response);
      final container = ProviderContainer(
        overrides: [
          videoRepositoryProvider.overrideWithValue(repository),
          vodSourceRegistryProvider.overrideWith(
            (_) async => VodSourceRegistry([plugin], const {}),
          ),
          downloadManagerProvider.overrideWith(
            (_) async => _RecordingDownloadManager(),
          ),
          downloadTasksProvider.overrideWith(
            (_) => Stream.value(const <DownloadTask>[]),
          ),
          historyRepositoryProvider.overrideWithValue(_FakeHistoryRepository()),
          prefetchAheadProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await _pumpDetailPage(tester, container);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('detail-play-button')));
      await _pumpUntil(
        tester,
        () => find.byType(PlayerPage).evaluate().isNotEmpty,
      );
      final player = tester.widget<PlayerPage>(find.byType(PlayerPage));
      expect(player.video.title, '测试剧集');
      expect(player.selection?.title, '测试剧集');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'a conflicting MacCMS refresh cannot be replayed from the detail cache',
    (tester) async {
      final platforms = _installPlayerPlatforms();
      addTearDown(platforms.restore);
      var requests = 0;
      final adapter = MacCmsV10Adapter(
        MockClient((_) async {
          final conflict = ++requests == 2;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'code': 1,
                'list': [
                  {
                    'vod_id': '1',
                    'vod_name': conflict ? '测试剧集 第二季' : '测试剧集',
                    'vod_play_from': 'mp4',
                    'vod_play_url': conflict
                        ? r'第1集$https://cdn.example.com/wrong.mp4'
                        : r'第1集$https://cdn.example.com/right.mp4',
                  },
                ],
              }),
            ),
            200,
          );
        }),
      );
      final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
      final container = _playerAwareContainer(repository);
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      try {
        await _pumpDetailPage(tester, container);
        await tester.pump();
        final wrong = await repository.resolvePlayback(
          _sources.first,
          _entryVideo.ref,
          forceRefresh: true,
        );
        expect(wrong.title, '测试剧集 第二季');
        await tester.tap(find.text('播放 第1集'));
        await tester.pump();
        await tester.pump();
        expect(find.byType(PlayerPage), findsNothing);
        expect(platforms.video.dataSources, isEmpty);
        await tester.tap(find.text('播放 第1集'));
        await _pumpUntil(tester, () => platforms.video.dataSources.isNotEmpty);
        expect(
          platforms.video.dataSources.single.uri,
          'https://cdn.example.com/right.mp4',
        );
        expect(requests, 3);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        repository.dispose();
      }
    },
  );

  testWidgets(
    'a reused video id cannot replace the title when opening detail',
    (tester) async {
      final repository = _FakeDetailRepository(activeEpisodes: 2);
      final container = _playerAwareContainer(repository);
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: VideoDetailPage(
              video: _entryVideo.copyWith(title: '测试剧集 第二季'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail-play-button')), findsNothing);
      expect(find.textContaining('同一影片'), findsOneWidget);
    },
  );

  testWidgets(
    'a reused video id cannot enqueue another season from a fresh response',
    (tester) async {
      final repository = _DownloadSnapshotRepository();
      final wrong = await repository.fetchDetail(
        _sources.first,
        _entryVideo.ref,
      );
      repository.resolutionGate = Completer<Video>()
        ..complete(wrong.copyWith(title: '测试剧集 第二季'));
      final manager = _RecordingDownloadManager();
      final container = _container(repository, downloadManager: manager);
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await _pumpDetailPage(tester, container);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('detail-download-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-download-button')));
      await tester.pumpAndSettle();
      expect(manager.enqueued, isEmpty);
      expect(find.textContaining('同一影片'), findsOneWidget);
    },
  );

  testWidgets(
    'MacCMS detail reuses its response and filtered episodes do not play another episode',
    (tester) async {
      final platforms = _installPlayerPlatforms();
      addTearDown(platforms.restore);
      var requests = 0;
      final adapter = MacCmsV10Adapter(
        MockClient((_) async {
          requests++;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'code': 1,
                'list': [
                  {
                    'vod_id': '1',
                    'vod_name': '测试剧集',
                    'vod_play_from': 'mp4',
                    'vod_play_url':
                        r'第1集$http://cdn.example.com/1.mp4#第2集$https://cdn.example.com/2.mp4',
                  },
                ],
              }),
            ),
            200,
          );
        }),
      );
      final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
      addTearDown(repository.dispose);
      final container = _playerAwareContainer(repository);
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await _pumpDetailPage(tester, container);
      await tester.pump();
      expect(requests, 1);
      await tester.tap(find.text('播放 第1集'));
      await tester.pump();
      expect(find.byType(PlayerPage), findsNothing);
      expect(platforms.video.dataSources, isEmpty);
      expect(find.text('该剧集暂时没有可用播放地址（可尝试查找其他来源）'), findsOneWidget);
      expect(requests, 1);
      await _scrollDetailToBottom(tester);
      final chip = find.text('第2集');
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await _pumpUntil(tester, () => platforms.video.dataSources.isNotEmpty);
      expect(
        platforms.video.dataSources.single.uri,
        'https://cdn.example.com/2.mp4',
      );
      expect(requests, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      repository.dispose();
    },
  );

  testWidgets('focuses the play button by default on TV', (tester) async {
    final container = _container(_FakeDetailRepository(), isTv: true);
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    await tester.pump();
    final playButton = tester.widget<FilledButton>(
      find.bySubtype<FilledButton>(),
    );
    expect(find.text('播放 第1集'), findsOneWidget);
    expect(playButton.focusNode?.hasFocus, isTrue);
  });

  testWidgets('does not grab focus on non-TV devices', (tester) async {
    final container = _container(_FakeDetailRepository());
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    await tester.pump();
    final playButton = tester.widget<FilledButton>(
      find.bySubtype<FilledButton>(),
    );
    expect(find.text('播放 第1集'), findsOneWidget);
    expect(playButton.focusNode?.hasFocus, isFalse);
  });

  testWidgets('followable content lets the user choose follow or favorite', (
    tester,
  ) async {
    final container = _container(_FakeDetailRepository());
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    await tester.pump();
    final relationshipButton = find.byKey(
      const ValueKey('detail-relationship-button'),
    );

    await tester.tap(relationshipButton);
    await tester.pumpAndSettle();
    expect(
      tester
          .getSize(find.byKey(const ValueKey('app-anchored-menu-surface')))
          .width,
      tester.getSize(relationshipButton).width,
    );
    expect(find.text('追更并收藏'), findsOneWidget);
    expect(find.text('有新集时提醒'), findsOneWidget);
    expect(find.text('仅收藏'), findsOneWidget);
    expect(find.text('保存但不提醒'), findsOneWidget);
    expect(find.text('保存这部内容'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('detail-follow-menu-favorite')));
    await tester.pumpAndSettle();
    var record = container.read(favoriteControllerProvider).requireValue.single;
    expect(record.isFollowing, isFalse);
    expect(
      find.descendant(of: relationshipButton, matching: find.text('已收藏')),
      findsOneWidget,
    );

    await tester.tap(relationshipButton);
    await tester.pumpAndSettle();
    expect(find.text('开启追更'), findsOneWidget);
    expect(find.text('取消收藏'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('detail-follow-menu-follow')));
    await tester.pumpAndSettle();
    record = container.read(favoriteControllerProvider).requireValue.single;
    expect(record.isFollowing, isTrue);
    expect(
      find.descendant(of: relationshipButton, matching: find.text('已追更')),
      findsOneWidget,
    );

    await tester.tap(relationshipButton);
    await tester.pumpAndSettle();
    expect(find.text('取消追更'), findsOneWidget);
    expect(find.text('停止新集提醒，保留收藏'), findsOneWidget);
    expect(find.text('取消追更并移除'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('detail-follow-menu-stop')));
    await tester.pumpAndSettle();
    record = container.read(favoriteControllerProvider).requireValue.single;
    expect(record.isFollowing, isFalse);
    expect(record.isFavorite, isTrue);
    expect(find.text('已取消追更，收藏仍保留'), findsOneWidget);
  });

  testWidgets('single-item content only offers favorite', (tester) async {
    final container = _container(_FakeDetailRepository(activeEpisodes: 1));
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    await tester.pump();
    final relationshipButton = find.byKey(
      const ValueKey('detail-relationship-button'),
    );

    expect(
      find.descendant(of: relationshipButton, matching: find.text('收藏')),
      findsOneWidget,
    );
    expect(find.text('追更'), findsNothing);
    await tester.tap(relationshipButton);
    await tester.pumpAndSettle();

    final record = container
        .read(favoriteControllerProvider)
        .requireValue
        .single;
    expect(record.isFavorite, isTrue);
    expect(record.isFollowing, isFalse);
    expect(find.text('保存这部内容'), findsNothing);
  });

  testWidgets('detail previews the unfinished episode and adjacent episodes', (
    tester,
  ) async {
    final platforms = _installPlayerPlatforms();
    addTearDown(platforms.restore);
    final container = _playerAwareContainer(
      _FakeDetailRepository(),
      history: HistoryRepository(),
    );
    addTearDown(container.dispose);
    final record = WatchRecord(
      video: _entryVideo,
      episodeId: '7',
      episodeName: '第8集',
      playbackLineIdentity: 'line',
      positionMs: 42000,
      durationMs: 600000,
      updatedAt: DateTime.now(),
    );
    await container.read(historyRepositoryProvider).save(record);
    await container.read(vodSourceRegistryProvider.future);
    await _pumpDetailPage(tester, container);
    await tester.pumpAndSettle();
    expect(find.text('继续播放 第8集'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '第9集'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '第1集'), findsNothing);
    await tester.tap(find.text('继续播放 第8集'));
    await _pumpUntil(
      tester,
      () => find.byType(PlayerPage).evaluate().isNotEmpty,
    );
    final player = tester.widget<PlayerPage>(find.byType(PlayerPage));
    expect(player.episode.name, '第8集');
    expect(player.resumePosition, const Duration(seconds: 42));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets('skip settings persist for the current video', (tester) async {
    final container = _container(_FakeDetailRepository());
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    await tester.pump();
    await _scrollDetailToBottom(tester);
    await tester.ensureVisible(find.text('播放偏好'));
    await tester.tap(find.text('播放偏好'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('skip-intro-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('skip-outro-button')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('skip-intro-button')));
    await tester.tap(find.byKey(const ValueKey('skip-intro-button')));
    await tester.pumpAndSettle();
    expect(find.text('跳过片头'), findsNothing);
    expect(find.byKey(const ValueKey('skip-intro-0')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('skip-intro-90')));
    await tester.pumpAndSettle();
    expect(find.text('90秒'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(skipPolicyStoreKey), contains(_entryVideo.globalId));
    expect(prefs.getString(skipPolicyStoreKey), contains('"introSeconds":90'));
  });

  testWidgets('opens without setState during build when registry resolves', (
    tester,
  ) async {
    final container = _container(_FakeDetailRepository(), delayRegistry: true);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('视频详情'), findsOneWidget);
    expect(find.text('示例 36集'), findsOneWidget);
  });

  testWidgets(
    'bulk detection stays in the sheet and keeps detail shortcuts stable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repository = _FakeDetailRepository();
      for (final id in ['sa', 'sb', 'sc', 'sd']) {
        repository.searchGates[id] = Completer<VideoPage>();
      }
      final container = _container(repository);
      await container.read(vodSourceRegistryProvider.future);
      addTearDown(container.dispose);
      await _pumpDetailPage(tester, container);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('查找其他来源'));
      await tester.pumpAndSettle();
      expect(find.text('查找其他来源').hitTestable(), findsOneWidget);
      final shortcutCount = find
          .descendant(
            of: find.byType(DetailSourceSection),
            matching: find.byType(FilterChip),
          )
          .evaluate()
          .length;
      await tester.tap(find.text('查找其他来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查找全部来源'));
      await tester.pump();
      expect(find.byType(DetailMoreSourcesSheet), findsOneWidget);
      expect(find.text('已检测 0/4'), findsOneWidget);
      expect(find.text('停止检测'), findsOneWidget);
      final list = find.descendant(
        of: find.byType(DetailMoreSourcesSheet),
        matching: find.byType(ListView),
      );
      await tester.drag(list, const Offset(0, -70));
      await tester.pump(const Duration(milliseconds: 200));
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)),
      );
      final scrollOffset = scroll.position.pixels;
      expect(scrollOffset, greaterThan(0));
      final sourceRow = find.byKey(const ValueKey('detail-source-sb'));
      final rowY = tester.getTopLeft(sourceRow).dy;
      repository.searchGates['sa']!.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await tester.pump();
      expect(find.text('已检测 1/4'), findsOneWidget);
      expect(scroll.position.pixels, scrollOffset);
      expect(tester.getTopLeft(sourceRow).dy, rowY);
      expect(
        find.descendant(
          of: find.byType(DetailSourceSection),
          matching: find.byType(FilterChip),
        ),
        findsNWidgets(shortcutCount),
      );
      await tester.tap(find.byTooltip('关闭来源列表'));
      await tester.pumpAndSettle();
      for (final id in ['sb', 'sc', 'sd']) {
        repository.searchGates[id]!.complete(
          const VideoPage(items: [], page: 1, pageCount: 1),
        );
      }
      await tester.pumpAndSettle();
      expect(find.text('示例 36集'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(DetailSourceSection),
          matching: find.byType(FilterChip),
        ),
        findsNWidgets(shortcutCount),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'one tap on an undetected shortcut switches and retains the episode',
    (tester) async {
      final repository = _FakeDetailRepository();
      final container = _container(repository);
      await container.read(vodSourceRegistryProvider.future);
      addTearDown(container.dispose);
      await _pumpDetailPage(tester, container);
      await tester.pumpAndSettle();
      final dynamic pageState = tester.state(find.byType(VideoDetailPage));
      // ignore: avoid_dynamic_calls
      pageState.sc.ensureSourceState(_sources[1]);
      // ignore: avoid_dynamic_calls
      pageState.selected = 4;
      await tester.pump();
      await tester.ensureVisible(find.text('来源A —'));
      repository.resolutionGate = Completer<Video>();
      await tester.tap(find.text('来源A —'));
      await tester.pump();
      expect(find.text('来源A 切换中…'), findsOneWidget);
      expect(find.text('示例 36集'), findsOneWidget);
      repository.resolutionGate!.complete(
        await repository.fetchDetail(
          _sources[1],
          const VideoRef(sourceId: 'sa', sourceVideoId: '9'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('来源A 36集'), findsOneWidget);
      expect(find.text('确认切换来源'), findsNothing);
      // ignore: avoid_dynamic_calls
      expect(pageState.selected, 4);
      expect(find.text('示例 36集'), findsOneWidget);
    },
  );

  testWidgets('a single-episode active source shows the 正片 label', (
    tester,
  ) async {
    final container = _container(_FakeDetailRepository(activeEpisodes: 1));
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('示例 正片'), findsOneWidget);
  });

  testWidgets(
    'download sheet retains its source when an in-flight switch completes',
    (tester) async {
      final repository = _DownloadSnapshotRepository();
      final manager = _RecordingDownloadManager();
      final container = _container(repository, downloadManager: manager);
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await _pumpDetailPage(tester, container);
      await tester.pumpAndSettle();
      final section = tester.widget<DetailSourceSection>(
        find.byType(DetailSourceSection),
      );
      section.controller.ensureSourceState(_sources[1]);
      repository.alternateResolutionGate = Completer<Video>();
      section.onChipTap(section.controller.stateFor('sa')!);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('detail-download-button')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('选择下载剧集'), findsOneWidget);
      repository.alternateResolutionGate!.complete(
        await repository.fetchDetail(
          _sources[1],
          const VideoRef(sourceId: 'sa', sourceVideoId: '9'),
        ),
      );
      await _pumpUntil(tester, () => section.controller.activeSourceId == 'sa');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-download-button')));
      await _pumpUntil(tester, () => manager.enqueued.isNotEmpty);
      expect(manager.enqueued.single.sourceId, 'legacy');
      expect(manager.enqueued.single.episode.name, '第1集');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'one conflicting selection does not block the rest of the download sheet',
    (tester) async {
      final manager = _RecordingDownloadManager()..conflictingEpisode = '第2集';
      final container = _container(
        _DownloadSnapshotRepository(),
        downloadManager: manager,
      );
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await _pumpDetailPage(tester, container);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('detail-download-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('confirm-download-button')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(manager.enqueued.map((item) => item.episode.name), ['第1集', '第3集']);
      expect(find.textContaining('2 集，1 集无法加入'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final switchDuringBatch in [false, true]) {
    testWidgets(
      'download keeps original episodes when switching source during ${switchDuringBatch ? 'enqueue' : 'resolution'}',
      (tester) async {
        final repository = _DownloadSnapshotRepository();
        final manager = _RecordingDownloadManager();
        final container = _container(repository, downloadManager: manager);
        addTearDown(container.dispose);
        await container.read(vodSourceRegistryProvider.future);
        await _pumpDetailPage(tester, container);
        await tester.pumpAndSettle();
        final sourceSection = tester.widget<DetailSourceSection>(
          find.byType(DetailSourceSection),
        );
        sourceSection.controller.ensureSourceState(_sources[1]);
        if (switchDuringBatch) {
          manager.firstEnqueueGate = Completer<void>();
        } else {
          repository.resolutionGate = Completer<Video>();
        }
        await tester.tap(find.byKey(const ValueKey('detail-download-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('confirm-download-button')));
        await tester.pump();
        if (switchDuringBatch) {
          await _pumpUntil(tester, () => manager.enqueued.length == 1);
        }
        sourceSection.onChipTap(sourceSection.controller.stateFor('sa')!);
        await _pumpUntil(
          tester,
          () => sourceSection.controller.activeSourceId == 'sa',
        );
        expect(sourceSection.controller.activeVideo.episodes.first.name, '第3集');
        if (switchDuringBatch) {
          manager.firstEnqueueGate!.complete();
        } else {
          repository.resolutionGate!.complete(
            await repository.fetchDetail(_sources.first, _entryVideo.ref),
          );
        }
        await _pumpUntil(tester, () => manager.enqueued.length == 3);
        expect(manager.enqueued.map((item) => item.sourceId), [
          'legacy',
          'legacy',
          'legacy',
        ]);
        expect(manager.enqueued.map((item) => item.episode.name), [
          '第1集',
          '第2集',
          '第3集',
        ]);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('download action moves to app bar and sheet exposes management', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final container = _container(_FakeDetailRepository());
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();

    expect(find.byTooltip('下载'), findsOneWidget);
    expect(find.byTooltip('下载管理'), findsNothing);
    expect(find.text('下载'), findsNothing);
    expect(
      tester
          .getSize(find.byKey(const ValueKey('detail-download-button')))
          .width,
      48,
    );
    expect(
      tester
          .getTopLeft(find.byKey(const ValueKey('detail-download-button')))
          .dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('detail-poster'))).dy,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('detail-download-button')));
    await tester.pumpAndSettle();
    expect(find.text('下载管理'), findsOneWidget);
    expect(find.text('确认下载（1 集）'), findsOneWidget);
    final managementButton = find.byKey(
      const ValueKey('download-management-button'),
    );
    final confirmButton = find.byKey(const ValueKey('confirm-download-button'));
    expect(tester.getSize(managementButton).height, 48);
    expect(tester.getSize(confirmButton).height, 48);
    final managementIcon = find.descendant(
      of: managementButton,
      matching: find.byIcon(Icons.download_done_outlined),
    );
    expect(
      IconTheme.of(tester.element(managementIcon)).color,
      tester.element(managementButton).appColors.secondary,
    );
    expect(tester.takeException(), isNull);
  });

  test(
    'inserted trailers and other segments cannot claim an existing download',
    () {
      const task = DownloadTask(
        taskId: 'saved',
        sourceId: 'legacy',
        sourceVideoId: '1',
        title: '测试剧集',
        playbackLineIdentity: 'line',
        episodeIdentity: 'episode:1',
        episodeId: '1',
        episodeName: '第1集（下）',
        status: DownloadTaskStatus.completed,
      );
      const trailer = Episode(
        id: '1',
        name: '预告片',
        url: '',
        identity: 'trailer',
      );
      const upper = Episode(
        id: '2',
        name: '第1集（上）',
        url: '',
        identity: 'episode:1',
      );
      const moved = Episode(
        id: '3',
        name: '第1集（下）',
        url: '',
        identity: 'episode:3',
      );
      expect(taskForEpisode([task], _entryVideo, trailer), isNull);
      expect(taskForEpisode([task], _entryVideo, upper), isNull);
      expect(taskForEpisode([task], _entryVideo, moved), task);
      const formatted = Episode(id: '4', name: '第 1 集 (下)', url: '');
      expect(taskForEpisode([task], _entryVideo, formatted), task);
      final ambiguous = _entryVideo.copyWith(episodes: [moved, formatted]);
      expect(taskForEpisode([task], ambiguous, moved), isNull);
      expect(
        taskForEpisode([task], _entryVideo.copyWith(title: '测试剧集 第二季'), moved),
        isNull,
      );
    },
  );

  testWidgets(
    'a reused video id cannot play an old download or resume its progress',
    (tester) async {
      final platforms = _installPlayerPlatforms();
      addTearDown(platforms.restore);
      final downloads = _RecordingDownloadManager()
        ..tasks = const [
          DownloadTask(
            taskId: 'other-season',
            sourceId: 'legacy',
            sourceVideoId: '1',
            title: '测试剧集 第二季',
            playbackLineIdentity: 'line',
            episodeIdentity: 'old-slot',
            episodeId: '2',
            episodeName: '第1集',
            playbackUrl: 'https://cdn.example.com/wrong.mp4',
            status: DownloadTaskStatus.completed,
          ),
        ];
      final history = HistoryRepository();
      await history.save(
        WatchRecord(
          video: _entryVideo.copyWith(title: '测试剧集 第二季'),
          episodeId: '2',
          episodeName: '第1集',
          episodeIdentity: 'old-slot',
          playbackLineIdentity: 'line',
          positionMs: 42000,
          durationMs: 600000,
          updatedAt: DateTime.now(),
        ),
      );
      final container = _playerAwareContainer(
        _DownloadSnapshotRepository(),
        downloads: downloads,
        history: history,
      );
      addTearDown(container.dispose);
      await container.read(vodSourceRegistryProvider.future);
      await _pumpDetailPage(tester, container);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('detail-play-button')));
      await _pumpUntil(
        tester,
        () => find.byType(PlayerPage).evaluate().isNotEmpty,
      );
      final player = tester.widget<PlayerPage>(find.byType(PlayerPage));
      expect(player.selection?.episode.url, 'https://example.com/0.m3u8');
      expect(player.resumePosition, Duration.zero);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('offline lookup uses the line of the selected segment', (
    tester,
  ) async {
    final platforms = _installPlayerPlatforms();
    addTearDown(platforms.restore);
    final repository = _SplitLineRepository();
    final downloads = _RecordingDownloadManager()
      ..tasks = const [
        DownloadTask(
          taskId: 'offline',
          sourceId: 'legacy',
          sourceVideoId: '1',
          title: '测试剧集',
          playbackLineIdentity: 'original',
          episodeIdentity: 'old-lower',
          episodeId: '1',
          episodeName: '第1集（下）',
          status: DownloadTaskStatus.completed,
          playbackUrl: 'https://cdn.example.com/saved.m3u8',
        ),
      ];
    final history = HistoryRepository();
    await history.save(
      WatchRecord(
        video: _entryVideo,
        episodeId: '1',
        episodeName: '第1集（下）',
        episodeIdentity: 'old-lower',
        playbackLineIdentity: 'original',
        positionMs: 42000,
        durationMs: 600000,
        updatedAt: DateTime.now(),
      ),
    );
    final container = _playerAwareContainer(
      repository,
      downloads: downloads,
      history: history,
    );
    addTearDown(container.dispose);
    await container.read(vodSourceRegistryProvider.future);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('detail-play-button')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(PlayerPage), findsOneWidget);
    final player = tester.widget<PlayerPage>(find.byType(PlayerPage));
    expect(player.selection?.episodeIdentity, 'old-lower');
    expect(player.resumePosition, const Duration(seconds: 42));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('downloaded episode uses a rounded grey check and shows toast', (
    tester,
  ) async {
    const task = DownloadTask(
      taskId: 'existing',
      sourceId: 'legacy',
      sourceVideoId: '1',
      title: '测试剧集',
      playbackLineIdentity: 'previous-line',
      episodeIdentity: 'previous-identity',
      episodeId: '1',
      episodeName: '第1集',
      status: DownloadTaskStatus.queued,
    );
    final container = _container(
      _FakeDetailRepository(),
      downloadTasks: const [task],
    );
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('detail-download-button')));
    await tester.pumpAndSettle();
    final tile = find.byKey(const ValueKey('download-episode-0'));
    final checkbox = tester.widget<Checkbox>(
      find.descendant(of: tile, matching: find.byType(Checkbox)),
    );
    expect(checkbox.value, isTrue);
    expect(checkbox.fillColor, isNotNull);
    final shape = checkbox.shape! as RoundedRectangleBorder;
    expect((shape.borderRadius as BorderRadius).topLeft.x, 6);
    expect(find.text('确认下载（0 集）'), findsOneWidget);

    await tester.tap(tile);
    await tester.pump();
    expect(find.text('已经添加到下载'), findsOneWidget);
  });

  testWidgets('error view can finish switching to a detected source', (
    tester,
  ) async {
    final container = _container(
      _FakeDetailRepository(failSources: {'legacy'}),
    );
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('切换来源'), findsOneWidget);

    await tester.tap(find.text('切换来源'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('来源A'));
    await tester.pumpAndSettle();
    expect(find.text('确认切换来源'), findsNothing);

    // 切换成功后错误页恢复为正常内容，不触发空值异常。
    expect(tester.takeException(), isNull);
    expect(find.text('来源A 36集'), findsOneWidget);
  });

  testWidgets('episode chips toggle between ascending and descending order', (
    tester,
  ) async {
    final container = _container(_FakeDetailRepository());
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('全部'));
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();

    List<String> episodeNames() {
      final container = find.byType(EpisodeGrid);
      return tester
          .widgetList<Text>(
            find.descendant(of: container, matching: find.byType(Text)),
          )
          .map((text) => text.data ?? '')
          .where((label) => RegExp(r'^第\d+集$').hasMatch(label))
          .toList();
    }

    expect(episodeNames().first, '第1集');

    await tester.tap(find.text('倒序'));
    await tester.pump();
    expect(episodeNames().first, '第36集');
    expect(episodeNames().last, '第1集');

    await tester.tap(find.text('正序'));
    await tester.pump();
    expect(episodeNames().first, '第1集');
  });

  testWidgets('episodes over 100 are grouped and collapsible', (tester) async {
    final container = _container(_FakeDetailRepository(activeEpisodes: 250));
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('全部'));
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('第 1–100 集'));
    await tester.pumpAndSettle();
    expect(find.text('第 101–200 集'), findsOneWidget);
    expect(find.text('第 201–250 集'), findsOneWidget);
    // 默认只展开第一组。
    expect(find.text('第1集'), findsOneWidget);
    expect(find.text('第101集'), findsNothing);

    // 展开第二组。
    await tester.ensureVisible(find.text('第 101–200 集'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 101–200 集'));
    await tester.pump();
    expect(find.text('第101集'), findsOneWidget);

    // 收起第一组。
    await tester.ensureVisible(find.text('第 1–100 集'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 1–100 集'));
    await tester.pump();
    expect(find.text('第1集'), findsNothing);
  });

  testWidgets('reversing grouped episodes keeps selected group expanded', (
    tester,
  ) async {
    final container = _container(_FakeDetailRepository(activeEpisodes: 250));
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('全部'));
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('倒序'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('倒序'));
    await tester.pump();

    // 选中第1集,倒序后位于最后一组并保持展开。
    expect(find.text('第 151–250 集'), findsOneWidget);
    expect(find.text('第 1–50 集'), findsOneWidget);
    expect(find.text('第1集'), findsOneWidget);
    expect(find.text('第250集'), findsNothing);
  });

  testWidgets(
    'returning a changed playback source synchronizes detail and episode',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final platforms = _installPlayerPlatforms();
      addTearDown(platforms.restore);
      final repository = _FakeDetailRepository(activeEpisodes: 3);
      final container = _playerAwareContainer(repository);
      await container.read(vodSourceRegistryProvider.future);
      addTearDown(container.dispose);
      await _pumpDetailPage(tester, container);
      await tester.pump();
      await tester.tap(find.text('播放 第1集'));
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not open',
      );
      final target = await repository.fetchDetail(
        _sources[1],
        const VideoRef(sourceId: 'sa', sourceVideoId: '9'),
      );
      Navigator.of(
        tester.element(find.byType(PlayerPage)),
      ).pop(PlayerExitResult(video: target, episode: target.episodes[2]));
      await tester.pumpAndSettle();
      expect(find.text('来源A 3集'), findsOneWidget);
      expect(find.text('播放 第3集'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('returning from the player highlights the played episode', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final platforms = _installPlayerPlatforms();
    addTearDown(platforms.restore);

    final container = _playerAwareContainer(
      _FakeDetailRepository(activeEpisodes: 3),
    );
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await _pumpDetailPage(tester, container);
    await tester.pump();

    expect(find.text('播放 第1集'), findsOneWidget);
    await tester.tap(find.text('播放 第1集'));
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not open from the detail page',
    );
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(
      find.descendant(
        of: find.byType(PlayerPage),
        matching: find.widgetWithText(ChoiceChip, '第3集'),
      ),
    );
    await _pumpUntil(
      tester,
      () => platforms.video.dataSources.length == 2,
      reason: 'player did not switch to the third episode',
    );
    await tester.tap(
      find.descendant(
        of: find.byType(PlayerPage),
        matching: find.byTooltip('返回'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('播放 第3集'), findsOneWidget);

    ChoiceChip detailChip(String name) => tester.widget<ChoiceChip>(
      find.descendant(
        of: find.byType(VideoDetailPage),
        matching: find.widgetWithText(ChoiceChip, name),
      ),
    );
    expect(detailChip('第3集').selected, isTrue);
    expect(detailChip('第1集').selected, isFalse);
  });

  testWidgets(
    'returning from the player expands the group of the played episode',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(844, 390);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final platforms = _installPlayerPlatforms();
      addTearDown(platforms.restore);

      final container = _playerAwareContainer(
        _FakeDetailRepository(activeEpisodes: 250),
      );
      await container.read(vodSourceRegistryProvider.future);
      // Model a previously opened source-health panel before playback exits.
      await container.read(vodSourceHealthProvider.future);
      addTearDown(container.dispose);
      await _pumpDetailPage(tester, container);
      await tester.pump();

      await tester.tap(find.text('播放 第1集'));
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not open from the detail page',
      );
      await _pumpUntil(
        tester,
        () =>
            ModalRoute.of(
              tester.element(find.byType(PlayerPage)),
            )?.animation?.status ==
            AnimationStatus.completed,
        reason: 'player route transition did not finish',
      );
      final menuButton = find.byKey(const ValueKey('player-episode-menu'));
      expect(menuButton.hitTestable(), findsOneWidget);
      await tester.tap(menuButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.scrollUntilVisible(
        find.text('第120集'),
        200,
        scrollable: find
            .ancestor(
              of: find.byType(PopupMenuItem<Episode>).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.text('第120集'));
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-1')).evaluate().isNotEmpty,
        reason: 'player did not switch to episode 120',
      );
      await _pumpUntil(
        tester,
        () =>
            ModalRoute.of(tester.element(find.byType(PlayerPage)))?.isCurrent ==
            true,
        reason: 'episode popup did not close',
      );
      await tester.tap(find.byKey(const ValueKey('fullscreen-back')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _pumpUntil(
        tester,
        () => find.byType(PlayerPage).evaluate().isEmpty,
        reason: 'player return route did not finish',
      );
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.text('播放 第120集'), findsOneWidget);
      await tester.ensureVisible(find.text('全部'));
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      expect(find.text('第 101–200 集', skipOffstage: false), findsOneWidget);
      expect(find.text('第120集', skipOffstage: false), findsOneWidget);
      expect(find.text('第1集', skipOffstage: false), findsNothing);
    },
  );

  group('iPad layout', () {
    test('phone portrait keeps compact metrics', () {
      final layout = DetailPageLayout.resolve(
        viewportWidth: 390,
        shortestSide: 390,
      );
      expect(layout.isTablet, isFalse);
      expect(layout.posterWidth, 120);
      expect(layout.actionRowMaxWidth, double.infinity);
      expect(layout.descMaxLines, 4);
    });

    test('iPad 11 portrait uses larger poster and capped actions', () {
      final layout = DetailPageLayout.resolve(
        viewportWidth: 834,
        shortestSide: 834,
      );
      expect(layout.isTablet, isTrue);
      expect(layout.posterWidth, 168);
      expect(layout.actionRowMaxWidth, 560);
      expect(layout.contentWidth, 834);
      expect(layout.descMaxLines, 8);
      expect(layout.titleSize, 28);
    });

    test('iPad landscape caps content width at 960', () {
      final layout = DetailPageLayout.resolve(
        viewportWidth: 1194,
        shortestSide: 834,
      );
      expect(layout.contentWidth, 960);
    });

    testWidgets('iPad page caps the play button and enlarges the poster', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(834, 1210);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final container = _container(_FakeDetailRepository());
      await container.read(vodSourceRegistryProvider.future);
      addTearDown(container.dispose);
      await _pumpDetailPage(tester, container);
      await tester.pump();

      expect(
        tester.getSize(find.byKey(const ValueKey('detail-poster'))).width,
        168,
      );
      final play = tester.getSize(find.bySubtype<FilledButton>());
      expect(play.width, lessThan(400));
      expect(find.byType(EpisodeGrid), findsOneWidget);
    });
  });
}

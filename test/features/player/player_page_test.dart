import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:jive/data/device/device_status_provider.dart';
import 'package:jive/data/network/connectivity_provider.dart';
import 'package:jive/domain/device_status.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/cache/cache_index.dart';
import 'package:jive/data/cache/cache_manager.dart';
import 'package:jive/data/cache/cache_providers.dart';
import 'package:jive/data/cache/content_key.dart';
import 'package:jive/data/download/download_providers.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/playback/prefetch_policy.dart';
import 'package:jive/data/playback/playback_compatibility.dart';
import 'package:jive/data/playback/skip_policy.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/data/playback/trace/playback_startup_trace.dart';
import 'package:jive/data/playback/trace/playback_trace_config.dart';
import 'package:jive/data/history_repository.dart';
import 'package:jive/data/offline_progress_repository.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/recent_playback_source.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/data/vod_source/adapters/mac_cms_v10_adapter.dart';
import 'package:jive/data/playback/ad_filter.dart';
import 'package:jive/domain/playback_status.dart';
import 'package:jive/domain/playback_selection.dart';
import 'package:jive/features/settings/playback_trace/playback_trace_report.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/player_exit_result.dart';
import 'package:jive/features/detail/detail_more_sources_sheet.dart';
import 'package:jive/features/download/download_management_page.dart';
import 'package:jive/features/home/widgets/home_hot_banners.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/domain/watch_record.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/features/player/player_page.dart';
import 'package:jive/features/player/widgets/player_controls_bar.dart';
import 'package:jive/features/player/widgets/player_indicators.dart';
import 'package:jive/features/player/widgets/player_gesture_layer.dart';
import 'package:jive/shared/is_tv.dart';
import 'package:jive/shared/episode_grid.dart';
import 'package:jive/shared/playback_loading_view.dart';
import 'package:jive/shared/playback_scrubber.dart';
import 'package:jive/shared/screen_awake_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
// These interfaces are transitive test fixtures of the production plugins.
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import '../../support/navigation_frames.dart';

enum _InitializationResult { success, failure, pending }

class _PageReveal with RouteAware {
  int reveals = 0;

  @override
  void didPopNext() => reveals++;
}

class _FakeCacheDiskSpace implements DiskSpaceProvider {
  @override
  Future<int> availableBytes() async => 20 << 30;
  @override
  Future<int?> totalCapacityBytes() async => 64 << 30;
  @override
  Future<int?> platformCacheLimitBytes() async => null;
}

class _RealHttpOverrides extends HttpOverrides {}

class _FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  final List<DataSource> dataSources = [];
  final List<String> calls = [];
  final List<Duration> seekPositions = [];
  final Map<int, bool> playing = {};
  final Map<int, Duration> positions = {};
  final Map<int, StreamController<VideoEvent>> _streams = {};
  List<_InitializationResult> initializationPlan = [
    _InitializationResult.success,
  ];
  Size videoSize = const Size(160, 90);
  Duration videoDuration = const Duration(minutes: 10);
  Duration Function(Duration requested)? seekLanding;
  Completer<void>? seekGate;
  bool rejectBoost = false;
  String playbackErrorMessage = 'fake playback failure';
  Completer<void>? speedGate;
  int _nextPlayerId = 0;

  int get lastPlayerId => _nextPlayerId - 1;

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final playerId = _nextPlayerId++;
    final stream = StreamController<VideoEvent>(onCancel: () async {});
    _streams[playerId] = stream;
    playing[playerId] = false;
    positions[playerId] = Duration.zero;
    dataSources.add(options.dataSource);
    calls.add('create:$playerId');
    final result = initializationPlan.isEmpty
        ? _InitializationResult.success
        : initializationPlan.removeAt(0);
    switch (result) {
      case _InitializationResult.success:
        emitInitialized(playerId);
      case _InitializationResult.failure:
        emitError(playerId);
      case _InitializationResult.pending:
        break;
    }
    return playerId;
  }

  void emitError(int playerId) {
    _streams[playerId]!.addError(
      PlatformException(code: 'VideoError', message: playbackErrorMessage),
    );
  }

  void emitInitialized(int playerId) {
    _streams[playerId]!.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        size: videoSize,
        duration: videoDuration,
      ),
    );
  }

  void emitCompleted(int playerId) {
    _streams[playerId]!.add(VideoEvent(eventType: VideoEventType.completed));
  }

  void emitNativePlay(int playerId) {
    playing[playerId] = true;
    _streams[playerId]!.add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: true,
      ),
    );
  }

  void emitBuffering(int playerId, {required bool buffering}) {
    playing[playerId] = !buffering;
    _streams[playerId]!.add(
      VideoEvent(
        eventType: buffering
            ? VideoEventType.bufferingStart
            : VideoEventType.bufferingEnd,
      ),
    );
    _streams[playerId]!.add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: !buffering,
      ),
    );
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;

  @override
  Future<void> dispose(int playerId) async {
    calls.add('dispose:$playerId');
  }

  @override
  Future<void> init() async {}

  @override
  Future<void> play(int playerId) async {
    playing[playerId] = true;
    calls.add('play:$playerId');
  }

  @override
  Future<void> pause(int playerId) async {
    playing[playerId] = false;
    calls.add('pause:$playerId');
  }

  @override
  Future<Duration> getPosition(int playerId) async =>
      positions[playerId] ?? Duration.zero;

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    final landed = seekLanding?.call(position) ?? position;
    positions[playerId] = landed;
    seekPositions.add(position);
    calls.add('seekTo:$playerId');
    await seekGate?.future;
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {
    calls.add('setPlaybackSpeed:$playerId:$speed');
    if (rejectBoost && speed == 2) throw StateError('unsupported speed');
    await speedGate?.future;
  }

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => ColoredBox(
    key: ValueKey('fake-video-${options.playerId}'),
    color: Colors.black,
  );
}

class _FakeWakelockPlatform extends WakelockPlusPlatformInterface {
  bool isEnabled = false;

  @override
  Future<bool> get enabled async => isEnabled;

  @override
  Future<void> toggle({required bool enable}) async {
    isEnabled = enable;
  }
}

class _FakeHistoryRepository extends HistoryRepository {
  final records = <WatchRecord>[];
  Completer<void>? saveGate;
  @override
  Future<List<WatchRecord>> load() async => const [];

  @override
  Future<void> save(WatchRecord record) async {
    records.add(record);
    if (saveGate != null) await saveGate!.future;
  }

  @override
  Future<void> remove(String globalId) async {}

  @override
  Future<void> clear() async {}
}

class _FakeVideoRepository implements VideoRepository {
  _FakeVideoRepository(this.resolvedVideo);

  final Video resolvedVideo;
  int resolveCalls = 0;
  final List<bool> refreshRequests = [];
  final resolvedSources = <String>[];
  Completer<Video>? resolutionGate;

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => resolvedVideo;

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => const VideoPage(items: [], page: 1, pageCount: 1);

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    resolveCalls++;
    resolvedSources.add(source.id);
    refreshRequests.add(forceRefresh);
    if (resolutionGate != null) return resolutionGate!.future;
    return resolvedVideo;
  }
}

final _testSource = VodSource(
  id: 'test-source',
  name: '测试源',
  baseUri: Uri.parse('https://api.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
);

final _backupSource = VodSource(
  id: 'backup',
  name: '备用源',
  baseUri: Uri.parse('https://backup.example.com/api'),
  adapterType: 'mac_cms_v10',
);

class _SwitchRepository extends _FakeVideoRepository {
  _SwitchRepository(super.resolvedVideo);
  final searches = <String>[];
  final backups = <String, Video>{};
  final searchGates = <String, Completer<void>>{};
  Completer<void>? searchGate;
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    searches.add(source.id);
    await (searchGates[source.id] ?? searchGate)?.future;
    return VideoPage(
      items: [backups[source.id] ?? resolvedVideo],
      page: 1,
      pageCount: 1,
    );
  }

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    final result = await super.resolvePlayback(
      source,
      ref,
      forceRefresh: forceRefresh,
    );
    return backups[source.id] ?? result;
  }
}

Video _playableVideo(String url) {
  final episode = Episode(
    id: '1',
    name: '第1集',
    url: url,
    identity: 'episode:1',
  );
  final line = PlaybackLine(
    id: '0',
    name: 'MP4',
    identity: 'line:1',
    episodes: [episode],
  );
  return Video(
    id: '1',
    title: '测试剧集',
    sourceId: _testSource.id,
    sourceVideoId: '1',
    description: '这是一部测试剧集的简介。',
    episodes: [episode],
    playbackLines: [line],
  );
}

Video _playableSeries(String urlPrefix, {int count = 3}) {
  final episodes = [
    for (var i = 1; i <= count; i++)
      Episode(
        id: '$i',
        name: '第$i集',
        url: '$urlPrefix/$i.mp4',
        identity: 'episode:$i',
      ),
  ];
  final line = PlaybackLine(
    id: '0',
    name: 'MP4',
    identity: 'line:1',
    episodes: episodes,
  );
  return Video(
    id: '1',
    title: '测试剧集',
    sourceId: _testSource.id,
    sourceVideoId: '1',
    description: '这是一部测试剧集的简介。',
    episodes: episodes,
    playbackLines: [line],
  );
}

Future<ProviderContainer> _pumpPlayerPage(
  WidgetTester tester, {
  required Video video,
  required VideoRepository repository,
  Episode? episode,
  Duration resumePosition = Duration.zero,
  double textScale = 1,
  bool isTv = false,
  bool fromRoute = false,
  bool offlineOnly = false,
  bool rememberSource = true,
  List<DownloadTask> downloads = const [],
  ThemeData? theme,
  Map<String, Duration> episodeResumePositions = const {},
  PlaybackStartupTrace? startupTrace,
  CacheManager? cacheManager,
  VodSourceRegistry? registry,
  Stream<DateTime>? deviceClock,
  Stream<DeviceBatteryStatus?>? deviceBattery,
  Stream<List<ConnectivityResult>>? deviceNetwork,
}) async {
  final container = ProviderContainer(
    overrides: [
      playbackCompatibilityServiceProvider.overrideWithValue(
        const PlaybackCompatibilityService(isAndroid: true),
      ),
      videoRepositoryProvider.overrideWithValue(repository),
      historyRepositoryProvider.overrideWithValue(_FakeHistoryRepository()),
      vodSourceRegistryProvider.overrideWith(
        (ref) async => registry ?? VodSourceRegistry([_testSource], const {}),
      ),
      downloadTasksProvider.overrideWith((ref) => Stream.value(downloads)),
      prefetchAheadProvider.overrideWithValue(Duration.zero),
      isTvProvider.overrideWith((ref) async => isTv),
      if (deviceClock != null)
        deviceClockProvider(true).overrideWith((ref) => deviceClock),
      if (deviceBattery != null)
        deviceBatteryProvider(true).overrideWith((ref) => deviceBattery),
      if (deviceNetwork != null)
        connectivityResultsProvider.overrideWith((ref) => deviceNetwork),
      if (cacheManager != null)
        cacheManagerProvider.overrideWith((ref) async => cacheManager),
    ],
  );
  await container.read(vodSourceRegistryProvider.future);
  if (cacheManager != null) await container.read(cacheManagerProvider.future);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: theme ?? buildDarkTheme(),
        navigatorObservers: [
          container.read(screenAwakeRouteObserverProvider),
          container.read(homeDiscoveryRouteObserverProvider),
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: fromRoute
            ? Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () => PlayerPage(
                      video: video,
                      episode: video.episodes.first,
                    ).open(context),
                    child: const Text('打开影片'),
                  ),
                ),
              )
            : PlayerPage(
                video: video,
                episode: episode ?? video.episodes.first,
                resumePosition: resumePosition,
                episodeResumePositions: episodeResumePositions,
                startupTrace: startupTrace,
                offlineOnly: offlineOnly,
                rememberSource: rememberSource,
              ),
      ),
    ),
  );
  await tester.pump();
  if (fromRoute) {
    await tester.tap(find.text('打开影片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }
  return container;
}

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

Future<void> _unmountPlayerPage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

Future<void> _advancePlayback(
  WidgetTester tester,
  _FakeVideoPlayerPlatform platform, {
  required int playerId,
  required int seconds,
}) async {
  for (var i = 0; i < seconds * 2; i++) {
    const step = Duration(milliseconds: 500);
    platform.positions[playerId] = platform.positions[playerId]! + step;
    await tester.pump(step);
  }
}

/// 控制条整体的透明度（0 = 隐藏，1 = 显示）。
double _controlsBarOpacity(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(
      find.descendant(
        of: find.byType(PlayerControlsBar),
        matching: find.byType(AnimatedOpacity),
      ),
    )
    .opacity;

List<List<String>> _capturePreferredOrientations(WidgetTester tester) {
  final orientations = <List<String>>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        orientations.add(List<String>.from(call.arguments as List));
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return orientations;
}

Video _video() => Video(
  id: '1',
  title: '测试剧集',
  description: '这是一部测试剧集的简介。',
  episodes: List.generate(
    3,
    (i) => Episode(
      id: '${i + 1}',
      name: '第${i + 1}集',
      url: 'https://example.com/$i.m3u8',
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late VideoPlayerPlatform originalVideoPlatform;
  late WakelockPlusPlatformInterface originalWakelockPlatform;
  late WakelockPlusPlatformInterface originalWakelockPlusPlatformInstance;
  late _FakeVideoPlayerPlatform videoPlatform;
  late _FakeWakelockPlatform wakelockPlatform;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    originalVideoPlatform = VideoPlayerPlatform.instance;
    originalWakelockPlatform = WakelockPlusPlatformInterface.instance;
    originalWakelockPlusPlatformInstance = wakelockPlusPlatformInstance;
    videoPlatform = _FakeVideoPlayerPlatform();
    wakelockPlatform = _FakeWakelockPlatform();
    VideoPlayerPlatform.instance = videoPlatform;
    WakelockPlusPlatformInterface.instance = wakelockPlatform;
    wakelockPlusPlatformInstance = wakelockPlatform;
  });

  tearDown(() {
    VideoPlayerPlatform.instance = originalVideoPlatform;
    WakelockPlusPlatformInterface.instance = originalWakelockPlatform;
    wakelockPlusPlatformInstance = originalWakelockPlusPlatformInstance;
  });

  Future<void> openWindow(WidgetTester tester, String label) async {
    await _pumpUntil(
      tester,
      () => find.byType(VideoPlayer).evaluate().isNotEmpty,
    );
    await tester.tap(find.byTooltip('小窗播放'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text(label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
  }

  final miniWindow = find.byKey(const ValueKey('mini-player'));

  Future<void> startMini(WidgetTester tester) async {
    final video = _playableSeries('https://example.com/window');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    await openWindow(tester, '应用内小窗');
  }

  Future<void> finishWindowAnimation(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  Future<void> doubleTapWindow(WidgetTester tester) async {
    final point = tester.getTopLeft(miniWindow) + const Offset(24, 20);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(point);
    await finishWindowAnimation(tester);
  }

  testWidgets('小窗双指缩放按比例围绕触点，双击放大再恢复自选尺寸', (tester) async {
    await startMini(tester);
    final initial = tester.getRect(miniWindow);
    final center = initial.center - const Offset(0, 36);
    final a = await tester.startGesture(center - const Offset(60, 0));
    final b = await tester.startGesture(center + const Offset(60, 0));
    await a.moveBy(const Offset(-30, 0));
    await b.moveBy(const Offset(30, 0));
    await tester.pump();
    final scaled = tester.getRect(miniWindow);
    expect(scaled.width, closeTo(initial.width * 1.5, 0.1));
    expect(scaled.height, closeTo(initial.height * 1.5, 0.1));
    expect(
      scaled.top,
      closeTo(center.dy - (center.dy - initial.top) * 1.5, 0.1),
    );
    await a.up();
    await b.up();
    await finishWindowAnimation(tester);
    expect(tester.getRect(miniWindow).right, initial.right);
    await doubleTapWindow(tester);
    expect(tester.getSize(miniWindow).width, greaterThan(scaled.width));
    await doubleTapWindow(tester);
    expect(tester.getSize(miniWindow), scaled.size);
    expect(videoPlatform.playing[0], isTrue);
    expect(videoPlatform.lastPlayerId, 0);
    await _unmountPlayerPage(tester);
  });

  testWidgets('小窗松手吸附最近的左右边缘，切换手指数时不提前吸附', (tester) async {
    await startMini(tester);
    final initial = tester.getRect(miniWindow);
    final first = await tester.startGesture(initial.center);
    await first.moveBy(const Offset(-380, -60));
    await tester.pump();
    final before = tester.getRect(miniWindow);
    expect(before.left, greaterThan(12));
    final second = await tester.startGesture(
      before.center + const Offset(40, 0),
    );
    await second.moveBy(const Offset(10, 0));
    await tester.pump();
    final intermediate = tester.getRect(miniWindow);
    await second.up();
    await finishWindowAnimation(tester);
    expect(tester.getRect(miniWindow), intermediate);
    await first.up();
    await finishWindowAnimation(tester);
    expect(tester.getRect(miniWindow).left, 12);
    expect(tester.getRect(miniWindow).top, closeTo(intermediate.top, 0.1));
    await tester.drag(miniWindow, const Offset(400, 0));
    await finishWindowAnimation(tester);
    expect(tester.getRect(miniWindow).right, initial.right);
    expect(videoPlatform.playing[0], isTrue);
    await _unmountPlayerPage(tester);
  });

  testWidgets('横向窄窗播放竖向剧集时保留画面比例、选集和全屏入口', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(480, 320);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    videoPlatform.videoSize = const Size(90, 160);
    final video = _playableSeries('https://example.com/portrait');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    for (final width in [480.0, 360.0]) {
      tester.view.physicalSize = Size(width, 320);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(VideoPlayer)), const Size(180, 320));
      expect(find.byTooltip('选集').hitTestable(), findsOneWidget);
      expect(find.byTooltip('进入全屏').hitTestable(), findsOneWidget);
    }
    await _unmountPlayerPage(tester);
  });

  testWidgets('竖向小窗可捏小，放大后避让键盘且收起键盘恢复尺寸', (tester) async {
    videoPlatform.videoSize = const Size(90, 160);
    await startMini(tester);
    final initial = tester.getRect(miniWindow);
    final a = await tester.startGesture(initial.center - const Offset(0, 96));
    final b = await tester.startGesture(initial.center + const Offset(0, 96));
    await a.moveBy(const Offset(0, 80));
    await b.moveBy(const Offset(0, -80));
    await a.up();
    await b.up();
    await finishWindowAnimation(tester);
    final small = tester.getRect(miniWindow);
    expect(small.width, lessThan(initial.width));
    expect(small.width, greaterThanOrEqualTo(108));
    expect(small.width / small.height, closeTo(9 / 16, 0.001));
    await doubleTapWindow(tester);
    final large = tester.getRect(miniWindow);
    expect(large.width, greaterThan(initial.width));
    tester.view.viewInsets = FakeViewPadding(
      bottom: 300 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    final avoided = tester.getRect(miniWindow);
    expect(avoided.bottom, lessThanOrEqualTo(288));
    expect(avoided.top, greaterThanOrEqualTo(12));
    tester.view.resetViewInsets();
    await tester.pump();
    expect(tester.getRect(miniWindow), large);
    await _unmountPlayerPage(tester);
  });

  testWidgets('小窗拖动、跨路由还原和关闭始终复用同一播放会话', (tester) async {
    final video = _playableSeries('https://example.com/window');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    await openWindow(tester, '应用内小窗');
    final mini = find.byKey(const ValueKey('mini-player'));
    expect(mini, findsOneWidget);
    expect(find.text('打开影片'), findsOneWidget);
    final before = tester.getTopLeft(mini);
    await tester.drag(mini, const Offset(-130, -50));
    await tester.pump();
    expect(tester.getTopLeft(mini).dx, lessThan(before.dx));
    await tester.tap(find.byTooltip('暂停'));
    await tester.pump();
    expect(videoPlatform.playing[0], isFalse);
    final navigator = Navigator.of(tester.element(find.text('打开影片')));
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('其他页面')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('还原播放器'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(mini, findsNothing);
    expect(videoPlatform.playing[0], isFalse);
    expect(videoPlatform.lastPlayerId, 0);
    expect(videoPlatform.calls, isNot(contains('dispose:0')));
    await openWindow(tester, '应用内小窗');
    expect(find.text('其他页面'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭小窗'));
    await tester.pump();
    await tester.pump();
    expect(videoPlatform.calls.where((e) => e == 'dispose:0'), hasLength(1));
    expect(find.text('其他页面'), findsOneWidget);
    await _unmountPlayerPage(tester);
  });

  testWidgets('重新点播前关闭旧小窗', (tester) async {
    final video = _playableSeries('https://example.com/window');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    await openWindow(tester, '应用内小窗');
    expect(videoPlatform.playing[0], isTrue);
    await tester.tap(find.text('打开影片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(videoPlatform.playing, {0: false, 1: true});
    expect(videoPlatform.calls, contains('dispose:0'));
    expect(find.byKey(const ValueKey('mini-player')), findsNothing);
    await _unmountPlayerPage(tester);
  });

  testWidgets('缩小播放器立即通知底页的常亮和轮播观察者，关闭小窗不重复通知', (tester) async {
    final video = _playableSeries('https://example.com/window');
    final container = await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    final origin = tester.element(find.text('打开影片', skipOffstage: false));
    final route = ModalRoute.of(origin)! as PageRoute<dynamic>;
    final awake = _PageReveal();
    final banners = _PageReveal();
    container.read(screenAwakeRouteObserverProvider).subscribe(awake, route);
    container
        .read(homeDiscoveryRouteObserverProvider)
        .subscribe(banners, route);
    videoPlatform.calls.clear();
    await openWindow(tester, '应用内小窗');
    expect(route.isCurrent, isTrue);
    expect(awake.reveals, 1);
    expect(banners.reveals, 1);
    expect(videoPlatform.calls, isNot(contains('pause:0')));
    await tester.tap(find.byTooltip('关闭小窗'));
    await tester.pump();
    expect(awake.reveals, 1);
    expect(banners.reveals, 1);
    await _unmountPlayerPage(tester);
  });

  testWidgets('小窗还原后忽略原页面尚未完成的点播请求', (tester) async {
    await startMini(tester);
    final origin = tester.element(find.text('打开影片'));
    final pending = Completer<Video>();
    final result = pending.future.then((video) {
      if (!origin.mounted) return null;
      return PlayerPage(
        video: video,
        episode: video.episodes.last,
      ).open(origin);
    });
    await tester.tap(find.byTooltip('还原播放器'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    pending.complete(_playableSeries('https://example.com/other'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(videoPlatform.playing, {0: true});
    expect(find.byType(PlayerPage, skipOffstage: false), findsOneWidget);
    expect(await result, isNull);
    await _unmountPlayerPage(tester);
  });

  testWidgets('应用内小窗播放片尾时不触发隐藏的倒计时，完播后正常连播', (tester) async {
    SharedPreferences.setMockInitialValues({
      skipPolicyStoreKey:
          '{"test-source:1":{"introSeconds":0,"outroSeconds":60}}',
    });
    await startMini(tester);
    videoPlatform.positions[0] = const Duration(minutes: 9, seconds: 10);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(videoPlatform.playing[0], isTrue);
    await tester.tap(find.byTooltip('暂停'));
    await tester.pump();
    expect(videoPlatform.playing[0], isFalse);
    await tester.tap(find.byTooltip('播放'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(videoPlatform.playing, {0: true});
    videoPlatform.emitCompleted(0);
    await _pumpUntil(tester, () => videoPlatform.playing[1] == true);
    expect(miniWindow, findsOneWidget);
    expect(videoPlatform.dataSources.last.uri, endsWith('/2.mp4'));
    await _unmountPlayerPage(tester);
  });

  for (final mini in [false, true]) {
    testWidgets('缓冲期间切到后台仍发送暂停指令，回到前台恢复播放 (小窗 $mini)', (tester) async {
      if (mini) {
        await startMini(tester);
      } else {
        final video = _playableSeries('https://example.com/window');
        await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
          fromRoute: true,
        );
      }
      videoPlatform.emitBuffering(0, buffering: true);
      await tester.pump();
      videoPlatform.calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(videoPlatform.calls, contains('pause:0'));
      expect(videoPlatform.calls, isNot(contains('play:0')));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(videoPlatform.playing[0], isTrue);
      await _unmountPlayerPage(tester);
    });
  }

  void pushDownloads(NavigatorState navigator) {
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const DownloadManagementPage()),
    );
  }

  testWidgets('返回普通播放器先关闭下载页上方的小窗，再缩小仅保留一个会话', (tester) async {
    final video = _playableSeries('https://example.com/window');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    pushDownloads(navigator);
    await pumpNavigationFrames(tester);
    final downloads = tester.element(find.byType(DownloadManagementPage));
    unawaited(
      PlayerPage(video: video, episode: video.episodes.last).open(downloads),
    );
    await pumpNavigationFrames(tester);
    await openWindow(tester, '应用内小窗');
    expect(miniWindow, findsOneWidget);
    expect(videoPlatform.playing, {0: false, 1: true});

    videoPlatform.calls.clear();
    navigator.pop();
    await pumpNavigationFrames(tester);
    expect(videoPlatform.playing, {0: true, 1: false});
    expect(videoPlatform.calls, containsAllInOrder(['pause:1', 'play:0']));
    expect(
      videoPlatform.calls.where((call) => call == 'dispose:1'),
      hasLength(1),
    );
    expect(miniWindow, findsNothing);

    await openWindow(tester, '应用内小窗');
    expect(miniWindow, findsOneWidget);
    expect(find.byKey(const ValueKey('fake-video-0')), findsOneWidget);
    await tester.tap(find.byTooltip('关闭小窗'));
    await tester.pump();
    expect(miniWindow, findsNothing);
    expect(videoPlatform.playing, {0: false, 1: false});
    await _unmountPlayerPage(tester);
  });

  testWidgets('直接返回普通播放器时先暂停离开的播放器，再恢复底页', (tester) async {
    final video = _playableSeries('https://example.com/window');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    final first = tester.element(find.byType(PlayerPage));
    final navigator = Navigator.of(first);
    unawaited(
      PlayerPage(video: video, episode: video.episodes.last).open(first),
    );
    await pumpNavigationFrames(tester);
    expect(videoPlatform.playing, {0: false, 1: true});
    videoPlatform.calls.clear();
    navigator.pop();
    await pumpNavigationFrames(tester);
    expect(videoPlatform.calls, containsAllInOrder(['pause:1', 'play:0']));
    expect(videoPlatform.playing, {0: true, 1: false});
    await _unmountPlayerPage(tester);
  });

  testWidgets('已安装控制器恢复回执晚于下载页往返，仍只补发一次播放', (tester) async {
    final video = _playableVideo('https://example.com/resume.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await tester.tap(find.byTooltip('暂停').hitTestable());
    await tester.pump();
    expect(videoPlatform.playing[0], isFalse);
    final gate = Completer<void>();
    videoPlatform.speedGate = gate;
    videoPlatform.calls.clear();
    await tester.tap(find.byTooltip('播放').hitTestable());
    await tester.pump();
    expect(
      videoPlatform.calls,
      containsAllInOrder(['play:0', 'setPlaybackSpeed:0:1.0']),
    );
    pushDownloads(navigator);
    await pumpNavigationFrames(tester);
    expect(videoPlatform.playing[0], isFalse);
    videoPlatform.calls.clear();
    navigator.pop();
    await pumpNavigationFrames(tester);
    gate.complete();
    await tester.pump();
    expect(videoPlatform.calls.where((call) => call == 'play:0'), hasLength(1));
    expect(videoPlatform.playing[0], isTrue);
    expect(wakelockPlatform.isEnabled, isTrue);
    await _unmountPlayerPage(tester);
  });

  for (final resumeFirst in [true, false]) {
    testWidgets('下载通知覆盖普通播放器后仅返回播放页时恢复（先回前台 $resumeFirst）', (tester) async {
      final video = _playableSeries('https://example.com/window');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        fromRoute: true,
      );
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      expect(videoPlatform.playing[0], isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(videoPlatform.playing[0], isFalse);
      if (resumeFirst) {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
      }
      videoPlatform.calls.clear();
      pushDownloads(navigator);
      if (!resumeFirst) {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      await pumpNavigationFrames(tester);
      expect(videoPlatform.calls, isNot(contains('play:0')));
      expect(videoPlatform.playing[0], isFalse);
      expect(wakelockPlatform.isEnabled, isFalse);

      final downloads = tester.element(find.byType(DownloadManagementPage));
      unawaited(
        PlayerPage(video: video, episode: video.episodes.last).open(downloads),
      );
      await pumpNavigationFrames(tester);
      expect(videoPlatform.playing, {0: false, 1: true});
      navigator.pop();
      await pumpNavigationFrames(tester);
      expect(videoPlatform.playing, {0: false, 1: false});
      navigator.pop();
      await pumpNavigationFrames(tester);
      expect(videoPlatform.playing, {0: true, 1: false});
      await _unmountPlayerPage(tester);
    });
  }

  testWidgets('播放器菜单不打断播放，覆盖菜单的页面仍会暂停，手动暂停后返回不自启', (tester) async {
    final video = _playableSeries('https://example.com/window');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    videoPlatform.calls.clear();
    await tester.tap(find.byTooltip('小窗播放'));
    await pumpNavigationFrames(tester);
    expect(videoPlatform.calls, isNot(contains('pause:0')));
    pushDownloads(navigator);
    await pumpNavigationFrames(tester);
    expect(videoPlatform.playing[0], isFalse);
    navigator.pop();
    await pumpNavigationFrames(tester);
    expect(find.text('系统画中画'), findsOneWidget);
    expect(videoPlatform.playing[0], isTrue);
    navigator.pop();
    await pumpNavigationFrames(tester);
    await tester.tap(find.byTooltip('暂停').hitTestable());
    await tester.pump();
    videoPlatform.calls.clear();
    pushDownloads(navigator);
    await pumpNavigationFrames(tester);
    navigator.pop();
    await pumpNavigationFrames(tester);
    expect(videoPlatform.calls, isNot(contains('play:0')));
    expect(videoPlatform.playing[0], isFalse);
    await _unmountPlayerPage(tester);
  });

  testWidgets('被覆盖期间初始化完成不抢播，后台返回播放页仍等前台恢复', (tester) async {
    videoPlatform.initializationPlan = [_InitializationResult.pending];
    final video = _playableSeries('https://example.com/window');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    pushDownloads(navigator);
    videoPlatform.emitInitialized(0);
    await pumpNavigationFrames(tester);
    expect(videoPlatform.calls, isNot(contains('play:0')));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    navigator.pop();
    await tester.pump();
    expect(videoPlatform.calls, isNot(contains('play:0')));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpNavigationFrames(tester);
    expect(videoPlatform.playing[0], isTrue);
    await _unmountPlayerPage(tester);
  });

  for (final returnEarly in [false, true]) {
    testWidgets('起播命令仍在等待平台回执时，覆盖立即暂停，返回恢复（提前返回 $returnEarly）', (tester) async {
      // video_player 已向平台发送 play，仍在等待后续的倍速设置。
      final gate = Completer<void>();
      videoPlatform.speedGate = gate;
      final video = _playableVideo('https://example.com/slow-start.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        fromRoute: true,
      );
      expect(videoPlatform.playing[0], isTrue);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      pushDownloads(navigator);
      await pumpNavigationFrames(tester);
      expect(videoPlatform.playing[0], isFalse);
      if (returnEarly) {
        navigator.pop();
        await pumpNavigationFrames(tester);
      }
      gate.complete();
      await tester.pump();
      if (!returnEarly) {
        expect(videoPlatform.playing[0], isFalse);
        navigator.pop();
      }
      await pumpNavigationFrames(tester);
      expect(videoPlatform.playing[0], isTrue);
      await _unmountPlayerPage(tester);
    });
  }

  testWidgets('重播跳回片头期间打开下载页，跳转完成后仍保持暂停', (tester) async {
    final video = _playableVideo('https://example.com/replay.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    videoPlatform.emitCompleted(0);
    await tester.pump();
    await tester.pump();
    videoPlatform.calls.clear();
    final gate = Completer<void>();
    videoPlatform.seekGate = gate;
    await tester.tap(find.byKey(const ValueKey('player-center-replay-button')));
    await tester.pump();
    expect(videoPlatform.calls, contains('seekTo:0'));
    pushDownloads(navigator);
    gate.complete();
    await pumpNavigationFrames(tester);
    expect(videoPlatform.calls, isNot(contains('play:0')));
    navigator.pop();
    await pumpNavigationFrames(tester);
    expect(videoPlatform.playing[0], isTrue);
    await _unmountPlayerPage(tester);
  });

  for (final sameSeason in [false, true]) {
    testWidgets(
      'online progress updates only the downloaded season: $sameSeason',
      (tester) async {
        final video = _playableVideo('https://example.com/resume.mp4');
        final task = DownloadTask(
          taskId: 'old',
          sourceId: video.sourceId,
          sourceVideoId: '1',
          title: sameSeason ? '测试剧集 HD' : '测试剧集 第二季',
          playbackLineIdentity: 'line:1',
          episodeIdentity: 'episode:1',
          episodeId: '1',
          episodeName: '第1集',
          status: DownloadTaskStatus.completed,
        );
        final container = await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
          downloads: [task],
          fromRoute: true,
        );
        await _advancePlayback(tester, videoPlatform, playerId: 0, seconds: 16);
        await tester.binding.handlePopRoute();
        await pumpNavigationFrames(tester);
        final history =
            container.read(historyRepositoryProvider) as _FakeHistoryRepository;
        expect(history.records.last.positionMs, greaterThan(0));
        final progress = await container
            .read(offlineProgressRepositoryProvider)
            .load();
        expect(progress, sameSeason ? hasLength(1) : isEmpty);
        await _unmountPlayerPage(tester);
      },
    );
  }

  testWidgets('退出时进度保存晚于下载通知，不会弹出新打开的下载页', (tester) async {
    final video = _playableVideo('https://example.com/exit.mp4');
    final container = await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    final history =
        container.read(historyRepositoryProvider) as _FakeHistoryRepository;
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final gate = Completer<void>();
    history.saveGate = gate;
    history.records.clear();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(history.records, isNotEmpty);
    pushDownloads(navigator);
    gate.complete();
    await pumpNavigationFrames(tester);
    expect(find.byType(DownloadManagementPage), findsOneWidget);
    expect(videoPlatform.playing[0], isFalse);
    await _unmountPlayerPage(tester);
  });

  const pip = MethodChannel('jive/picture_in_picture');
  for (final accepted in [true, false]) {
    testWidgets('系统画中画仅在开启时允许失焦播放，退出恢复后台暂停 ($accepted)', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pip,
        (call) async => call.method == 'enter' ? accepted : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(pip, null));
      final video = _playableSeries('https://example.com/window');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        fromRoute: true,
      );
      await openWindow(tester, '系统画中画');
      expect(find.byTooltip('小窗播放'), accepted ? findsNothing : findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(videoPlatform.playing[0], accepted);
      if (accepted) {
        await messenger.handlePlatformMessage(
          pip.name,
          pip.codec.encodeMethodCall(const MethodCall('exit')),
          (_) {},
        );
        await tester.pump();
        expect(videoPlatform.playing[0], isFalse);
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(videoPlatform.playing[0], isTrue);
      expect(videoPlatform.lastPlayerId, 0);
      await _unmountPlayerPage(tester);
    });
  }

  testWidgets(
    'Android 缓冲时开启画中画，按暂停会撤销原生播放请求并更新按钮',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final actions = <bool>[];
      messenger.setMockMethodCallHandler(pip, (call) async {
        if (call.method == 'enter') {
          actions.add((call.arguments as Map)['playing'] as bool);
          return true;
        }
        if (call.method == 'playing') actions.add(call.arguments as bool);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(pip, null));
      final video = _playableSeries('https://example.com/window');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        fromRoute: true,
      );
      videoPlatform.emitBuffering(0, buffering: true);
      await tester.pump();
      await openWindow(tester, '系统画中画');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(actions.last, isTrue);
      videoPlatform.calls.clear();
      await messenger.handlePlatformMessage(
        pip.name,
        pip.codec.encodeMethodCall(const MethodCall('toggle')),
        (_) {},
      );
      await tester.pump();
      expect(videoPlatform.calls, contains('pause:0'));
      expect(videoPlatform.calls, isNot(contains('play:0')));
      expect(actions.last, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _unmountPlayerPage(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('Android 画中画响应暂停和继续，完播更新按钮且不会换集', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final actions = <bool>[];
    messenger.setMockMethodCallHandler(pip, (call) async {
      if (call.method == 'playing') actions.add(call.arguments as bool);
      return call.method == 'enter' ? true : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(pip, null));
    final video = _playableSeries('https://example.com/window');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      fromRoute: true,
    );
    await openWindow(tester, '系统画中画');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    for (final expected in [false, true]) {
      await messenger.handlePlatformMessage(
        pip.name,
        pip.codec.encodeMethodCall(const MethodCall('toggle')),
        (_) {},
      );
      await tester.pump();
      expect(videoPlatform.playing[0], expected);
    }
    videoPlatform.emitCompleted(0);
    await tester.pump();
    await tester.pump();
    expect(actions, [false, true, false]);
    expect(videoPlatform.lastPlayerId, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'iOS 画中画在 paused 继续，关闭后回到前台保持暂停',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pip,
        (call) async => call.method == 'enter' ? true : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(pip, null));
      final video = _playableSeries('https://example.com/window');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        fromRoute: true,
      );
      await openWindow(tester, '系统画中画');
      expect(find.text('返回播放器'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(videoPlatform.playing[0], isTrue);
      await messenger.handlePlatformMessage(
        pip.name,
        pip.codec.encodeMethodCall(const MethodCall('exit', false)),
        (_) {},
      );
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(videoPlatform.playing[0], isFalse);
      expect(find.byType(VideoPlayer), findsOneWidget);
      await _unmountPlayerPage(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final restore in [false, true]) {
    testWidgets(
      'iOS 第二个播放器申请被拒后，原画中画会话独占退出事件且只在可见时恢复 ($restore)',
      (tester) async {
        final messenger = tester.binding.defaultBinaryMessenger;
        var enters = 0;
        var stops = 0;
        messenger.setMockMethodCallHandler(pip, (call) async {
          if (call.method == 'enter') return ++enters != 2;
          if (call.method == 'stop') stops++;
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(pip, null));
        final video = _playableSeries('https://example.com/window');
        await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
          fromRoute: true,
        );
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        await openWindow(tester, '系统画中画');
        expect(find.text('返回播放器'), findsOneWidget);
        pushDownloads(navigator);
        await pumpNavigationFrames(tester);
        expect(videoPlatform.playing[0], isTrue);
        final downloads = tester.element(find.byType(DownloadManagementPage));
        videoPlatform.calls.clear();
        unawaited(
          PlayerPage(
            video: video,
            episode: video.episodes.last,
          ).open(downloads),
        );
        await pumpNavigationFrames(tester);
        expect(videoPlatform.playing, {0: false, 1: true});
        expect(videoPlatform.calls, containsAllInOrder(['pause:0', 'play:1']));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(videoPlatform.playing, {0: false, 1: false});
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(videoPlatform.playing, {0: false, 1: true});
        // AVKit 的播放键可以绕过 Dart，旧画中画不能抢回播放。
        videoPlatform.emitNativePlay(0);
        await tester.pump();
        expect(videoPlatform.playing, {0: false, 1: true});
        await openWindow(tester, '系统画中画');
        expect(enters, 2);
        expect(find.byTooltip('小窗播放'), findsOneWidget);
        expect(stops, 0);
        await messenger.handlePlatformMessage(
          pip.name,
          pip.codec.encodeMethodCall(MethodCall('exit', restore)),
          (_) {},
        );
        await tester.pump();
        expect(videoPlatform.playing, {0: false, 1: true});
        if (restore) {
          // 原生播放状态来自 video_player 的事件通道，可能晚于画中画 exit。
          videoPlatform.emitNativePlay(0);
          await tester.pump();
          expect(videoPlatform.playing, {0: false, 1: true});
        }
        navigator.pop();
        await pumpNavigationFrames(tester);
        navigator.pop();
        await pumpNavigationFrames(tester);
        expect(find.text('返回播放器'), findsNothing);
        expect(videoPlatform.playing[0], restore);
        await openWindow(tester, '系统画中画');
        expect(find.text('返回播放器'), findsOneWidget);
        await _unmountPlayerPage(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'iOS 暂停后从系统画中画播放，退出时同步原生进度 (还原 $restore)',
      (tester) async {
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          pip,
          (call) async => call.method == 'enter' ? true : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(pip, null));
        final video = _playableSeries('https://example.com/window');
        final container = await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
          fromRoute: true,
        );
        final history =
            container.read(historyRepositoryProvider) as _FakeHistoryRepository;
        await tester.tap(find.byTooltip('暂停').hitTestable());
        await tester.pump();
        await openWindow(tester, '系统画中画');
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        // AVKit 改变原生播放状态，不经过 Dart 的 play()，轮询仍处于暂停。
        videoPlatform.emitNativePlay(0);
        videoPlatform.positions[0] = const Duration(seconds: 20);
        await tester.pump(const Duration(seconds: 20));
        if (restore) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
        }
        await messenger.handlePlatformMessage(
          pip.name,
          pip.codec.encodeMethodCall(MethodCall('exit', restore)),
          (_) {},
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(history.records.last.positionMs, 20000);
        expect(videoPlatform.playing[0], restore);
        expect(videoPlatform.seekPositions, isEmpty);
        if (restore) {
          videoPlatform.positions[0] = const Duration(seconds: 35);
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 15));
          expect(history.records.last.positionMs, 35000);
        }
        await _unmountPlayerPage(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final rememberSource in [true, false]) {
    testWidgets(
      'sustained online playback remembers source only for a user start ($rememberSource)',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          RecentPlaybackSource.key: 'previous',
        });
        final video = _playableSeries('https://example.com/recent-source');
        final container = await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
          rememberSource: rememberSource,
        );
        await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
        final prefs = await SharedPreferences.getInstance();
        await _advancePlayback(tester, videoPlatform, playerId: 0, seconds: 4);
        expect(prefs.getString(RecentPlaybackSource.key), 'previous');
        await _advancePlayback(tester, videoPlatform, playerId: 0, seconds: 2);
        await tester.pump();
        expect(
          prefs.getString(RecentPlaybackSource.key),
          rememberSource ? _testSource.id : 'previous',
        );
        expect(
          await container.read(recentPlaybackSourceProvider.future),
          rememberSource ? _testSource.id : 'previous',
        );
        await _unmountPlayerPage(tester);
      },
    );
  }

  testWidgets(
    'compatibility restart requires confirmation and preserves failed startup position',
    (tester) async {
      const channel = MethodChannel('jive/playback_compatibility');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'state') {
              return {'supported': true, 'active': false, 'mode': 'automatic'};
            }
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      videoPlatform.initializationPlan = [_InitializationResult.failure];
      videoPlatform.playbackErrorMessage =
          'MediaCodecVideoRenderer [JIVE_SURFACE_COMPAT_CANDIDATE]';
      final video = _playableSeries('https://example.com/compat');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        resumePosition: const Duration(seconds: 35),
      );
      await _pumpUntil(tester, () => find.text('尝试兼容模式').evaluate().isNotEmpty);
      expect(calls.where((c) => c.method == 'applyMode'), isEmpty);
      await tester.tap(find.text('尝试兼容模式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.method == 'restart'), isEmpty);
      await tester.tap(find.text('尝试兼容模式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存并重启'));
      await _pumpUntil(tester, () => calls.any((c) => c.method == 'restart'));
      final args =
          calls.firstWhere((c) => c.method == 'applyMode').arguments as Map;
      final saved = PlaybackCompatibilityResume.decode(
        args['resume'] as String,
      )!;
      expect(saved.positionMs, 35000);
      expect(saved.sourceId, video.sourceId);
      expect(saved.episodeId, video.episodes.first.id);
      expect(saved.lineIdentity, video.playbackLines.first.identity);
      await _unmountPlayerPage(tester);
    },
  );

  for (final (size, textScale) in [
    (const Size(390, 844), 1.0),
    (const Size(844, 390), 2.0),
  ]) {
    testWidgets(
      'loading progress shows the actual initialization phase at $size',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        videoPlatform.initializationPlan = [_InitializationResult.pending];
        final video = _playableVideo('https://cdn.example.com/1.mp4');
        await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
          textScale: textScale,
        );
        await _pumpUntil(tester, () => videoPlatform.dataSources.isNotEmpty);
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('正在加载画面…'), findsOneWidget);
        expect(find.text('正在获取播放信息…'), findsNothing);
        expect(tester.takeException(), isNull);
        videoPlatform.emitInitialized(videoPlatform.lastPlayerId);
        await _pumpUntil(
          tester,
          () => find.byType(VideoPlayer).evaluate().isNotEmpty,
        );
        expect(find.byType(PlaybackLoadingView), findsNothing);
        await _unmountPlayerPage(tester);
      },
    );
  }

  for (final intro in [false, true]) {
    testWidgets(
      'loading progress describes ${intro ? 'intro skipping' : 'resume positioning'} while seek is pending',
      (tester) async {
        if (intro) {
          SharedPreferences.setMockInitialValues({
            skipPolicyStoreKey:
                '{"test-source:1":{"introSeconds":30,"outroSeconds":0}}',
          });
        }
        videoPlatform.seekGate = Completer<void>();
        final video = _playableVideo('https://cdn.example.com/1.mp4');
        await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
          resumePosition: intro ? Duration.zero : const Duration(seconds: 90),
        );
        await _pumpUntil(tester, () => videoPlatform.seekPositions.isNotEmpty);
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text(intro ? '正在跳过片头…' : '正在恢复播放进度…'), findsOneWidget);
        videoPlatform.seekGate!.complete();
        await _pumpUntil(
          tester,
          () => find.byType(VideoPlayer).evaluate().isNotEmpty,
        );
        expect(find.byType(PlaybackLoadingView), findsNothing);
        await _unmountPlayerPage(tester);
      },
    );
  }

  testWidgets('loading progress describes a pending explicit address refresh', (
    tester,
  ) async {
    final video = _playableVideo('https://cdn.example.com/1.mp4');
    final repository = _FakeVideoRepository(video);
    await _pumpPlayerPage(tester, video: video, repository: repository);
    await _pumpUntil(
      tester,
      () => find.byType(VideoPlayer).evaluate().isNotEmpty,
    );
    videoPlatform.emitError(videoPlatform.lastPlayerId);
    await _pumpUntil(tester, () => find.text('重新获取并重试').evaluate().isNotEmpty);
    repository.resolutionGate = Completer<Video>();
    await tester.tap(find.text('重新获取并重试'));
    await _pumpUntil(tester, () => repository.resolveCalls == 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('正在重新获取播放地址…'), findsOneWidget);
    repository.resolutionGate!.complete(video);
    await _pumpUntil(
      tester,
      () => find.byType(VideoPlayer).evaluate().isNotEmpty,
    );
    expect(find.byType(PlaybackLoadingView), findsNothing);
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'loading progress follows preparation and an expired address refresh',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final response = Completer<http.Response>();
      var requests = 0;
      await http.runWithClient(
        () async {
          final video = _playableVideo(
            'https://old.example.com/m3u8/?url=pending',
          );
          final fresh = _playableVideo('https://fresh.example.com/1.mp4');
          final repository = _FakeVideoRepository(fresh);
          repository.resolutionGate = Completer<Video>();
          final adapter = MacCmsV10Adapter(
            MockClient((_) async => http.Response('', 200)),
          );
          await _pumpPlayerPage(
            tester,
            video: video,
            repository: repository,
            registry: VodSourceRegistry(
              [_testSource],
              {'mac_cms_v10': adapter},
            ),
          );
          await _pumpUntil(tester, () => requests > 0);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(find.text('正在准备视频…'), findsOneWidget);
          final spinner = find.byType(CircularProgressIndicator);
          final spinnerElement = tester.element(spinner);
          final spinnerCenter = tester.getCenter(spinner);
          final infoPanel = tester.widget<PlayerInfoPanel>(
            find.byType(PlayerInfoPanel),
          );
          response.complete(http.Response('', 403));
          await _pumpUntil(tester, () => repository.resolveCalls == 1);
          await tester.pump();
          expect(find.text('播放地址已失效，正在重新获取…'), findsOneWidget);
          expect(tester.element(spinner), same(spinnerElement));
          expect(tester.getCenter(spinner), spinnerCenter);
          expect(
            tester.widget<PlayerInfoPanel>(find.byType(PlayerInfoPanel)),
            same(infoPanel),
          );
          expect(find.text('正在准备视频…'), findsNothing);
          repository.resolutionGate!.complete(fresh);
          await _pumpUntil(
            tester,
            () => find.byType(VideoPlayer).evaluate().isNotEmpty,
          );
          expect(find.byType(PlaybackLoadingView), findsNothing);
          await _unmountPlayerPage(tester);
        },
        () => MockClient((_) {
          requests++;
          return response.future;
        }),
      );
    },
  );

  for (final outcome in [
    'wrong season',
    'same season',
    'stop',
    'timeout',
    'manual',
  ]) {
    testWidgets('auto recovery rechecks expired backup address: $outcome', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final health = SourceHealthService();
      addTearDown(health.dispose);
      const title = '测试剧集 第二季';
      final original = _playableVideo(
        'https://old.example.com/1.mp4',
      ).copyWith(title: title);
      final pending = Completer<http.StreamedResponse>();
      var details = 0;
      var transportAborted = false;
      http.StreamedResponse catalog(String name, String url) {
        final bytes = utf8.encode(
          jsonEncode({
            'code': 1,
            'list': [
              {
                'vod_id': 42,
                'vod_name': name,
                'vod_play_from': 'line',
                'vod_play_url': '第1集\$$url',
              },
            ],
          }),
        );
        return http.StreamedResponse(Stream.value(bytes), 200);
      }

      final adapter = MacCmsV10Adapter(
        MockClient.streaming((request, _) async {
          if (request.url.queryParameters.containsKey('ids') &&
              ++details == 2) {
            if (request is http.AbortableRequest) {
              request.abortTrigger!.then((_) => transportAborted = true);
            }
            return pending.future;
          }
          return catalog(title, 'https://backup.example.com/m3u8/?url=expired');
        }),
      );
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => adapter,
        healthService: health,
      );
      addTearDown(repository.dispose);
      await http.runWithClient(() async {
        await _pumpPlayerPage(
          tester,
          video: original,
          repository: repository,
          registry: VodSourceRegistry(
            [_testSource, _backupSource],
            {'mac_cms_v10': adapter},
          ),
        );
        await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
        videoPlatform.emitError(0);
        await _pumpUntil(
          tester,
          () => details == 2,
          reason: 'backup did not refresh',
        );
        const freshUrl = 'https://fresh.example.com/1.mp4';
        if (outcome.endsWith('season')) {
          pending.complete(
            catalog(outcome == 'wrong season' ? '测试剧集 第一季' : title, freshUrl),
          );
          await _pumpUntil(
            tester,
            () =>
                videoPlatform.dataSources.length > 1 ||
                find.text('切换来源').evaluate().isNotEmpty,
          );
          if (outcome == 'same season') {
            expect(videoPlatform.dataSources.last.uri, freshUrl);
          } else {
            expect(videoPlatform.dataSources, hasLength(1));
            expect(find.text('切换来源'), findsOneWidget);
          }
        } else {
          if (outcome == 'timeout') {
            await tester.pump(const Duration(seconds: 11));
          } else {
            await tester.tap(find.text(outcome == 'manual' ? '手动选源' : '停止'));
          }
          await tester.pump();
          pending.complete(http.StreamedResponse(const Stream.empty(), 403));
          await tester.pump();
          for (final capability in [
            SourceCapability.detail,
            SourceCapability.resolve,
          ]) {
            final state = health.stateFor(_backupSource, capability);
            expect(state.samples.last.outcome, SourceHealthOutcome.neutral);
            expect(state.samples.last.reason, SourceFailureReason.cancelled);
            expect(state.status, isNot(SourceHealthStatus.cooling));
          }
          expect(transportAborted, isTrue);
        }
        for (final capability in [
          SourceCapability.detail,
          SourceCapability.resolve,
        ]) {
          final samples = health.stateFor(_backupSource, capability).samples;
          expect(samples, hasLength(2));
          expect(samples.last.automatic, isTrue);
        }
        if (outcome == 'wrong season') {
          final retry = await repository.fetchDetail(
            _backupSource,
            const VideoRef(sourceId: 'backup', sourceVideoId: '42'),
          );
          expect(retry.title, title);
          expect(details, 3);
        }
        await _unmountPlayerPage(tester);
        repository.dispose();
      }, () => MockClient((_) async => http.Response('', 403)));
    });
  }

  for (final type in ['age_v2', 'olevod_v1']) {
    testWidgets('a reused video id on $type cannot change season on retry', (
      tester,
    ) async {
      final old = _playableVideo(
        'https://old.example.com/1.mp4',
      ).copyWith(title: '测试剧集 第二季');
      final repository = _FakeVideoRepository(
        _playableVideo(
          'https://fresh.example.com/1.mp4',
        ).copyWith(title: '测试剧集 第一季'),
      );
      final source = VodSource(
        id: _testSource.id,
        name: type,
        baseUri: _testSource.baseUri,
        adapterType: type,
      );
      final client = MockClient((_) async => http.Response('', 404));
      addTearDown(client.close);
      await _pumpPlayerPage(
        tester,
        video: old,
        repository: repository,
        registry: VodSourceRegistry([source], builtInVodSourceAdapters(client)),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      );
      videoPlatform.emitError(videoPlatform.lastPlayerId);
      final retry = find.text('重新获取并重试');
      await _pumpUntil(tester, () => retry.evaluate().isNotEmpty);
      await tester.tap(retry);
      await tester.pump();
      await _pumpUntil(
        tester,
        () =>
            repository.resolveCalls > 0 &&
            (retry.evaluate().isNotEmpty ||
                videoPlatform.dataSources.length > 1),
      );
      expect(videoPlatform.dataSources.map((s) => s.uri), [
        'https://old.example.com/1.mp4',
      ]);
      expect(retry, findsOneWidget);
      await _unmountPlayerPage(tester);
    });
  }

  testWidgets(
    'a reused MacCMS id cannot replace the season on refresh or retry',
    (tester) async {
      final old = _playableVideo(
        'https://old.example.com/m3u8/?url=expired',
      ).copyWith(title: '测试剧集 第二季');
      final repository = _FakeVideoRepository(
        _playableVideo(
          'https://fresh.example.com/1.mp4',
        ).copyWith(title: '测试剧集 第一季'),
      );
      await http.runWithClient(() async {
        await _pumpPlayerPage(
          tester,
          video: old,
          repository: repository,
          registry: VodSourceRegistry(
            [_testSource],
            {
              'mac_cms_v10': MacCmsV10Adapter(
                MockClient((_) async => http.Response('', 200)),
              ),
            },
          ),
        );
        final retry = find.text('重新获取并重试');
        await _pumpUntil(
          tester,
          () =>
              retry.evaluate().isNotEmpty ||
              videoPlatform.dataSources.isNotEmpty,
        );
        expect(videoPlatform.dataSources, isEmpty);
        await tester.tap(retry);
        await tester.pump();
        await _pumpUntil(
          tester,
          () =>
              retry.evaluate().isNotEmpty ||
              videoPlatform.dataSources.isNotEmpty,
        );
        expect(repository.refreshRequests, [true, true]);
        expect(videoPlatform.dataSources, isEmpty);
        await _unmountPlayerPage(tester);
      }, () => MockClient((_) async => http.Response('', 403)));
    },
  );

  for (final status in [401, 403, 404, 410]) {
    testWidgets(
      'expired MacCMS address HTTP $status refreshes once before playback',
      (tester) async {
        await http.runWithClient(() async {
          final oldVideo = _playableVideo(
            'https://old.example.com/m3u8/?url=expired',
          );
          final repository = _FakeVideoRepository(
            _playableVideo('https://fresh.example.com/1.mp4'),
          );
          final adapter = MacCmsV10Adapter(
            MockClient((_) async => http.Response('', 200)),
          );
          await _pumpPlayerPage(
            tester,
            video: oldVideo,
            repository: repository,
            registry: VodSourceRegistry(
              [_testSource],
              {'mac_cms_v10': adapter},
            ),
          );
          await _pumpUntil(
            tester,
            () => videoPlatform.dataSources.isNotEmpty,
            reason: 'fresh address did not create a controller',
          );
          expect(repository.refreshRequests, [true]);
          expect(
            videoPlatform.dataSources.single.uri,
            'https://fresh.example.com/1.mp4',
          );
          await _unmountPlayerPage(tester);
        }, () => MockClient((_) async => http.Response('', status)));
      },
    );
  }

  testWidgets('persistent address rejection refreshes once and does not loop', (
    tester,
  ) async {
    var requests = 0;
    await http.runWithClient(
      () async {
        final oldVideo = _playableVideo(
          'https://old.example.com/m3u8/?url=expired',
        );
        final repository = _FakeVideoRepository(oldVideo);
        final adapter = MacCmsV10Adapter(
          MockClient((_) async => http.Response('', 200)),
        );
        await _pumpPlayerPage(
          tester,
          video: oldVideo,
          repository: repository,
          registry: VodSourceRegistry([_testSource], {'mac_cms_v10': adapter}),
        );
        await _pumpUntil(
          tester,
          () => find.text('重新获取并重试').evaluate().isNotEmpty,
        );
        expect(repository.refreshRequests, [true]);
        expect(requests, 2);
        expect(videoPlatform.dataSources, isEmpty);
        await _unmountPlayerPage(tester);
      },
      () => MockClient((_) async {
        requests++;
        return http.Response('', 403);
      }),
    );
  });

  testWidgets('server HTTP 502 does not refresh the detail address', (
    tester,
  ) async {
    await http.runWithClient(() async {
      final oldVideo = _playableVideo(
        'https://old.example.com/m3u8/?url=expired',
      );
      final repository = _FakeVideoRepository(oldVideo);
      final adapter = MacCmsV10Adapter(
        MockClient((_) async => http.Response('', 200)),
      );
      await _pumpPlayerPage(
        tester,
        video: oldVideo,
        repository: repository,
        registry: VodSourceRegistry([_testSource], {'mac_cms_v10': adapter}),
      );
      await _pumpUntil(
        tester,
        () => find.text('重新获取并重试').evaluate().isNotEmpty,
      );
      expect(repository.refreshRequests, isEmpty);
      await _unmountPlayerPage(tester);
    }, () => MockClient((_) async => http.Response('', 502)));
  });

  testWidgets(
    'stalled proxy falls back at eight seconds and logs the final direct mode',
    (tester) async {
      final video = _playableVideo('https://example.com/watchdog.m3u8');
      final selection = selectionFor(video, video.episodes.first)!;
      final content = ContentKeyBuilder().build(
        ContentKeyParts(
          sourceId: selection.sourceId,
          sourceVideoId: selection.sourceVideoId,
          playbackLineIdentity: selection.playbackLineIdentity,
          episodeIdentity: selection.episodeIdentity,
        ),
      );
      final manager = (await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'jive_watchdog_player',
        );
        final store = CacheIndexStore(directory);
        final manager = CacheManager(
          store: store,
          diskSpace: _FakeCacheDiskSpace(),
        );
        await manager.initialize();
        final entry = await manager.upsertEntry(
          CacheEntry(
            contentKeyVersion: content.version,
            contentKeyHash: content.hash,
            revisionKeyHash: 'watchdog',
            manifestFingerprint: 'watchdog',
            manifestBaseUrl: video.episodes.first.url,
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
        final id = 'sha256:${'a' * 64}';
        final file = store.resourceFile(content.hash, 'watchdog', id, 'ts');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(List.filled(188, 0x47));
        await manager.setExpectations(entry.key, 1);
        final lease = await manager.reserve(entry.key, 188);
        await lease!.commitResource(resourceId: id, size: 188, ext: 'ts');
        await store.saveProxyManifest(
          content.hash,
          'watchdog',
          '#EXTM3U\n#EXTINF:4.0,\n/play/old/res/$id\n#EXT-X-ENDLIST\n',
        );
        addTearDown(() async {
          await manager.flush();
          await directory.delete(recursive: true);
        });
        return manager;
      }))!;
      final trace = PlaybackStartupTrace.maybeStart(
        videoTitle: video.title,
        sourceId: video.sourceId,
        sourceVideoId: video.sourceVideoId,
        episode: video.episodes.first,
        offlineOnly: false,
      );
      final messages = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null) messages.add(message);
      };
      try {
        videoPlatform.initializationPlan = [
          _InitializationResult.pending,
          _InitializationResult.pending,
        ];
        await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
          cacheManager: manager,
          startupTrace: trace,
        );
        Future<void> waitForSources(int count) async {
          for (
            var attempts = 0;
            attempts < 200 && videoPlatform.dataSources.length < count;
            attempts++
          ) {
            await tester.runAsync(() async {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            });
            await tester.pump();
          }
          expect(videoPlatform.dataSources, hasLength(count));
          await tester.pump();
        }

        await waitForSources(1);
        expect(
          videoPlatform.dataSources.first.uri,
          startsWith('http://127.0.0.1:'),
        );
        await tester.pump(const Duration(seconds: 7));
        expect(videoPlatform.dataSources, hasLength(1));
        await tester.pump(const Duration(seconds: 1));
        await waitForSources(2);
        expect(videoPlatform.dataSources.last.uri, video.episodes.first.url);
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('视频加载较慢，正在尝试重新连接…'), findsOneWidget);
        videoPlatform.emitInitialized(videoPlatform.lastPlayerId);
        await _pumpUntil(
          tester,
          () => find.byType(VideoPlayer).evaluate().isNotEmpty,
        );
        if (trace != null) {
          final report = parsePlaybackTraceLogs(messages.join('\n')).single;
          expect(report.result, 'success');
          expect(report.mode, 'direct');
          expect((report.raw['playback'] as Map)['usedProxy'], isFalse);
          final stages = report.raw['stages'] as List;
          final proxy =
              stages.singleWhere(
                    (stage) => stage['name'] == 'controllerInitializeProxy',
                  )
                  as Map;
          expect((proxy['metadata'] as Map)['timeoutReason'], 'noProgress');
        }
        await _unmountPlayerPage(tester);
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        expect(tester.takeException(), isNull);
      } finally {
        debugPrint = originalDebugPrint;
      }
    },
  );

  for (final result in [
    _InitializationResult.success,
    _InitializationResult.pending,
  ]) {
    testWidgets(
      'startup trace survives refactoring for ${result.name} initialization',
      (tester) async {
        final video = _playableVideo('https://example.com/trace.mp4');
        final trace = PlaybackStartupTrace.maybeStart(
          videoTitle: video.title,
          sourceId: video.sourceId,
          sourceVideoId: video.sourceVideoId,
          episode: video.episodes.first,
          offlineOnly: false,
        )!;
        final messages = <String>[];
        final originalDebugPrint = debugPrint;
        debugPrint = (message, {wrapWidth}) {
          if (message != null) messages.add(message);
        };
        try {
          videoPlatform.initializationPlan = [result];
          await _pumpPlayerPage(
            tester,
            video: video,
            repository: _FakeVideoRepository(video),
            startupTrace: trace,
            resumePosition: const Duration(seconds: 15),
          );
          if (result == _InitializationResult.pending) {
            await _pumpUntil(
              tester,
              () => videoPlatform.dataSources.isNotEmpty,
            );
            expect(trace.isFinished, isFalse);
          } else {
            await _pumpUntil(tester, () => trace.isFinished);
          }
          await _unmountPlayerPage(tester);
          if (result == _InitializationResult.pending) {
            videoPlatform.emitInitialized(videoPlatform.lastPlayerId);
            await tester.pump();
          }
          expect(trace.isFinished, isTrue);
          final expectedResult = switch (result) {
            _InitializationResult.success => 'success',
            _InitializationResult.failure => 'failed',
            _InitializationResult.pending => 'cancelled',
          };
          expect(
            messages.where(
              (message) => message.startsWith('JIVE_PLAYBACK_TRACE_SUMMARY '),
            ),
            [contains('result=$expectedResult ')],
          );
          expect(tester.takeException(), isNull);
        } finally {
          debugPrint = originalDebugPrint;
        }
      },
      skip: !PlaybackTraceConfig.enabled,
    );
  }

  testWidgets(
    'PlaybackStatusIndicator shows a colored dot and handles long press',
    (tester) async {
      final semantics = tester.ensureSemantics();
      var longPressed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlaybackStatusIndicator(
              status: const PlaybackStatus(
                mode: PlaybackMode.streamingAndCaching,
              ),
              onLongPress: () => longPressed = true,
            ),
          ),
        ),
      );

      // 圆点取代文字标签：不再渲染状态文字，只渲染对应颜色的圆点。
      expect(find.text('边下边播'), findsNothing);
      final dot = tester.widget<Container>(
        find.descendant(
          of: find.byType(PlaybackStatusIndicator),
          matching: find.byType(Container),
        ),
      );
      final decoration = dot.decoration! as BoxDecoration;
      expect(decoration.shape, BoxShape.circle);
      expect(decoration.color, Colors.greenAccent);
      expect(
        tester.getSize(find.byKey(const ValueKey('playback-status-gesture'))),
        const Size.square(48),
      );

      final semanticsNode = tester.semantics.find(
        find.byType(PlaybackStatusIndicator),
      );
      expect(
        semanticsNode.getSemanticsData().hasAction(SemanticsAction.longPress),
        isTrue,
      );
      // ignore: deprecated_member_use
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        semanticsNode.id,
        SemanticsAction.longPress,
      );
      await tester.pump();
      expect(longPressed, isTrue);

      longPressed = false;
      await tester.longPress(find.byType(PlaybackStatusIndicator));
      expect(longPressed, isTrue);
      semantics.dispose();
    },
  );

  testWidgets('PlaybackStatusDetails shows skipped-ad copy', (tester) async {
    const report = AdFilterReport(
      version: 'adfilter-v2',
      originalCount: 619,
      removedCount: 19,
      removedMs: 76000,
      hits: [
        AdRuleHit(
          rule: AdFilterRule.midRollSandwich,
          start: 300,
          end: 318,
          totalMs: 76000,
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlaybackStatusDetails(
            status: const PlaybackStatus(
              mode: PlaybackMode.proxyWithoutCaching,
              reason: PlaybackFallbackReason.cacheUnavailable,
            ),
            adFilterStatus: report.statusText,
            adFilterDebug: report.debugLines,
          ),
        ),
      ),
    );

    expect(find.text('当前播放模式'), findsOneWidget);
    expect(find.text('在线播放'), findsOneWidget);
    expect(find.byKey(const ValueKey('ad-filter-status')), findsOneWidget);
    expect(find.text(report.statusText), findsOneWidget);
    expect(find.text('midRollSandwich  #300–318'), findsOneWidget);
  });

  testWidgets(
    'segment cache failure and recovery update the open status sheet',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final directory = Directory.systemTemp.createTempSync(
        'jive_cache_warning',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final manager = (await tester.runAsync(() async {
        final manager = CacheManager(
          store: CacheIndexStore(directory),
          diskSpace: _FakeCacheDiskSpace(),
        );
        await manager.initialize();
        return manager;
      }))!;
      const manifest =
          '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
          '#EXTINF:4,\nbad.ts\n#EXTINF:4,\ngood.ts\n#EXT-X-ENDLIST\n';
      final first = _playableVideo('https://example.com/cache-warning.m3u8');
      final episodes = [
        first.episodes.single,
        const Episode(
          id: '2',
          name: '第2集',
          url: 'https://example.com/next.m3u8',
          identity: 'episode:2',
        ),
      ];
      final video = first.copyWith(
        episodes: episodes,
        playbackLines: [
          PlaybackLine(
            id: '0',
            name: 'HLS',
            identity: 'line:1',
            episodes: episodes,
          ),
        ],
      );

      Future<void> waitForIo(bool Function() condition) async {
        for (var i = 0; i < 200 && !condition(); i++) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          });
          await tester.pump();
        }
        expect(condition(), isTrue, reason: 'playback I/O did not finish');
      }

      Future<String> readProxy(Uri uri) async {
        String? body;
        Object? error;
        await tester.runAsync(() async {
          final client = HttpOverrides.runWithHttpOverrides(
            HttpClient.new,
            _RealHttpOverrides(),
          );
          unawaited(() async {
            try {
              final request = await client.getUrl(uri);
              final response = await request.close();
              body = String.fromCharCodes(
                await response.expand((bytes) => bytes).toList(),
              );
            } catch (exception) {
              error = exception;
            } finally {
              client.close(force: true);
            }
          }());
        });
        await waitForIo(() => body != null || error != null);
        expect(error, isNull);
        return body!;
      }

      await http.runWithClient(
        () async {
          await _pumpPlayerPage(
            tester,
            video: video,
            repository: _FakeVideoRepository(video),
            cacheManager: manager,
          );
          final indicator = find.byKey(
            const ValueKey('playback-status-indicator'),
          );
          await waitForIo(() => indicator.evaluate().isNotEmpty);
          final uri = Uri.parse(videoPlatform.dataSources.single.uri!);
          expect(uri.host, '127.0.0.1');
          final resources = (await readProxy(uri))
              .split('\n')
              .where((line) => line.isNotEmpty && !line.startsWith('#'))
              .map(uri.resolve)
              .toList();
          expect(resources, hasLength(2));

          await tester.longPress(indicator);
          await tester.pumpAndSettle();
          final warning = find.text('有分片未能存入本地缓存，后续片段仍会尝试缓存。');
          expect(find.text('边下边播'), findsOneWidget);
          expect(warning, findsNothing);

          expect(await readProxy(resources.first), '<html>error</html>');
          expect(find.text('边下边播'), findsOneWidget);
          expect(warning, findsOneWidget);

          expect(await readProxy(resources.last), 'Gsegment');
          expect(find.text('边下边播'), findsOneWidget);
          expect(warning, findsNothing);

          await readProxy(resources.first);
          expect(warning, findsOneWidget);
          Navigator.of(
            tester.element(find.byType(PlaybackStatusDetails)),
          ).pop();
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(ChoiceChip, '第2集'));
          await waitForIo(
            () =>
                videoPlatform.dataSources.length == 2 &&
                indicator.evaluate().isNotEmpty,
          );
          await tester.longPress(indicator);
          await tester.pumpAndSettle();
          expect(find.text('边下边播'), findsOneWidget);
          expect(warning, findsNothing);

          await _unmountPlayerPage(tester);
          var proxyClosed = false;
          await tester.runAsync(() async {
            unawaited(() async {
              for (var i = 0; i < 200 && !proxyClosed; i++) {
                try {
                  final socket = await Socket.connect(uri.host, uri.port);
                  socket.destroy();
                  await Future<void>.delayed(const Duration(milliseconds: 5));
                } on SocketException {
                  proxyClosed = true;
                }
              }
            }());
          });
          await waitForIo(() => proxyClosed);
          await tester.runAsync(manager.flush);
        },
        () => MockClient((request) async {
          final body = switch (request.url.path) {
            '/cache-warning.m3u8' || '/next.m3u8' => manifest,
            '/bad.ts' => '<html>error</html>',
            '/good.ts' => 'Gsegment',
            _ => throw StateError('unexpected media request'),
          };
          return http.Response(body, 200);
        }),
      );
    },
  );

  testWidgets('PlaybackStatusDetails shows unrecognized-ad copy', (
    tester,
  ) async {
    const report = AdFilterReport(
      version: 'adfilter-v2',
      originalCount: 10,
      removedCount: 0,
      removedMs: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlaybackStatusDetails(
            status: const PlaybackStatus(
              mode: PlaybackMode.streamingAndCaching,
            ),
            adFilterStatus: report.statusText,
          ),
        ),
      ),
    );

    expect(find.text(report.statusText), findsOneWidget);
    expect(find.textContaining('未识别到可跳过分片'), findsOneWidget);
  });

  testWidgets('direct MP4 playback omits ad filter copy on status sheet', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final video = _playableVideo('https://old.example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('playback-status-indicator'))
          .evaluate()
          .isNotEmpty,
      reason: 'player did not finish initialization',
    );

    await tester.longPress(
      find.byKey(const ValueKey('playback-status-indicator')),
    );
    await tester.pumpAndSettle();
    expect(find.text('当前播放模式'), findsOneWidget);
    expect(find.byKey(const ValueKey('ad-filter-status')), findsNothing);
    expect(find.textContaining('广告过滤'), findsNothing);

    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'PlayerInfoPanel shows description and selectable episode chips',
    (tester) async {
      final video = _video();
      Episode? tapped;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: PlayerInfoPanel(
                video: video,
                current: video.episodes[1],
                onEpisodeTap: (e) => tapped = e,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('简介'), findsOneWidget);
      expect(find.text('这是一部测试剧集的简介。'), findsOneWidget);
      expect(find.text('选集（3）'), findsOneWidget);
      expect(find.byType(EpisodeGrid), findsOneWidget);
      expect(find.byKey(const ValueKey('skip-intro-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('skip-outro-button')), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '第1集'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '第2集'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '第3集'), findsOneWidget);

      final current = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, '第2集'),
      );
      expect(current.selected, isTrue);
      expect(current.selectedColor, AppColors.accent);
      expect(current.labelStyle?.color, AppColors.onAccent);

      await tester.tap(find.text('倒序'));
      await tester.pump();

      expect(
        tester
            .widgetList<ChoiceChip>(find.byType(ChoiceChip))
            .map((chip) => (chip.label as Text).data),
        ['第3集', '第2集', '第1集'],
      );
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '第2集'))
            .selected,
        isTrue,
      );
      await tester.tap(find.widgetWithText(ChoiceChip, '第3集'));
      expect(tapped?.id, '3');
      expect(tapped?.name, '第3集');

      await tester.tap(find.text('正序'));
      await tester.pump();
      expect(
        (tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).first.label
                as Text)
            .data,
        '第1集',
      );
    },
  );

  testWidgets(
    'PlayerInfoPanel uses the light palette outside the video surface',
    (tester) async {
      final video = _video();
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildLightTheme(),
            home: Scaffold(
              body: PlayerInfoPanel(
                video: video,
                current: video.episodes.first,
                onEpisodeTap: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final heading = tester.widget<Text>(find.text('简介'));
      final skipButton = tester.widget<ButtonStyleButton>(
        find.descendant(
          of: find.byKey(const ValueKey('skip-intro-button')),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      final unselected = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, '第2集'),
      );
      expect(heading.style?.color, AppPalette.light.text);
      expect(
        skipButton.style?.foregroundColor?.resolve(const {}),
        AppPalette.light.text,
      );
      expect(unselected.labelStyle?.color, AppPalette.light.secondary);
    },
  );

  testWidgets('PlayerInfoPanel shows fallback when description is empty', (
    tester,
  ) async {
    final video = _video();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PlayerInfoPanel(
              video: Video(
                id: video.id,
                title: video.title,
                episodes: video.episodes,
              ),
              current: video.episodes.first,
              onEpisodeTap: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('暂无简介'), findsOneWidget);
  });

  testWidgets(
    'PlayerInfoPanel groups episodes by 100 and expands the current group',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = Video(
        id: '1',
        title: '测试剧集',
        description: '这是一部测试剧集的简介。',
        episodes: List.generate(
          250,
          (i) => Episode(
            id: '${i + 1}',
            name: '第${i + 1}集',
            url: 'https://example.com/$i.m3u8',
          ),
        ),
      );
      Episode? tapped;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: PlayerInfoPanel(
                video: video,
                current: video.episodes[169],
                onEpisodeTap: (episode) => tapped = episode,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('选集（250）'), findsOneWidget);
      expect(find.text('第 1–100 集'), findsOneWidget);
      expect(find.text('第 101–200 集'), findsOneWidget);
      expect(find.text('第 201–250 集'), findsOneWidget);
      expect(find.text('第170集'), findsOneWidget);
      expect(find.text('第1集'), findsNothing);
      expect(find.text('第101集'), findsOneWidget);

      final current = find.widgetWithText(ChoiceChip, '第170集');
      await tester.ensureVisible(current);
      await tester.pump();
      await tester.tap(current);
      expect(tapped, same(video.episodes[169]));
      await tester.ensureVisible(find.text('第 1–100 集'));
      await tester.pump();
      await tester.tap(find.text('第 1–100 集'));
      await tester.pump();
      expect(find.text('第1集'), findsOneWidget);

      final sort = find.text('倒序');
      await tester.scrollUntilVisible(sort, -300);
      await tester.pump();
      await tester.tap(sort);
      await tester.pump();

      expect(find.text('第 250–151 集'), findsOneWidget);
      expect(find.text('第 150–51 集'), findsOneWidget);
      expect(find.text('第 50–1 集'), findsOneWidget);
      expect(find.text('第150集'), findsNothing);
      expect(tester.widget<ChoiceChip>(current).selected, isTrue);
      final firstInGroup = find.widgetWithText(ChoiceChip, '第250集');
      await tester.ensureVisible(firstInGroup);
      await tester.pump();
      await tester.tap(firstInGroup);
      expect(tapped, same(video.episodes[249]));
    },
  );

  testWidgets('portrait title sits beside the back button', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final video = _playableVideo('https://old.example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('playback-status-indicator'))
          .evaluate()
          .isNotEmpty,
      reason: 'player did not finish initialization',
    );

    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.centerTitle, isFalse);
    final back = tester.getCenter(find.byTooltip('返回'));
    final title = tester.getCenter(find.text('测试剧集'));
    expect(title.dx, greaterThan(back.dx));
    expect(title.dx, lessThan(tester.getSize(find.byType(AppBar)).width / 2));
    expect((title.dy - back.dy).abs(), lessThan(16));

    await _unmountPlayerPage(tester);
  });

  testWidgets('playback speed menu scrolls on short screens and supports 3×', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 240);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final video = _playableVideo('https://example.com/1.mp4');

    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('playback-speed-menu'))
          .evaluate()
          .isNotEmpty,
      reason: 'player did not finish initialization',
    );

    final speedMenu = tester.widget<PopupMenuButton<double>>(
      find.descendant(
        of: find.byKey(const ValueKey('playback-speed-menu')),
        matching: find.byType(PopupMenuButton<double>),
      ),
    );
    expect(speedMenu.constraints?.maxHeight, lessThanOrEqualTo(208));

    await tester.tap(find.byKey(const ValueKey('playback-speed-menu')));
    await tester.pumpAndSettle();
    expect(find.text('3×'), findsOneWidget);

    await tester.ensureVisible(find.text('3×'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('3×'));
    await tester.pumpAndSettle();

    expect(
      videoPlatform.calls,
      contains('setPlaybackSpeed:${videoPlatform.lastPlayerId}:3.0'),
    );
    expect(find.text('3×'), findsOneWidget);

    await _unmountPlayerPage(tester);
  });

  for (final fraction in [0.15, 0.5, 0.85]) {
    testWidgets('hold at $fraction restores the selected 3× speed', (
      tester,
    ) async {
      final video = _playableVideo('https://example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
      await tester.tap(find.byKey(const ValueKey('playback-speed-menu')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('3×'));
      await tester.tap(find.text('3×'));
      await tester.pumpAndSettle();
      final bounds = tester.getRect(find.byType(PlayerGestureLayer));
      final finger = await tester.startGesture(
        Offset(bounds.left + bounds.width * fraction, bounds.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:2.0');
      await finger.moveBy(const Offset(30, 0));
      await tester.pump();
      expect(videoPlatform.seekPositions, isEmpty);
      await finger.up();
      await tester.pump();
      expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:3.0');
      expect(find.text('3×'), findsOneWidget);
      await _unmountPlayerPage(tester);
    });
  }

  for (final interruption in ['pause', 'completed', 'error']) {
    testWidgets('2× hold ends on $interruption before finger release', (
      tester,
    ) async {
      final video = _playableVideo('https://example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
      final current = tester
          .widget<VideoPlayer>(find.byType(VideoPlayer))
          .controller;
      final bounds = tester.getRect(find.byType(PlayerGestureLayer));
      final finger = await tester.startGesture(
        Offset(bounds.right - 50, bounds.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(current.value.playbackSpeed, 2);
      if (interruption == 'pause') {
        await tester.tap(find.byTooltip('暂停'));
      } else if (interruption == 'completed') {
        videoPlatform.emitCompleted(0);
      } else {
        videoPlatform.emitError(0);
      }
      await tester.pump();
      await tester.pump();
      expect(current.value.playbackSpeed, 1);
      await finger.up();
      await tester.pump();
      await _unmountPlayerPage(tester);
    });
  }

  testWidgets('rejected 2× hold restores base speed and hides boost feedback', (
    tester,
  ) async {
    final video = _playableVideo('https://example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
    videoPlatform.rejectBoost = true;
    final current = tester
        .widget<VideoPlayer>(find.byType(VideoPlayer))
        .controller;
    final bounds = tester.getRect(find.byType(PlayerGestureLayer));
    final finger = await tester.startGesture(
      Offset(bounds.right - 50, bounds.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(current.value.playbackSpeed, 1);
    final indicator = tester.widget<PlayerGestureIndicator>(
      find.byType(PlayerGestureIndicator).first,
    );
    expect(indicator.speedBoosting.value, isFalse);
    await finger.up();
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'canceling 2× hold while speed write is pending restores base speed',
    (tester) async {
      final video = _playableVideo('https://example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
      final gate = Completer<void>();
      videoPlatform.speedGate = gate;
      final current = tester
          .widget<VideoPlayer>(find.byType(VideoPlayer))
          .controller;
      final bounds = tester.getRect(find.byType(PlayerGestureLayer));
      final finger = await tester.startGesture(
        Offset(bounds.right - 50, bounds.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await finger.cancel();
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(current.value.playbackSpeed, 1);
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('new menu speed wins over a pending hold restoration', (
    tester,
  ) async {
    final video = _playableVideo('https://example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
    final gate = Completer<void>();
    videoPlatform.speedGate = gate;
    final current = tester
        .widget<VideoPlayer>(find.byType(VideoPlayer))
        .controller;
    final bounds = tester.getRect(find.byType(PlayerGestureLayer));
    final finger = await tester.startGesture(
      Offset(bounds.left + bounds.width * 0.25, bounds.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await finger.up();
    await tester.tap(find.byKey(const ValueKey('playback-speed-menu')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('3×'));
    await tester.tap(find.text('3×'));
    await tester.pump();
    gate.complete();
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(current.value.playbackSpeed, 3);
    expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:3.0');
    expect(find.text('3×'), findsOneWidget);
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'new episode hold does not wait for the old controller speed write',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(844, 390);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = _playableSeries('https://example.com');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      videoPlatform.speedGate = gate;
      final bounds = tester.getRect(find.byType(PlayerGestureLayer));
      final finger = await tester.startGesture(
        Offset(bounds.left + bounds.width * 0.25, bounds.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await finger.up();
      videoPlatform.speedGate = null;
      await tester.tap(find.byKey(const ValueKey('player-next-episode')));
      await _pumpUntil(
        tester,
        () =>
            find.byKey(const ValueKey('fake-video-1')).evaluate().isNotEmpty &&
            videoPlatform.playing[1] == true,
      );
      final current = tester
          .widget<VideoPlayer>(find.byType(VideoPlayer))
          .controller;
      final nextFinger = await tester.startGesture(
        Offset(bounds.left + bounds.width * 0.25, bounds.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(current.value.playbackSpeed, 2);
      gate.complete();
      await tester.pump();
      expect(current.value.playbackSpeed, 2);
      await nextFinger.up();
      await tester.pump();
      expect(current.value.playbackSpeed, 1);
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('long press shows a compact 2× indicator at the top right', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final controller = VideoPlayerController.networkUrl(
      Uri.parse('https://example.com/1.mp4'),
    );
    final previewPosition = ValueNotifier<Duration?>(null);
    final seekClock = ValueNotifier<Duration?>(null);
    final seekCommitting = ValueNotifier(false);
    final screenSeeking = ValueNotifier(false);
    final speedBoosting = ValueNotifier(true);
    final speedBoostFallback = ValueNotifier(false);
    final verticalDrag = ValueNotifier<({bool isVolume, double value})?>(null);
    addTearDown(() async {
      previewPosition.dispose();
      seekClock.dispose();
      seekCommitting.dispose();
      screenSeeking.dispose();
      speedBoosting.dispose();
      speedBoostFallback.dispose();
      verticalDrag.dispose();
      await controller.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 390,
              height: 220,
              child: PlayerGestureIndicator(
                controller: controller,
                previewPosition: previewPosition,
                seekClock: seekClock,
                seekCommitting: seekCommitting,
                screenSeeking: screenSeeking,
                speedBoosting: speedBoosting,
                speedBoostFallback: speedBoostFallback,
                verticalDrag: verticalDrag,
                positionBeforeSeek: Duration.zero,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final indicator = find.byKey(const ValueKey('speed-boost-indicator'));
    final opacity = tester.widget<AnimatedOpacity>(
      find.ancestor(of: indicator, matching: find.byType(AnimatedOpacity)),
    );
    final indicatorArea = tester.getRect(find.byType(PlayerGestureIndicator));
    final indicatorBounds = tester.getRect(indicator);
    expect(opacity.opacity, 1);
    expect(find.text('2× 播放中'), findsNothing);
    expect(indicatorBounds.center.dx, greaterThan(indicatorArea.center.dx));
    expect(indicatorBounds.center.dy, lessThan(indicatorArea.center.dy));
    expect(tester.widget<Icon>(find.byIcon(Icons.fast_forward)).size, 16);
    expect(tester.widget<Text>(find.text('2×')).style?.fontSize, 13);

    speedBoostFallback.value = true;
    await tester.pump();
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: indicator,
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity,
      0,
    );
    speedBoostFallback.value = false;
    await tester.pump();

    speedBoosting.value = false;
    await tester.pump();

    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: indicator,
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity,
      0,
    );
  });

  for (final fraction in [0.15, 0.85]) {
    testWidgets(
      '2× hold at $fraction falls back during buffering and retries only once',
      (tester) async {
        final video = _playableVideo('https://example.com/1.mp4');
        await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
        );
        await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
        final pauseCallsBefore = videoPlatform.calls
            .where((call) => call == 'pause:0')
            .length;
        final bounds = tester.getRect(find.byType(PlayerGestureLayer));
        final finger = await tester.startGesture(
          Offset(bounds.left + bounds.width * fraction, bounds.center.dy),
        );
        await tester.pump(const Duration(milliseconds: 600));
        expect(videoPlatform.calls, contains('setPlaybackSpeed:0:2.0'));

        videoPlatform.emitBuffering(0, buffering: true);
        await tester.pump();
        await tester.pump();
        expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:1.0');
        expect(find.byTooltip('缓冲中'), findsOneWidget);
        expect(find.byTooltip('播放'), findsNothing);
        expect(
          videoPlatform.calls.where((call) => call == 'pause:0').length,
          pauseCallsBefore,
        );

        videoPlatform.emitBuffering(0, buffering: false);
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(
          videoPlatform.calls
              .where((call) => call == 'setPlaybackSpeed:0:2.0')
              .length,
          2,
        );

        videoPlatform.emitBuffering(0, buffering: true);
        await tester.pump();
        await tester.pump();
        videoPlatform.emitBuffering(0, buffering: false);
        await tester.pump(const Duration(seconds: 3));
        expect(
          videoPlatform.calls
              .where((call) => call == 'setPlaybackSpeed:0:2.0')
              .length,
          2,
        );
        await finger.up();
        await tester.pump();
        await _unmountPlayerPage(tester);
      },
    );
  }

  testWidgets(
    'screen lock blocks playback gestures but keeps both-side 2× boost',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(844, 390);
      tester.view.padding = const FakeViewPadding(left: 59);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetPadding);
      final video = _playableVideo('https://example.com/1.mp4');

      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () =>
            find
                .byKey(const ValueKey('player-screen-lock-button'))
                .evaluate()
                .isNotEmpty &&
            videoPlatform.playing[videoPlatform.lastPlayerId] == true,
        reason: 'landscape player did not finish initialization',
      );
      expect(
        tester
            .getRect(find.byKey(const ValueKey('player-screen-lock-button')))
            .left,
        83,
      );

      await tester.tap(find.byKey(const ValueKey('playback-speed-menu')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('3×'));
      await tester.tap(find.text('3×'));
      await tester.pumpAndSettle();
      expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:3.0');

      await tester.tap(find.byKey(const ValueKey('player-screen-lock-button')));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byTooltip('解除锁定'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('player-locked-gesture-layer')),
        findsOneWidget,
      );
      expect(_controlsBarOpacity(tester), 0);

      final lockedLayer = find.byKey(
        const ValueKey('player-locked-gesture-layer'),
      );
      final lockedBounds = tester.getRect(lockedLayer);
      final pauseCallsBefore = videoPlatform.calls
          .where((call) => call == 'pause:0')
          .length;
      await tester.tapAt(lockedBounds.center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(lockedBounds.center);
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        videoPlatform.calls.where((call) => call == 'pause:0').length,
        pauseCallsBefore,
      );

      final seekCountBefore = videoPlatform.seekPositions.length;
      await tester.dragFrom(
        Offset(lockedBounds.center.dx - 80, lockedBounds.center.dy),
        const Offset(160, 0),
      );
      await tester.pump();
      expect(videoPlatform.seekPositions.length, seekCountBefore);

      for (final x in [
        lockedBounds.left + lockedBounds.width * 0.25,
        lockedBounds.left + lockedBounds.width * 0.75,
      ]) {
        final finger = await tester.startGesture(
          Offset(x, lockedBounds.center.dy),
        );
        await tester.pump(const Duration(milliseconds: 600));
        expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:2.0');
        await finger.up();
        await tester.pump();
        expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:3.0');
      }

      if (find.byTooltip('解除锁定').hitTestable().evaluate().isEmpty) {
        await tester.tapAt(lockedBounds.center);
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.tap(find.byTooltip('解除锁定'));
      await tester.pump(const Duration(milliseconds: 200));

      expect(
        find.byKey(const ValueKey('player-locked-gesture-layer')),
        findsNothing,
      );
      expect(_controlsBarOpacity(tester), 1);

      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('light portrait player keeps only the video surface dark', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final video = _playableVideo('https://example.com/1.mp4');

    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      theme: buildLightTheme(),
    );

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    final videoSurface = find.byKey(const ValueKey('player-video-surface'));
    expect(scaffold.backgroundColor, AppPalette.light.background);
    expect(Theme.of(tester.element(videoSurface)).brightness, Brightness.dark);
    expect(
      tester.widget<Text>(find.text('简介')).style?.color,
      AppPalette.light.text,
    );

    await _unmountPlayerPage(tester);
  });

  testWidgets('light landscape player keeps overlay text readable', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(844, 390);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final video = _playableSeries('https://example.com');

    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      theme: buildLightTheme(),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not finish initialization',
    );

    final videoSurface = find.byKey(const ValueKey('player-video-surface'));
    expect(
      DefaultTextStyle.of(tester.element(videoSurface)).style.color,
      AppColors.text,
    );
    expect(IconTheme.of(tester.element(videoSurface)).color, AppColors.text);
    expect(find.byKey(const ValueKey('player-top-scrim')), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('测试剧集 · 第1集')).style?.color,
      Colors.white,
    );
    expect(tester.widget<Text>(find.text('1×')).style?.color, Colors.white);
    expect(tester.widget<Text>(find.text('选集')).style?.color, Colors.white);

    await tester.tap(find.byKey(const ValueKey('player-episode-menu')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.text('第1集')).style?.color,
      AppColors.accent,
    );
    expect(tester.widget<Text>(find.text('第2集')).style?.color, AppColors.text);

    await _unmountPlayerPage(tester);
  });

  testWidgets('PlayerPage fits a 9:16 video at 320x568 with text scale 2', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    videoPlatform.videoSize = const Size(90, 160);
    final video = _playableVideo('https://old.example.com/1.mp4');

    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      textScale: 2,
    );
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('playback-status-indicator'))
          .evaluate()
          .isNotEmpty,
      reason: 'player did not finish initialization',
    );

    expect(videoPlatform.dataSources, hasLength(1));
    expect(find.byKey(const ValueKey('fake-video-0')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmountPlayerPage(tester);
  });

  testWidgets('PlayerPage retry creates the next controller with the fresh URL', (
    tester,
  ) async {
    const oldUrl = 'https://old.example.com/1.mp4';
    const freshUrl = 'https://fresh.example.com/1.mp4';
    final oldVideo = _playableVideo(oldUrl);
    final repository = _FakeVideoRepository(_playableVideo(freshUrl));
    videoPlatform.initializationPlan = [
      _InitializationResult.success,
      _InitializationResult.success,
    ];

    await _pumpPlayerPage(tester, video: oldVideo, repository: repository);
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'initial controller did not initialize',
    );
    videoPlatform.emitError(videoPlatform.lastPlayerId);
    await _pumpUntil(
      tester,
      () => find.text('重新获取并重试').evaluate().isNotEmpty,
      reason: 'initial controller playback failure was not shown',
    );
    expect(videoPlatform.dataSources.single.uri, oldUrl);

    await tester.tap(find.text('重新获取并重试'));
    await tester.pump(const Duration(milliseconds: 50));
    debugPrint(
      'retry debug: resolve=${repository.resolveCalls} '
      'sources=${videoPlatform.dataSources.map((source) => source.uri).toList()} '
      'calls=${videoPlatform.calls} '
      'texts=${tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).whereType<String>().toList()}',
    );
    await _pumpUntil(
      tester,
      () => videoPlatform.dataSources.length == 2,
      reason: 'retry did not create a second controller',
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-1')).evaluate().isNotEmpty,
      reason: 'fresh controller did not initialize',
    );

    expect(repository.resolveCalls, 1);
    expect(repository.refreshRequests, [true]);
    expect(videoPlatform.dataSources.last.uri, freshUrl);
    expect(tester.takeException(), isNull);
    await _unmountPlayerPage(tester);
  });

  testWidgets('line fallback skips a reused identity for the other half', (
    tester,
  ) async {
    const requested = Episode(
      id: '1',
      name: '第1集（下）',
      identity: 'episode:1',
      // An unsupported resolver fails before sending any HTTP request.
      url: 'invalid://example.com/m3u8/?url=expired',
    );
    const upper = Episode(
      id: '1',
      name: '第1集（上）',
      identity: 'episode:1',
      url: 'https://cdn.example.com/upper.mp4',
    );
    const lower = Episode(
      id: '1',
      name: '第1集 (下)',
      identity: 'episode:1',
      url: 'https://cdn.example.com/lower.mp4',
    );
    const first = [
      requested,
      Episode(
        id: '2',
        name: '第2集',
        identity: 'episode:2',
        url: 'https://cdn.example.com/2.mp4',
      ),
    ];
    final video = _playableSeries('https://cdn.example.com').copyWith(
      episodes: first,
      playbackLines: const [
        PlaybackLine(id: 'a', name: 'A', identity: 'a', episodes: first),
        PlaybackLine(id: 'b', name: 'B', identity: 'b', episodes: [upper]),
        PlaybackLine(
          id: 'c',
          name: 'C',
          identity: 'c',
          episodes: [upper, lower],
        ),
      ],
    );
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
    expect(videoPlatform.dataSources.single.uri, lower.url);
    await _unmountPlayerPage(tester);
  });

  for (final outcome in [
    'fourth source',
    'fallback',
    'third attempt',
    'exhausted',
    'deadline',
    'lookup timeout',
  ]) {
    testWidgets(
      'auto recovery keeps at most three lookups in flight: $outcome',
      (tester) async {
        final original = _playableSeries('https://old.example.com');
        final repository = _SwitchRepository(original);
        final sources = [
          _testSource,
          _backupSource.withAccess(enabled: false, search: true),
          for (final id in ['b', 'c', 'd', 'e'])
            VodSource(
              id: id,
              name: id,
              baseUri: Uri.parse('https://$id.example.com/api'),
              adapterType: 'mac_cms_v10',
            ),
        ];
        for (final source in sources.skip(2)) {
          if (outcome == 'fourth source' && source.id != 'e') continue;
          final series = _playableSeries('https://${source.id}.example.com');
          repository.backups[source.id] = Video(
            id: '1',
            title: original.title,
            sourceId: source.id,
            playbackLines: series.playbackLines,
            episodes: series.episodes,
          );
        }
        if (outcome == 'fourth source') {
          for (final id in ['b', 'c', 'd']) {
            repository.searchGates[id] = Completer<void>();
          }
        } else if (outcome == 'lookup timeout') {
          repository.searchGate = Completer<void>();
        }
        videoPlatform.initializationPlan = [
          _InitializationResult.failure,
          if (outcome == 'deadline') ...[
            _InitializationResult.pending,
            _InitializationResult.pending,
          ] else ...[
            _InitializationResult.success,
            _InitializationResult.success,
          ],
        ];
        final container = await _pumpPlayerPage(
          tester,
          video: original,
          resumePosition: const Duration(seconds: 90),
          repository: repository,
          registry: VodSourceRegistry(sources, const {}),
        );
        await _pumpUntil(tester, () => repository.searches.isNotEmpty);
        expect(repository.searches, ['b', 'c', 'd']);
        if (outcome == 'fourth source') {
          repository.searchGates['c']!.completeError(StateError('unavailable'));
          await _pumpUntil(tester, () => videoPlatform.playing[1] == true);
          expect(repository.searches, ['b', 'c', 'd', 'e']);
          expect(
            videoPlatform.dataSources.last.uri,
            'https://e.example.com/1.mp4',
          );
          videoPlatform.positions[1] = const Duration(seconds: 86);
        } else if (outcome == 'lookup timeout') {
          await tester.pump(const Duration(seconds: 6));
          expect(repository.searches, ['b', 'c', 'd', 'e']);
          await tester.pump(const Duration(seconds: 5));
          repository.searchGate!.complete();
          await tester.pump();
          expect(repository.resolveCalls, 0);
          expect(videoPlatform.dataSources, hasLength(1));
        } else if (outcome == 'deadline') {
          await _pumpUntil(tester, () => videoPlatform.dataSources.length == 2);
          await tester.pump(const Duration(seconds: 10));
          await _pumpUntil(tester, () => videoPlatform.dataSources.length == 3);
          await tester.pump(const Duration(seconds: 10));
          videoPlatform.emitInitialized(1);
          videoPlatform.emitInitialized(2);
          await tester.pump();
          expect(videoPlatform.playing.values, everyElement(isFalse));
        } else {
          await _pumpUntil(tester, () => videoPlatform.playing[1] == true);
          expect(videoPlatform.dataSources, hasLength(2));
          videoPlatform.emitError(1);
          await _pumpUntil(tester, () => videoPlatform.playing[2] == true);
          expect(videoPlatform.seekPositions, const [
            Duration(seconds: 85),
            Duration(seconds: 85),
          ]);
          expect(
            videoPlatform.dataSources.last.uri,
            'https://c.example.com/1.mp4',
          );
          if (outcome == 'fallback') {
            videoPlatform.positions[2] = const Duration(seconds: 86);
          } else {
            videoPlatform.emitError(2);
            await _pumpUntil(tester, () => videoPlatform.playing[3] == true);
            expect(
              videoPlatform.dataSources.last.uri,
              'https://d.example.com/1.mp4',
            );
            expect(
              videoPlatform.seekPositions.last,
              const Duration(seconds: 85),
            );
            if (outcome == 'third attempt') {
              videoPlatform.positions[3] = const Duration(seconds: 86);
            } else {
              videoPlatform.emitError(3);
              await _pumpUntil(tester, () => videoPlatform.playing[4] == true);
              expect(
                videoPlatform.dataSources.last.uri,
                'https://e.example.com/1.mp4',
              );
              videoPlatform.emitError(4);
            }
          }
        }
        await _pumpUntil(tester, () => find.text('停止').evaluate().isEmpty);
        final history =
            container.read(historyRepositoryProvider) as _FakeHistoryRepository;
        if (outcome == 'fourth source') {
          expect(history.records.single.video.sourceId, 'e');
          repository.searchGates['b']!.complete();
          repository.searchGates['d']!.complete();
          await tester.pump();
          expect(repository.resolvedSources, ['e']);
        } else if (outcome == 'fallback') {
          expect(history.records.single.video.sourceId, 'c');
        } else if (outcome == 'third attempt') {
          expect(history.records.single.video.sourceId, 'd');
          expect(videoPlatform.dataSources, hasLength(4));
        } else {
          expect(find.text('重新获取并重试'), findsOneWidget);
          expect(history.records, isEmpty);
        }
        if (outcome == 'exhausted') {
          expect(repository.searches, ['b', 'c', 'd', 'e']);
          expect(videoPlatform.dataSources, hasLength(5));
          expect(find.textContaining('已尝试 4 个来源'), findsOneWidget);
        }
        if (outcome == 'deadline') {
          expect(videoPlatform.dataSources, hasLength(3));
        }
        await _unmountPlayerPage(tester);
      },
    );
  }

  for (final outcome in [
    'success',
    'stop',
    'offline',
    'disconnected',
    'timeout',
    'short',
    'bad seek',
    'paused',
    'wrong season',
    'missing',
    'background',
    'episode',
  ]) {
    testWidgets(
      'auto recovery $outcome protects progress and source identity',
      (tester) async {
        final original = _playableSeries('https://old.example.com');
        final backup = _playableSeries('https://backup.example.com');
        final target = Video(
          id: 'new',
          title: outcome == 'wrong season' ? '测试剧集 第二季' : backup.title,
          sourceId: 'backup',
          episodes: outcome == 'missing'
              ? backup.episodes.take(2).toList()
              : backup.episodes,
          playbackLines: backup.playbackLines,
        );
        final repository = _SwitchRepository(target);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 800);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final container = await _pumpPlayerPage(
          tester,
          video: original,
          episode: original.episodes.last,
          resumePosition: const Duration(seconds: 90),
          repository: repository,
          registry: VodSourceRegistry([_testSource, _backupSource], const {}),
        );
        await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
        final history =
            container.read(historyRepositoryProvider) as _FakeHistoryRepository;
        final health = container.read(sourceHealthServiceProvider);
        if (outcome == 'offline') health.updateNetwork('none', offline: true);
        if (outcome == 'short') {
          videoPlatform.videoDuration = const Duration(seconds: 40);
        }
        if (outcome == 'bad seek') {
          videoPlatform.seekLanding = (_) => Duration.zero;
        }
        if (outcome == 'paused') {
          await tester.tap(find.byTooltip('暂停').hitTestable());
          await tester.pump();
        }
        videoPlatform.emitError(0);
        final suppressed = outcome == 'offline' || outcome == 'paused';
        if (suppressed ||
            [
              'short',
              'bad seek',
              'wrong season',
              'missing',
            ].contains(outcome)) {
          await _pumpUntil(
            tester,
            () => find.text('切换来源').evaluate().isNotEmpty,
          );
          expect(repository.searches, suppressed ? <String>[] : ['backup']);
          expect(videoPlatform.playing[1], isNot(true));
        } else {
          await _pumpUntil(tester, () => videoPlatform.playing[1] == true);
          expect(find.text('停止'), findsOneWidget);
          expect(find.text('手动选源'), findsOneWidget);
          expect(find.text('切换来源'), findsNothing);
          expect(videoPlatform.seekPositions.last, const Duration(seconds: 85));
          expect(
            history.records.any((r) => r.video.sourceId == 'backup'),
            isFalse,
          );
          switch (outcome) {
            case 'success':
              videoPlatform.positions[1] = const Duration(seconds: 86);
              await _pumpUntil(
                tester,
                () => find.text('停止').evaluate().isEmpty,
              );
              expect(history.records.last.video.sourceId, 'backup');
              expect(history.records.last.episodeName, '第3集');
              await _advancePlayback(
                tester,
                videoPlatform,
                playerId: 1,
                seconds: 6,
              );
              expect(
                (await SharedPreferences.getInstance()).getString(
                  RecentPlaybackSource.key,
                ),
                isNull,
              );
              videoPlatform.emitError(1);
              await _pumpUntil(
                tester,
                () => find.text('切换来源').evaluate().isNotEmpty,
              );
              expect(repository.searches, ['backup']);
            case 'stop':
              await tester.tap(find.text('停止'));
            case 'disconnected':
              health.updateNetwork('none', offline: true);
            case 'timeout':
              await tester.pump(const Duration(seconds: 9));
            case 'background':
              WidgetsBinding.instance.handleAppLifecycleStateChanged(
                AppLifecycleState.paused,
              );
              await tester.pump();
              WidgetsBinding.instance.handleAppLifecycleStateChanged(
                AppLifecycleState.resumed,
              );
            case 'episode':
              await tester.tap(find.widgetWithText(ChoiceChip, '第2集'));
              await _pumpUntil(tester, () => videoPlatform.playing[2] == true);
              expect(
                videoPlatform.dataSources.last.uri,
                'https://old.example.com/2.mp4',
              );
          }
        }
        await tester.pump();
        if (outcome != 'success') {
          expect(
            history.records.any((r) => r.video.sourceId == 'backup'),
            isFalse,
          );
          expect(
            tester
                .widget<PlayerInfoPanel>(find.byType(PlayerInfoPanel))
                .video
                .sourceId,
            original.sourceId,
          );
          if (outcome != 'episode') expect(find.text('切换来源'), findsOneWidget);
          if (outcome == 'timeout') {
            expect(history.records.last.positionMs, 90000);
            await tester.ensureVisible(find.text('查看原因'));
            await tester.tap(find.text('查看原因'));
            await tester.pumpAndSettle();
            expect(find.textContaining('播放已中断'), findsOneWidget);
            await tester.tap(
              find.descendant(
                of: find.byType(AlertDialog),
                matching: find.text('关闭'),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.byType(AlertDialog), findsNothing);
          }
          if (outcome == 'stop') {
            await tester.tap(find.widgetWithText(ChoiceChip, '第2集'));
            await _pumpUntil(tester, () => videoPlatform.playing[2] == true);
            videoPlatform.emitError(2);
            await _pumpUntil(tester, () => videoPlatform.playing[3] == true);
            expect(
              videoPlatform.dataSources.last.uri,
              'https://backup.example.com/2.mp4',
            );
            expect(videoPlatform.positions[3], Duration.zero);
          }
        }
        expect(tester.takeException(), isNull);
        await _unmountPlayerPage(tester);
      },
    );
  }

  for (final outcome in [
    'success',
    'missing',
    'failure',
    'cancel',
    'timeout',
    'background',
  ]) {
    testWidgets(
      'failure source switching $outcome preserves identity and current episode',
      (tester) async {
        final old = _playableSeries('https://old.example.com');
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final backup = _playableSeries(
          'https://backup.example.com',
          count: outcome == 'missing' ? 1 : 3,
        );
        final target = Video(
          id: 'new',
          title: backup.title,
          sourceId: 'backup',
          sourceVideoId: 'new',
          episodes: backup.episodes,
          playbackLines: backup.playbackLines,
        );
        final repository = _SwitchRepository(target)
          ..searchGate = Completer<void>();
        final container = await _pumpPlayerPage(
          tester,
          video: old,
          episode: old.episodes[2],
          resumePosition: const Duration(seconds: 90),
          repository: repository,
          registry: VodSourceRegistry([_testSource, _backupSource], const {}),
        );
        await _pumpUntil(
          tester,
          () =>
              find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        );
        videoPlatform.emitError(0);
        await _pumpUntil(tester, () => find.text('手动选源').evaluate().isNotEmpty);
        await container.read(skipPolicyProvider(target.globalId).future);
        await container
            .read(skipPolicyProvider(target.globalId).notifier)
            .setIntroSeconds(12);
        await tester.tap(find.text('手动选源'));
        repository.searchGate!.complete();
        await tester.pumpAndSettle();
        if (outcome == 'failure') {
          videoPlatform.initializationPlan = [_InitializationResult.failure];
        }
        await tester.tap(find.text('备用源'));
        if (outcome == 'missing' || outcome == 'failure') {
          await _pumpUntil(
            tester,
            () => find
                .textContaining(outcome == 'missing' ? '缺少当前集' : '目标来源播放失败')
                .evaluate()
                .isNotEmpty,
          );
          expect(find.byType(DetailMoreSourcesSheet), findsOneWidget);
          expect(
            tester
                .widget<PlayerInfoPanel>(find.byType(PlayerInfoPanel))
                .video
                .sourceId,
            old.sourceId,
          );
          expect(
            (container.read(historyRepositoryProvider)
                    as _FakeHistoryRepository)
                .records
                .where((r) => r.video.sourceId == 'backup'),
            isEmpty,
          );
          await tester.tap(find.byTooltip('关闭来源列表'));
          await tester.pumpAndSettle();
        } else {
          await _pumpUntil(
            tester,
            () =>
                videoPlatform.dataSources.length == 2 &&
                videoPlatform.playing[1] == true,
          );
          expect(
            (container.read(historyRepositoryProvider)
                    as _FakeHistoryRepository)
                .records
                .where((r) => r.video.sourceId == 'backup'),
            isEmpty,
          );
          if (outcome == 'background') {
            WidgetsBinding.instance.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
            await tester.pump();
            WidgetsBinding.instance.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
            await tester.pump();
            await tester.tap(find.byTooltip('关闭来源列表'));
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<PlayerInfoPanel>(find.byType(PlayerInfoPanel))
                  .video
                  .sourceId,
              old.sourceId,
            );
          } else if (outcome == 'timeout') {
            await tester.pump(const Duration(seconds: 9));
            await tester.pump();
            expect(find.textContaining('起播超时'), findsOneWidget);
            expect(
              container
                  .read(sourceHealthServiceProvider)
                  .stateFor(_backupSource, SourceCapability.playback)
                  .lastResult
                  ?.outcome,
              SourceHealthOutcome.failure,
            );
            expect(
              tester
                  .widget<PlayerInfoPanel>(find.byType(PlayerInfoPanel))
                  .video
                  .sourceId,
              old.sourceId,
            );
            expect(
              (container.read(historyRepositoryProvider)
                      as _FakeHistoryRepository)
                  .records
                  .where((r) => r.video.sourceId == 'backup'),
              isEmpty,
            );
            await tester.tap(find.byTooltip('关闭来源列表'));
            await tester.pumpAndSettle();
          } else if (outcome == 'cancel') {
            await tester.tap(find.byTooltip('关闭来源列表'));
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<PlayerInfoPanel>(find.byType(PlayerInfoPanel))
                  .video
                  .sourceId,
              old.sourceId,
            );
          } else {
            await tester.pump(const Duration(milliseconds: 100));
            videoPlatform.positions[1] = const Duration(seconds: 86);
            await _pumpUntil(
              tester,
              () => find.byType(DetailMoreSourcesSheet).evaluate().isEmpty,
            );
            final panel = tester.widget<PlayerInfoPanel>(
              find.byType(PlayerInfoPanel),
            );
            expect(panel.video.sourceId, 'backup');
            expect(panel.current.name, '第3集');
            expect(find.textContaining('12秒'), findsWidgets);
            expect(
              videoPlatform.seekPositions,
              contains(const Duration(seconds: 85)),
            );
            expect(
              (container.read(historyRepositoryProvider)
                      as _FakeHistoryRepository)
                  .records
                  .last
                  .video
                  .sourceId,
              'backup',
            );
            final prefs = await SharedPreferences.getInstance();
            expect(prefs.getString(RecentPlaybackSource.key), isNull);
            await _advancePlayback(
              tester,
              videoPlatform,
              playerId: 1,
              seconds: 6,
            );
            expect(prefs.getString(RecentPlaybackSource.key), 'backup');
            await tester.tap(find.widgetWithText(ChoiceChip, '第2集'));
            await _pumpUntil(
              tester,
              () => find
                  .byKey(const ValueKey('fake-video-2'))
                  .evaluate()
                  .isNotEmpty,
            );
            expect(
              videoPlatform.dataSources.last.uri,
              'https://backup.example.com/2.mp4',
            );
            videoPlatform.emitError(2);
            await _pumpUntil(
              tester,
              () => find.text('重新获取并重试').evaluate().isNotEmpty,
            );
            await tester.tap(find.text('重新获取并重试'));
            await _pumpUntil(
              tester,
              () => repository.refreshRequests.contains(true),
            );
            expect(repository.resolvedSources.last, 'backup');
          }
        }
        if (outcome != 'success') {
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getString(RecentPlaybackSource.key), isNull);
        }
        expect(tester.takeException(), isNull);
        await _unmountPlayerPage(tester);
      },
    );
  }

  testWidgets(
    'failed next episode starts a replacement source without the prior episode position',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final old = _playableSeries('https://old.example.com');
      final backup = _playableSeries('https://backup.example.com');
      final target = Video(
        id: 'new',
        title: backup.title,
        sourceId: 'backup',
        episodes: backup.episodes,
        playbackLines: backup.playbackLines,
      );
      await _pumpPlayerPage(
        tester,
        video: old,
        resumePosition: const Duration(seconds: 90),
        repository: _SwitchRepository(target),
        registry: VodSourceRegistry([_testSource, _backupSource], const {}),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      );
      videoPlatform.initializationPlan = [_InitializationResult.failure];
      await tester.tap(find.widgetWithText(ChoiceChip, '第2集'));
      await _pumpUntil(tester, () => videoPlatform.playing[2] == true);
      await tester.pump(const Duration(milliseconds: 100));
      videoPlatform.positions[2] = const Duration(seconds: 86);
      await _pumpUntil(tester, () => find.text('停止').evaluate().isEmpty);
      expect(
        tester
            .widget<PlayerInfoPanel>(find.byType(PlayerInfoPanel))
            .current
            .name,
        '第2集',
      );
      expect(
        videoPlatform.seekPositions,
        isNot(contains(const Duration(seconds: 85))),
      );
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('offline failure does not expose an online source switch', (
    tester,
  ) async {
    videoPlatform.initializationPlan = [_InitializationResult.failure];
    const video = Video(
      id: 'legacy-offline',
      title: '离线视频',
      episodes: [
        Episode(id: '1', name: '第1集', url: 'https://offline.example.com/1.mp4'),
      ],
    );
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      offlineOnly: true,
    );
    await _pumpUntil(tester, () => find.text('重新获取并重试').evaluate().isNotEmpty);
    expect(find.text('切换来源'), findsNothing);
    await _unmountPlayerPage(tester);
  });

  testWidgets('landscape loading and error states keep a visible back button', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(844, 390);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    videoPlatform.initializationPlan = [_InitializationResult.pending];
    final video = _playableVideo('https://old.example.com/1.mp4');

    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    expect(find.byKey(const ValueKey('player-state-back')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final loadingBack = tester.widget<IconButton>(
      find.byKey(const ValueKey('player-state-back')),
    );
    expect(
      loadingBack.style?.foregroundColor?.resolve(const <WidgetState>{}),
      Colors.white,
    );

    videoPlatform.emitInitialized(videoPlatform.lastPlayerId);
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'pending controller did not initialize',
    );
    videoPlatform.emitError(videoPlatform.lastPlayerId);
    await _pumpUntil(
      tester,
      () => find.text('重新获取并重试').evaluate().isNotEmpty,
      reason: 'error state was not shown',
    );
    expect(find.byKey(const ValueKey('player-state-back')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmountPlayerPage(tester);
  });

  testWidgets('PlayerPage pauses and resumes with the app lifecycle', (
    tester,
  ) async {
    final video = _playableVideo('https://old.example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
    );
    final playerId = videoPlatform.lastPlayerId;
    expect(videoPlatform.playing[playerId], isTrue);

    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    await tester.pump();
    expect(videoPlatform.playing[playerId], isFalse);

    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await tester.pump();
    await tester.pump();
    expect(videoPlatform.playing[playerId], isTrue);
    expect(videoPlatform.calls, contains('pause:$playerId'));
    expect(
      videoPlatform.calls.lastWhere((call) => call.startsWith('play:')),
      'play:$playerId',
    );

    await _unmountPlayerPage(tester);
  });

  testWidgets('buffering keeps the screen awake until playback is paused', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    final video = _playableVideo('https://old.example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not finish initialization',
    );
    expect(videoPlatform.playing[videoPlatform.lastPlayerId], isTrue);
    await tester.pump(const Duration(seconds: 11));
    expect(wakelockPlatform.isEnabled, isTrue);

    final playerId = videoPlatform.lastPlayerId;
    videoPlatform.emitBuffering(playerId, buffering: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));
    expect(videoPlatform.playing[playerId], isFalse);
    expect(wakelockPlatform.isEnabled, isTrue);

    videoPlatform.emitBuffering(playerId, buffering: false);
    await tester.pump();
    expect(wakelockPlatform.isEnabled, isTrue);

    await tester.tapAt(tester.getCenter(find.byType(PlayerGestureLayer)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('暂停').hitTestable());
    await _pumpUntil(tester, () => !wakelockPlatform.isEnabled);
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'landscape player hides episode navigation for a single episode',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(844, 390);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );

      expect(find.byKey(const ValueKey('player-episode-menu')), findsNothing);
      expect(
        find.byKey(const ValueKey('player-previous-episode')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('player-next-episode')), findsNothing);
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets(
    'landscape player can pick another episode and step with next/previous',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(844, 390);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      videoPlatform.initializationPlan = [
        _InitializationResult.success,
        _InitializationResult.success,
        _InitializationResult.success,
        _InitializationResult.success,
      ];
      final video = _playableSeries('https://old.example.com');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );

      expect(find.byKey(const ValueKey('player-episode-menu')), findsOneWidget);
      final previous = tester.widget<IconButton>(
        find.byKey(const ValueKey('player-previous-episode')),
      );
      expect(previous.onPressed, isNull);

      await tester.tap(find.byKey(const ValueKey('player-next-episode')));
      await _pumpUntil(
        tester,
        () => videoPlatform.dataSources.length == 2,
        reason: 'next episode did not start',
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-1')).evaluate().isNotEmpty,
        reason: 'next episode controller did not initialize',
      );
      expect(
        videoPlatform.dataSources.last.uri,
        'https://old.example.com/2.mp4',
      );

      await tester.tap(find.byKey(const ValueKey('player-episode-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('第3集'));
      await _pumpUntil(
        tester,
        () => videoPlatform.dataSources.length == 3,
        reason: 'episode menu did not start the selected episode',
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-2')).evaluate().isNotEmpty,
        reason: 'selected episode controller did not initialize',
      );
      expect(
        videoPlatform.dataSources.last.uri,
        'https://old.example.com/3.mp4',
      );

      final next = tester.widget<IconButton>(
        find.byKey(const ValueKey('player-next-episode')),
      );
      expect(next.onPressed, isNull);

      await tester.tap(find.byKey(const ValueKey('player-previous-episode')));
      await _pumpUntil(
        tester,
        () => videoPlatform.dataSources.length == 4,
        reason: 'previous episode did not start',
      );
      expect(
        videoPlatform.dataSources.last.uri,
        'https://old.example.com/2.mp4',
      );
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('switching episodes restores that episode saved position', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(844, 390);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    videoPlatform.initializationPlan = [
      _InitializationResult.success,
      _InitializationResult.success,
    ];
    final video = _playableSeries('https://old.example.com');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      episodeResumePositions: const {'episode:2': Duration(minutes: 2)},
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
    );

    await tester.tap(find.byKey(const ValueKey('player-next-episode')));
    await _pumpUntil(tester, () => videoPlatform.dataSources.length == 2);
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-1')).evaluate().isNotEmpty,
    );

    expect(videoPlatform.seekPositions, contains(const Duration(minutes: 2)));
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'portrait player keeps the episode panel and hides overlay episode nav',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = _playableSeries('https://old.example.com');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );

      expect(find.byKey(const ValueKey('player-episode-menu')), findsNothing);
      expect(
        find.byKey(const ValueKey('player-previous-episode')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('player-next-episode')), findsNothing);
      expect(find.widgetWithText(ChoiceChip, '第1集'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '第2集'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '第3集'), findsOneWidget);
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets(
    'completed playback exposes replay and seeks to zero before play',
    (tester) async {
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      );
      final playerId = videoPlatform.lastPlayerId;

      videoPlatform.emitCompleted(playerId);
      await tester.pump();
      await tester.pump();
      final replayButton = tester
          .widgetList<IconButton>(find.byType(IconButton))
          .singleWhere(
            (button) => button.tooltip == '重新播放' && button.style != null,
          );
      expect(replayButton.tooltip, '重新播放');

      videoPlatform.calls.clear();
      videoPlatform.seekPositions.clear();
      await tester.tap(find.byWidget(replayButton));
      await tester.pump();
      await tester.pump();

      expect(videoPlatform.seekPositions, contains(Duration.zero));
      expect(videoPlatform.calls, contains('play:$playerId'));
      expect(videoPlatform.playing[playerId], isTrue);
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('completed playback auto-starts the next episode', (
    tester,
  ) async {
    videoPlatform.initializationPlan = [
      _InitializationResult.success,
      _InitializationResult.success,
    ];
    final video = _playableSeries('https://old.example.com');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not finish initialization',
    );

    videoPlatform.emitCompleted(videoPlatform.lastPlayerId);
    await _pumpUntil(
      tester,
      () => videoPlatform.dataSources.length == 2,
      reason: 'completed episode did not auto-start the next episode',
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-1')).evaluate().isNotEmpty,
      reason: 'next episode controller did not initialize',
    );
    expect(videoPlatform.dataSources.last.uri, 'https://old.example.com/2.mp4');
    expect(videoPlatform.playing[videoPlatform.lastPlayerId], isTrue);
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'pause has no center feedback and only the controls bar resumes playback',
    (tester) async {
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(tester, () => videoPlatform.playing[0] == true);

      await tester.tap(find.byTooltip('暂停'));
      await _pumpUntil(tester, () => videoPlatform.playing[0] == false);
      await tester.pump();

      expect(find.byKey(const ValueKey('player-pause-feedback')), findsNothing);
      expect(
        find.byKey(const ValueKey('player-center-play-button')),
        findsNothing,
      );

      await tester.pump(const Duration(milliseconds: 3100));
      expect(_controlsBarOpacity(tester), 0);

      await tester.tapAt(tester.getCenter(find.byType(PlayerGestureLayer)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(videoPlatform.playing[0], isFalse);
      expect(_controlsBarOpacity(tester), 1);

      await tester.tap(find.byTooltip('播放'));
      await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('last episode still exposes replay when playback completes', (
    tester,
  ) async {
    final video = _playableSeries('https://old.example.com');
    await _pumpPlayerPage(
      tester,
      video: video,
      episode: video.episodes.last,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not finish initialization',
    );
    final playerId = videoPlatform.lastPlayerId;

    videoPlatform.emitCompleted(playerId);
    await tester.pump();
    await tester.pump();

    expect(videoPlatform.dataSources, hasLength(1));
    final replayButton = tester
        .widgetList<IconButton>(find.byType(IconButton))
        .singleWhere(
          (button) => button.tooltip == '重新播放' && button.style != null,
        );
    expect(replayButton.tooltip, '重新播放');
    await _unmountPlayerPage(tester);
  });

  for (final isLastEpisode in [false, true]) {
    testWidgets(
      '${isLastEpisode ? 'last episode' : 'single episode'} completion hides controls and replay after inactivity',
      (tester) async {
        final video = isLastEpisode
            ? _playableSeries('https://old.example.com')
            : _playableVideo('https://old.example.com/1.mp4');
        await _pumpPlayerPage(
          tester,
          video: video,
          episode: video.episodes.last,
          repository: _FakeVideoRepository(video),
        );
        await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
        await tester.pump(const Duration(seconds: 4));
        expect(_controlsBarOpacity(tester), 0);

        videoPlatform.emitCompleted(0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        final replay = find.byKey(
          const ValueKey('player-center-replay-button'),
        );
        expect(_controlsBarOpacity(tester), 1);
        expect(replay.hitTestable(), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 3100));
        expect(_controlsBarOpacity(tester), 0);
        expect(replay.hitTestable(), findsNothing);

        final bounds = tester.getRect(find.byType(PlayerGestureLayer));
        await tester.tapAt(
          Offset(bounds.left + bounds.width * 0.75, bounds.center.dy),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(_controlsBarOpacity(tester), 1);
        expect(replay.hitTestable(), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.byKey(const ValueKey('player-position-label')));
        await tester.pump(const Duration(seconds: 2));
        expect(_controlsBarOpacity(tester), 1);
        await tester.pump(const Duration(milliseconds: 1100));
        expect(_controlsBarOpacity(tester), 0);
        expect(replay.hitTestable(), findsNothing);
        expect(videoPlatform.playing[0], isFalse);
        await _unmountPlayerPage(tester);
      },
    );
  }

  for (final completed in [false, true]) {
    testWidgets(
      'top bar interaction renews controls timeout ${completed ? 'after completion' : 'during playback'}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(844, 390);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final video = _playableVideo('https://old.example.com/1.mp4');
        await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
        );
        await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
        if (completed) {
          videoPlatform.emitCompleted(0);
          await tester.pump();
          await tester.pump();
        }
        await tester.pump(const Duration(seconds: 2));
        final scrim = tester.getRect(
          find.byKey(const ValueKey('player-top-scrim')),
        );
        await tester.tapAt(Offset(scrim.right - 8, scrim.top + 8));
        await tester.pump(const Duration(seconds: 2));
        expect(_controlsBarOpacity(tester), 1);
        await tester.pump(const Duration(milliseconds: 1100));
        expect(_controlsBarOpacity(tester), 0);
        expect(videoPlatform.playing[0], !completed);
        await _unmountPlayerPage(tester);
      },
    );
  }

  for (final fullscreen in [false, true]) {
    testWidgets(
      'left edge toggles controls in ${fullscreen ? 'fullscreen' : 'windowed playback'}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final video = _playableVideo('https://old.example.com/1.mp4');
        await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
        );
        await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
        if (fullscreen) {
          await tester.tap(find.byTooltip('进入全屏'));
          await tester.pump();
          tester.view.physicalSize = const Size(844, 390);
          await tester.pump();
        }
        final bounds = tester.getRect(find.byType(PlayerGestureLayer));
        final videoBounds = tester.getRect(find.byType(VideoPlayer));
        final edge = Offset(
          videoBounds.left + 8,
          fullscreen ? bounds.center.dy : bounds.top + 24,
        );
        expect(_controlsBarOpacity(tester), 1);
        await tester.tapAt(edge);
        await tester.pump(const Duration(milliseconds: 400));
        expect(_controlsBarOpacity(tester), 0);
        await tester.tapAt(edge);
        await tester.pump(const Duration(milliseconds: 400));
        expect(_controlsBarOpacity(tester), 1);
        expect(videoPlatform.playing[0], isTrue);
        await _unmountPlayerPage(tester);
      },
    );
  }

  testWidgets('TV keeps completed controls visible for remote interaction', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final video = _playableVideo('https://old.example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      isTv: true,
    );
    await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
    videoPlatform.emitCompleted(0);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(_controlsBarOpacity(tester), 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(_controlsBarOpacity(tester), 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(seconds: 4));
    expect(_controlsBarOpacity(tester), 1);
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'device status updates preserve the player and controls deadline',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(844, 390);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final clock = StreamController<DateTime>.broadcast();
      final battery = StreamController<DeviceBatteryStatus?>.broadcast();
      final network = StreamController<List<ConnectivityResult>>.broadcast();
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        deviceClock: clock.stream,
        deviceBattery: battery.stream,
        deviceNetwork: network.stream,
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(seconds: 2));
      final title = tester.widget(
        find.byKey(const ValueKey('player-top-title-row')),
      );
      clock.add(DateTime(2026, 10, 6, 21, 37));
      battery.add(const DeviceBatteryStatus(level: 19, charging: false));
      network.add([ConnectivityResult.mobile]);
      await tester.pump();
      await tester.pump();
      expect(find.text('21:37'), findsOneWidget);
      expect(find.text('19'), findsOneWidget);
      expect(find.text('蜂窝'), findsOneWidget);
      expect(
        tester.widget(find.byKey(const ValueKey('player-top-title-row'))),
        same(title),
      );
      await tester.pump(const Duration(milliseconds: 1200));
      expect(_controlsBarOpacity(tester), 0);
      expect(videoPlatform.dataSources, hasLength(1));
      expect(videoPlatform.playing[0], isTrue);
      await _unmountPlayerPage(tester);
      unawaited(clock.close());
      unawaited(battery.close());
      unawaited(network.close());
      await tester.pump();
    },
  );

  testWidgets('top bar uses screen safe area once around letterboxed video', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(844, 390);
    tester.view.padding = const FakeViewPadding(left: 59, right: 34);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    final video = _playableVideo('https://old.example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      deviceNetwork: Stream.value([ConnectivityResult.wifi]),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
    );
    final bar = tester.getRect(find.byKey(const ValueKey('player-top-scrim')));
    final back = tester.getRect(find.byKey(const ValueKey('fullscreen-back')));
    final status = tester.getRect(
      find.byKey(const ValueKey('player-device-status')),
    );
    final picture = tester.getRect(find.byType(VideoPlayer));
    expect(picture.left, greaterThan(59));
    expect(bar.left, 0);
    expect(bar.right, 844);
    expect(back.left, 59 + 8);
    expect(status.right, 844 - 34 - 8);
    expect(find.text('Wi-Fi'), findsNothing);
    await tester.tapAt(const Offset(20, 195));
    await tester.pump(const Duration(milliseconds: 250));
    expect(_controlsBarOpacity(tester), 0);
    await tester.tapAt(const Offset(20, 195));
    await tester.pump(const Duration(milliseconds: 250));
    expect(_controlsBarOpacity(tester), 1);
    await _unmountPlayerPage(tester);
  });

  testWidgets('popping the player returns the episode that was playing', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    videoPlatform.initializationPlan = [
      _InitializationResult.success,
      _InitializationResult.success,
    ];
    final video = _playableSeries('https://old.example.com');
    PlayerExitResult? popped;
    final container = ProviderContainer(
      overrides: [
        videoRepositoryProvider.overrideWithValue(_FakeVideoRepository(video)),
        historyRepositoryProvider.overrideWithValue(_FakeHistoryRepository()),
        vodSourceRegistryProvider.overrideWith(
          (ref) async => VodSourceRegistry([_testSource], const {}),
        ),
        downloadTasksProvider.overrideWith(
          (ref) => Stream.value(const <DownloadTask>[]),
        ),
        prefetchAheadProvider.overrideWithValue(Duration.zero),
      ],
    );
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  popped = await Navigator.of(context).push<PlayerExitResult>(
                    MaterialPageRoute(
                      builder: (_) => PlayerPage(
                        video: video,
                        episode: video.episodes.first,
                      ),
                    ),
                  );
                },
                child: const Text('open-player'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open-player'));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not finish initialization',
    );
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.widgetWithText(ChoiceChip, '第3集'));
    await _pumpUntil(
      tester,
      () => videoPlatform.dataSources.length == 2,
      reason: 'player did not switch to the third episode',
    );
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    await tester.pump();

    expect(popped?.episode.name, '第3集');
    expect(popped?.episode.identity, 'episode:3');
    expect(find.text('open-player'), findsOneWidget);
  });

  testWidgets('system back returns the current episode', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final video = _playableSeries('https://old.example.com');
    PlayerExitResult? popped;
    final container = ProviderContainer(
      overrides: [
        videoRepositoryProvider.overrideWithValue(_FakeVideoRepository(video)),
        historyRepositoryProvider.overrideWithValue(_FakeHistoryRepository()),
        vodSourceRegistryProvider.overrideWith(
          (ref) async => VodSourceRegistry([_testSource], const {}),
        ),
        downloadTasksProvider.overrideWith(
          (ref) => Stream.value(const <DownloadTask>[]),
        ),
        prefetchAheadProvider.overrideWithValue(Duration.zero),
      ],
    );
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  popped = await Navigator.of(context).push<PlayerExitResult>(
                    MaterialPageRoute(
                      builder: (_) =>
                          PlayerPage(video: video, episode: video.episodes[1]),
                    ),
                  );
                },
                child: const Text('open-player'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open-player'));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not finish initialization',
    );
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump();

    expect(popped?.episode.name, '第2集');
    expect(find.text('open-player'), findsOneWidget);
  });

  testWidgets(
    'portrait video fullscreen stays portrait and hides the info panel',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      videoPlatform.videoSize = const Size(90, 160);
      final orientations = _capturePreferredOrientations(tester);
      final video = _playableSeries('https://old.example.com');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );
      expect(find.byType(PlayerInfoPanel), findsOneWidget);

      await tester.tap(find.byTooltip('进入全屏'));
      await tester.pump();
      await tester.pump();

      expect(orientations, isNotEmpty);
      expect(orientations.last, ['DeviceOrientation.portraitUp']);
      expect(find.byType(PlayerInfoPanel), findsNothing);
      expect(find.byKey(const ValueKey('fullscreen-back')), findsOneWidget);
      expect(find.byKey(const ValueKey('player-episode-menu')), findsOneWidget);
      expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);
      expect(find.byTooltip('铺满'), findsNothing);
      expect(find.byTooltip('适应'), findsNothing);
      final time = tester.getRect(
        find.byKey(const ValueKey('player-position-label')),
      );
      final scrubber = tester.getRect(find.byType(PlaybackScrubber));
      expect(time.bottom, lessThanOrEqualTo(scrubber.top + 1));
      expect(time.left, lessThan(scrubber.left + 8));
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('landscape video fullscreen still locks landscape', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    videoPlatform.videoSize = const Size(160, 90);
    final orientations = _capturePreferredOrientations(tester);
    final video = _playableVideo('https://old.example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not finish initialization',
    );

    await tester.tap(find.byTooltip('进入全屏'));
    await tester.pump();
    await tester.pump();

    expect(orientations, isNotEmpty);
    expect(orientations.last, [
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);
    expect(find.byType(PlayerInfoPanel), findsNothing);
    await _unmountPlayerPage(tester);
  });

  testWidgets('landscape inset reversal preserves lock and playback session', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(844, 390);
    tester.view.padding = const FakeViewPadding(left: 59);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    final video = _playableVideo('https://example.com/1.mp4');
    final repository = _FakeVideoRepository(video);
    await _pumpPlayerPage(tester, video: video, repository: repository);
    await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
    final current = tester
        .widget<VideoPlayer>(find.byType(VideoPlayer))
        .controller;
    await tester.tap(find.byKey(const ValueKey('player-screen-lock-button')));
    await tester.pump();
    final callsBefore = List<String>.of(videoPlatform.calls);
    final resolutionsBefore = repository.resolveCalls;
    tester.view.padding = const FakeViewPadding(right: 59);
    await tester.pump();
    await tester.pump();
    expect(find.byTooltip('解除锁定'), findsOneWidget);
    expect(find.byType(PlayerLockedGestureLayer), findsOneWidget);
    expect(
      tester.widget<VideoPlayer>(find.byType(VideoPlayer)).controller,
      same(current),
    );
    expect(videoPlatform.calls, callsBefore);
    expect(videoPlatform.dataSources, hasLength(1));
    expect(videoPlatform.seekPositions, isEmpty);
    expect(repository.resolveCalls, resolutionsBefore);
    expect(tester.takeException(), isNull);
    await _unmountPlayerPage(tester);
  });

  for (final drag in ['seek', 'brightness']) {
    testWidgets('landscape metrics change cancels active $drag drag', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(844, 390);
      tester.view.padding = const FakeViewPadding(left: 59);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetPadding);
      final video = _playableVideo('https://example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
      final bounds = tester.getRect(find.byType(PlayerGestureLayer));
      final finger = await tester.startGesture(
        Offset(bounds.left + 100, bounds.center.dy),
      );
      await finger.moveBy(
        drag == 'seek' ? const Offset(100, 0) : const Offset(0, -50),
      );
      await tester.pump();
      final indicator = tester.widget<PlayerGestureIndicator>(
        find.byType(PlayerGestureIndicator).first,
      );
      if (drag == 'seek') {
        expect(indicator.screenSeeking.value, isTrue);
      } else {
        expect(indicator.verticalDrag.value, isNotNull);
      }
      tester.view.padding = const FakeViewPadding(right: 59);
      await tester.pump();
      await tester.pump();
      expect(indicator.screenSeeking.value, isFalse);
      expect(indicator.verticalDrag.value, isNull);
      expect(videoPlatform.seekPositions, isEmpty);
      await finger.up();
      await tester.pump();
      await tester.pump();
      expect(videoPlatform.seekPositions, isEmpty);
      expect(videoPlatform.playing[0], isTrue);
      await tester.pump(const Duration(milliseconds: 300));
      await _unmountPlayerPage(tester);
    });
  }

  testWidgets('phone landscape fullscreen hides the fill-screen button', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    videoPlatform.videoSize = const Size(160, 90);
    final video = _playableVideo('https://old.example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not finish initialization',
    );

    await tester.tap(find.byTooltip('进入全屏'));
    await tester.pump();
    // 模拟系统转到横屏：宽度 ≥ 430 时 compactControls 关闭，原先会露出「铺满」。
    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();

    expect(find.byTooltip('铺满'), findsNothing);
    expect(find.byTooltip('适应'), findsNothing);
    expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'online playback reports progress separately from search health',
    (tester) async {
      final video = _playableVideo('https://old.example.com/1.mp4');
      final container = await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      );
      final health = container.read(sourceHealthServiceProvider);
      await health.ready;
      for (var tick = 1; tick <= 12; tick++) {
        videoPlatform.positions[videoPlatform.lastPlayerId] = Duration(
          milliseconds: 500 * tick,
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
      }
      expect(
        health
            .stateFor(_testSource, SourceCapability.playback)
            .lastResult
            ?.outcome,
        SourceHealthOutcome.success,
      );
      expect(
        health.stateFor(_testSource, SourceCapability.search).status,
        SourceHealthStatus.unknown,
      );
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets(
    'dragging from the main content into the outro permits watching it',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        skipPolicyStoreKey:
            '{"test-source:1":{"introSeconds":0,"outroSeconds":60}}',
      });
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      );
      videoPlatform.positions[videoPlatform.lastPlayerId] = const Duration(
        minutes: 5,
      );
      await tester.pump(const Duration(milliseconds: 600));
      final scrubber = tester.widget<PlaybackScrubber>(
        find.byType(PlaybackScrubber).first,
      );
      scrubber.onSeekStart(const Duration(minutes: 5));
      scrubber.onSeekUpdate(const Duration(minutes: 9, seconds: 10));
      scrubber.onSeekEnd(const Duration(minutes: 9, seconds: 10));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => !tester
            .widget<PlayerGestureIndicator>(
              find.byType(PlayerGestureIndicator).first,
            )
            .seekCommitting
            .value,
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.byKey(const ValueKey('player-outro-pending')), findsNothing);
      expect(videoPlatform.playing[videoPlatform.lastPlayerId], isTrue);
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets(
    'failed initialization records playback failure without affecting search',
    (tester) async {
      videoPlatform.initializationPlan = [_InitializationResult.failure];
      final video = _playableVideo('https://old.example.com/1.mp4');
      final container = await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.text('重新获取并重试').evaluate().isNotEmpty,
      );
      final health = container.read(sourceHealthServiceProvider);
      expect(
        health
            .stateFor(_testSource, SourceCapability.playback)
            .lastResult
            ?.outcome,
        SourceHealthOutcome.failure,
      );
      expect(
        health.stateFor(_testSource, SourceCapability.search).status,
        SourceHealthStatus.unknown,
      );
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('completion while backgrounded never starts the next episode', (
    tester,
  ) async {
    final video = _playableSeries('https://old.example.com');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    videoPlatform.emitCompleted(videoPlatform.lastPlayerId);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(videoPlatform.dataSources, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(videoPlatform.dataSources, hasLength(1));
    await _unmountPlayerPage(tester);
  });

  for (final initialization in [
    _InitializationResult.failure,
    _InitializationResult.pending,
  ]) {
    testWidgets(
      'setting undo remains visible during ${initialization.name} playback',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        videoPlatform.initializationPlan = [initialization];
        final video = _playableVideo('https://old.example.com/1.mp4');
        await _pumpPlayerPage(
          tester,
          video: video,
          repository: _FakeVideoRepository(video),
        );
        if (initialization == _InitializationResult.failure) {
          await _pumpUntil(
            tester,
            () => find.text('重新获取并重试').evaluate().isNotEmpty,
          );
        } else {
          await _pumpUntil(tester, () => videoPlatform.dataSources.isNotEmpty);
        }
        await tester.tap(find.byKey(const ValueKey('skip-intro-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('30 秒'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('player-skip-undo')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('player-skip-undo')));
        await tester.pump();
        expect((await SkipPolicyStore.load(video.globalId)).introSeconds, 0);
        await _unmountPlayerPage(tester);
        if (initialization == _InitializationResult.pending) {
          videoPlatform.emitInitialized(videoPlatform.lastPlayerId);
        }
        await tester.pump();
      },
    );
  }

  testWidgets('disabled autoplay ends without changing episodes', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'auto_play_next': false});
    final video = _playableSeries('https://old.example.com');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
    );
    videoPlatform.emitCompleted(videoPlatform.lastPlayerId);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(videoPlatform.dataSources, hasLength(1));
    expect(videoPlatform.playing[videoPlatform.lastPlayerId], isFalse);
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'mark current intro saves without seeking and exposes independent undo',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      );
      videoPlatform.positions[videoPlatform.lastPlayerId] = const Duration(
        seconds: 92,
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(const ValueKey('skip-intro-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标记当前位置'));
      await tester.pumpAndSettle();
      expect(find.text('设置片头结束'), findsOneWidget);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect((await SkipPolicyStore.load(video.globalId)).introSeconds, 92);
      expect(videoPlatform.seekPositions, isEmpty);
      expect(find.byKey(const ValueKey('player-skip-undo')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('player-skip-undo')));
      await tester.pumpAndSettle();
      expect((await SkipPolicyStore.load(video.globalId)).introSeconds, 0);
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('marking current outro saves without starting a countdown', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final video = _playableSeries('https://old.example.com');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
    );
    final id = videoPlatform.lastPlayerId;
    videoPlatform.positions[id] = const Duration(minutes: 9, seconds: 10);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byKey(const ValueKey('skip-outro-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('标记当前位置'));
    await tester.pumpAndSettle();
    expect(find.text('设置片尾开始'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect((await SkipPolicyStore.load(video.globalId)).outroSeconds, 50);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.byKey(const ValueKey('player-outro-pending')), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    expect(videoPlatform.dataSources, hasLength(1));
    expect(videoPlatform.playing[id], isTrue);
    expect(videoPlatform.seekPositions, isEmpty);
    expect(
      videoPlatform.positions[id],
      const Duration(minutes: 9, seconds: 10),
    );
    await _unmountPlayerPage(tester);
  });

  testWidgets('exiting landscape fullscreen on phone locks portrait', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    videoPlatform.videoSize = const Size(160, 90);
    final orientations = _capturePreferredOrientations(tester);
    final video = _playableVideo('https://old.example.com/1.mp4');
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      reason: 'player did not finish initialization',
    );

    await tester.tap(find.byTooltip('进入全屏'));
    await tester.pump();
    await tester.pump();
    expect(orientations.last, [
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);

    await tester.tap(find.byKey(const ValueKey('fullscreen-back')));
    await tester.pump();
    await tester.pump();

    expect(orientations.last, ['DeviceOrientation.portraitUp']);
    expect(find.byKey(const ValueKey('fake-video-0')), findsOneWidget);
    expect(find.byType(PlayerInfoPanel), findsOneWidget);
    await _unmountPlayerPage(tester);
  });

  testWidgets('intro undo restores position and respects a later pause', (
    tester,
  ) async {
    final video = _playableVideo('https://old.example.com/1.mp4');
    SharedPreferences.setMockInitialValues({
      skipPolicyStoreKey:
          '{"test-source:1":{"introSeconds":90,"outroSeconds":0}}',
    });
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(tester, () => find.text('已跳过片头').evaluate().isNotEmpty);
    final id = videoPlatform.lastPlayerId;
    expect(videoPlatform.positions[id], const Duration(seconds: 90));
    await tester.tap(find.byTooltip('暂停').hitTestable());
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('player-skip-undo')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(videoPlatform.positions[id], Duration.zero);
    expect(videoPlatform.playing[id], isFalse);
    await _unmountPlayerPage(tester);
  });

  testWidgets(
    'outro waits five seconds and can be cancelled without switching',
    (tester) async {
      final video = _playableSeries('https://old.example.com');
      SharedPreferences.setMockInitialValues({
        skipPolicyStoreKey:
            '{"test-source:1":{"introSeconds":0,"outroSeconds":60}}',
      });
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
      );
      final id = videoPlatform.lastPlayerId;
      videoPlatform.positions[id] = const Duration(minutes: 9, seconds: 10);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('player-outro-pending')),
        findsOneWidget,
      );
      expect(videoPlatform.playing[id], isFalse);
      await tester.pump(const Duration(seconds: 4));
      expect(videoPlatform.dataSources, hasLength(1));
      await tester.tap(find.byKey(const ValueKey('player-skip-undo')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      expect(videoPlatform.dataSources, hasLength(1));
      expect(videoPlatform.playing[id], isTrue);
      expect(find.byKey(const ValueKey('player-outro-pending')), findsNothing);
      await _unmountPlayerPage(tester);
    },
  );

  testWidgets('outro countdown advances once and background cancels it', (
    tester,
  ) async {
    final video = _playableSeries('https://old.example.com');
    SharedPreferences.setMockInitialValues({
      skipPolicyStoreKey:
          '{"test-source:1":{"introSeconds":0,"outroSeconds":60}}',
    });
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
    );
    videoPlatform.positions[videoPlatform.lastPlayerId] = const Duration(
      minutes: 9,
      seconds: 10,
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await _pumpUntil(tester, () => videoPlatform.dataSources.length == 2);
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('fake-video-1')).evaluate().isNotEmpty,
    );
    expect(videoPlatform.dataSources.last.uri, endsWith('/2.mp4'));
    videoPlatform.positions[videoPlatform.lastPlayerId] = const Duration(
      minutes: 9,
      seconds: 10,
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 8));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(videoPlatform.dataSources, hasLength(2));
    expect(videoPlatform.playing[videoPlatform.lastPlayerId], isFalse);
    expect(find.text('继续跳过'), findsOneWidget);
    await _unmountPlayerPage(tester);
  });

  testWidgets('skips intro using the cached duration for this video', (
    tester,
  ) async {
    final video = _playableVideo('https://old.example.com/1.mp4');
    SharedPreferences.setMockInitialValues({
      skipPolicyStoreKey:
          '{"${video.globalId}":{"introSeconds":90,"outroSeconds":0}}',
    });
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
    );
    await _pumpUntil(
      tester,
      () => videoPlatform.seekPositions.contains(const Duration(seconds: 90)),
      reason: 'intro skip did not seek to the cached duration',
    );
    expect(find.byKey(const ValueKey('player-skip-intro')), findsNothing);
    await _unmountPlayerPage(tester);
  });

  testWidgets('does not skip intro when resuming past the intro window', (
    tester,
  ) async {
    final video = _playableVideo('https://old.example.com/1.mp4');
    SharedPreferences.setMockInitialValues({
      skipPolicyStoreKey:
          '{"${video.globalId}":{"introSeconds":90,"outroSeconds":0}}',
    });
    await _pumpPlayerPage(
      tester,
      video: video,
      repository: _FakeVideoRepository(video),
      resumePosition: const Duration(minutes: 5),
    );
    await _pumpUntil(
      tester,
      () => videoPlatform.seekPositions.contains(const Duration(minutes: 5)),
      reason: 'resume seek did not land at 5 minutes',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      videoPlatform.seekPositions,
      isNot(contains(const Duration(seconds: 90))),
    );
    await _unmountPlayerPage(tester);
  });

  group('macOS player shortcuts', () {
    final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

    Future<void> startPlayer(WidgetTester tester) async {
      final video = _playableVideo('https://example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(tester, () => videoPlatform.playing[0] == true);
    }

    testWidgets('space toggles once and arrows seek 15s while paused', (
      tester,
    ) async {
      await startPlayer(tester);
      await tester.pump(const Duration(seconds: 4));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.pump();
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(videoPlatform.playing[0], isFalse);
      expect(_controlsBarOpacity(tester), 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(videoPlatform.seekPositions, [
        const Duration(seconds: 15),
        Duration.zero,
      ]);
      expect(videoPlatform.playing[0], isFalse);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(videoPlatform.playing[0], isTrue);
      await _unmountPlayerPage(tester);
    }, variant: macOS);

    testWidgets('short right press seeks only on release', (tester) async {
      await startPlayer(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 200));
      expect(videoPlatform.seekPositions, isEmpty);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 500));
      expect(videoPlatform.seekPositions, [const Duration(seconds: 15)]);
      expect(videoPlatform.playing[0], isTrue);
      expect(videoPlatform.calls, isNot(contains('setPlaybackSpeed:0:2.0')));
      await _unmountPlayerPage(tester);
    }, variant: macOS);

    testWidgets(
      'holding right boosts and restores the chosen speed without seeking',
      (tester) async {
        await startPlayer(tester);
        await tester.tap(find.byKey(const ValueKey('playback-speed-menu')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('1.5×'));
        await tester.tap(find.text('1.5×'));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump(const Duration(milliseconds: 450));
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:2.0');
        expect(
          find.byKey(const ValueKey('speed-boost-indicator')),
          findsOneWidget,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:1.5');
        expect(videoPlatform.seekPositions, isEmpty);
        await _unmountPlayerPage(tester);
      },
      variant: macOS,
    );

    testWidgets('losing window focus cancels a pending right press', (
      tester,
    ) async {
      await startPlayer(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 100));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(videoPlatform.calls, isNot(contains('setPlaybackSpeed:0:2.0')));
      expect(videoPlatform.seekPositions, isEmpty);
      expect(videoPlatform.playing[0], isTrue);
      await _unmountPlayerPage(tester);
    }, variant: macOS);

    testWidgets('screen lock blocks shortcuts', (tester) async {
      await startPlayer(tester);
      await tester.tap(find.byKey(const ValueKey('player-screen-lock-button')));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(videoPlatform.playing[0], isTrue);
      expect(videoPlatform.seekPositions, isEmpty);
      await _unmountPlayerPage(tester);
    }, variant: macOS);

    testWidgets('modified keys are ignored and opening a menu ends a hold', (
      tester,
    ) async {
      await startPlayer(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(videoPlatform.playing[0], isTrue);
      expect(videoPlatform.seekPositions, isEmpty);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 450));
      expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:2.0');
      await tester.tap(find.byKey(const ValueKey('playback-speed-menu')));
      await tester.pumpAndSettle();
      expect(videoPlatform.calls.last, 'setPlaybackSpeed:0:1.0');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(videoPlatform.seekPositions, isEmpty);
      await _unmountPlayerPage(tester);
    }, variant: macOS);
  });

  group('remote control key mapping (TV)', () {
    testWidgets('OK reveals hidden controls first, then toggles playback', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        isTv: true,
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );
      final playerId = videoPlatform.lastPlayerId;
      expect(videoPlatform.playing[playerId], isTrue);

      // 等控制条自动隐藏。
      await tester.pump(const Duration(seconds: 4));
      expect(_controlsBarOpacity(tester), 0);

      // 第一次 OK：只唤出控制条，不暂停。
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(_controlsBarOpacity(tester), 1);
      expect(videoPlatform.playing[playerId], isTrue);

      // 第二次 OK：暂停。
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      await tester.pump();
      expect(videoPlatform.playing[playerId], isFalse);

      // enter 恢复播放。
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      expect(videoPlatform.playing[playerId], isTrue);
      await _unmountPlayerPage(tester);
    });

    testWidgets('left/right seek ten seconds around the current position', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        isTv: true,
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );
      final playerId = videoPlatform.lastPlayerId;
      expect(videoPlatform.playing[playerId], isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _pumpUntil(
        tester,
        () => videoPlatform.seekPositions.isNotEmpty,
        reason: 'right key did not seek forward',
      );
      expect(videoPlatform.seekPositions.last, const Duration(seconds: 10));

      // 向左快退：起点不足 10 秒时按 0 截断。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _pumpUntil(
        tester,
        () => videoPlatform.seekPositions.length >= 2,
        reason: 'left key did not seek backward',
      );
      expect(videoPlatform.seekPositions.last, Duration.zero);

      // seek 完成后恢复播放。
      await _pumpUntil(
        tester,
        () => videoPlatform.playing[playerId] == true,
        reason: 'playback did not resume after remote seek',
      );
      await _unmountPlayerPage(tester);
    });

    testWidgets('retries seek once when native position snaps away', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      videoPlatform.seekLanding = (requested) =>
          requested + const Duration(seconds: 12);
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        isTv: true,
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _pumpUntil(
        tester,
        () => videoPlatform.seekPositions.length >= 2,
        reason: 'snapped land did not retry seek',
      );
      expect(
        videoPlatform.seekPositions,
        everyElement(const Duration(seconds: 10)),
      );
      await _unmountPlayerPage(tester);
    });

    testWidgets('up reveals and down hides the controls bar', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        isTv: true,
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );
      expect(_controlsBarOpacity(tester), 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(_controlsBarOpacity(tester), 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(_controlsBarOpacity(tester), 1);

      // 按键唤出控制条后自动隐藏计时照旧。
      await tester.pump(const Duration(seconds: 4));
      expect(_controlsBarOpacity(tester), 0);
      await _unmountPlayerPage(tester);
    });

    testWidgets('back hides visible controls before leaving the page', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = _playableVideo('https://old.example.com/1.mp4');
      final container = ProviderContainer(
        overrides: [
          videoRepositoryProvider.overrideWithValue(
            _FakeVideoRepository(video),
          ),
          historyRepositoryProvider.overrideWithValue(_FakeHistoryRepository()),
          vodSourceRegistryProvider.overrideWith(
            (ref) async => VodSourceRegistry([_testSource], const {}),
          ),
          downloadTasksProvider.overrideWith(
            (ref) => Stream.value(const <DownloadTask>[]),
          ),
          prefetchAheadProvider.overrideWithValue(Duration.zero),
          isTvProvider.overrideWith((ref) async => true),
        ],
      );
      await container.read(vodSourceRegistryProvider.future);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () {
                    Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => PlayerPage(
                          video: video,
                          episode: video.episodes.first,
                        ),
                      ),
                    );
                  },
                  child: const Text('open-player'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open-player'));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );
      expect(_controlsBarOpacity(tester), 1);

      // 控制条显示时：返回先收起控制条，页面不退出。
      // 测试平台没有 goBack 的物理键映射，显式指定 physicalKey。
      await tester.sendKeyEvent(
        LogicalKeyboardKey.goBack,
        physicalKey: PhysicalKeyboardKey.escape,
      );
      await tester.pump();
      expect(_controlsBarOpacity(tester), 0);
      expect(find.byKey(const ValueKey('fake-video-0')), findsOneWidget);

      // 控制条已隐藏：返回走既有退出逻辑（保存进度并退出页面）。
      await tester.sendKeyEvent(
        LogicalKeyboardKey.goBack,
        physicalKey: PhysicalKeyboardKey.escape,
      );
      await tester.pumpAndSettle();
      expect(find.text('open-player'), findsOneWidget);
      expect(find.byKey(const ValueKey('fake-video-0')), findsNothing);
      await _unmountPlayerPage(tester);
    });

    testWidgets('menu key opens the episode menu and D-pad confirms', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      videoPlatform.initializationPlan = [
        _InitializationResult.success,
        _InitializationResult.success,
      ];
      final video = _playableSeries('https://old.example.com');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
        isTv: true,
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );

      // 菜单键直接打开选集菜单。
      await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await tester.pumpAndSettle();
      expect(find.text('第2集'), findsOneWidget);

      // D-pad 移动焦点（第一次进入菜单首项，第二次移到第 2 集）后 OK 确认。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _pumpUntil(
        tester,
        () => videoPlatform.dataSources.length == 2,
        reason: 'episode menu did not start the selected episode',
      );
      expect(
        videoPlatform.dataSources.last.uri,
        'https://old.example.com/2.mp4',
      );
      await _unmountPlayerPage(tester);
    });

    testWidgets('key events are ignored when not running on TV', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final video = _playableVideo('https://old.example.com/1.mp4');
      await _pumpPlayerPage(
        tester,
        video: video,
        repository: _FakeVideoRepository(video),
      );
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('fake-video-0')).evaluate().isNotEmpty,
        reason: 'player did not finish initialization',
      );
      final playerId = videoPlatform.lastPlayerId;
      expect(videoPlatform.playing[playerId], isTrue);

      // 非 TV（手机/平板）不接管任何遥控器按键。
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      await tester.pump();
      expect(videoPlatform.playing[playerId], isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(videoPlatform.seekPositions, isEmpty);
      await _unmountPlayerPage(tester);
    });
  });
}

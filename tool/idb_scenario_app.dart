// Debug-only idb scenario launcher. Not referenced by lib/main.dart.
// Build: fvm flutter build ios --simulator --debug -t tool/idb_scenario_app.dart
// Push a local MP4 to Documents/playback-fixture.mp4 with idb before launch.
// Providers and preferences are in-memory; normal app preferences are preserved.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jive/app/theme.dart';
import 'package:jive/data/playback/autoplay_preferences.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_adapter.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/player/player_page.dart';
import 'package:jive/features/search/search_page.dart';
import 'package:jive/features/settings/source_management_page.dart';

Future<void> main() async {
  if (!kDebugMode) throw StateError('The idb launcher is debug-only');
  WidgetsFlutterBinding.ensureInitialized();
  // Debug-only test entry: isolate preferences from the installed normal app.
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({autoPlayNextKey: false});
  final directory = await getApplicationDocumentsDirectory();
  final movie = File('${directory.path}/playback-fixture.mp4');
  final sources = [
    for (final id in ['a', 'b', 'timeout'])
      VodSource(
        id: 'idb-$id',
        name: id == 'timeout' ? '验证超时源' : '验证源 ${id.toUpperCase()}',
        baseUri: Uri.parse('https://idb-$id.invalid'),
        adapterType: 'idb_fixture',
      ),
  ];
  final adapter = _FixtureAdapter(movie.uri.toString());
  final registry = VodSourceRegistry(sources, {'idb_fixture': adapter});
  runApp(
    ProviderScope(
      overrides: [
        vodSourceRegistryProvider.overrideWith((ref) async => registry),
        videoRepositoryProvider.overrideWith((ref) {
          final repo = VideoRepositoryImpl(
            adapterResolver: (_) => adapter,
            contentFilterEnabled: false,
            healthService: ref.watch(sourceHealthServiceProvider),
          );
          ref.onDispose(repo.dispose);
          return repo;
        }),
      ],
      child: MaterialApp(
        title: 'Jive idb scenarios',
        debugShowCheckedModeBanner: false,
        theme: buildDarkTheme(),
        home: _ScenarioHome(
          fileReady: movie.existsSync(),
          video: adapter.video(sources.first),
        ),
      ),
    ),
  );
}

class _FixtureAdapter implements VodSourceAdapter {
  _FixtureAdapter(this.url);
  final String url;
  @override
  String get adapterType => 'idb_fixture';
  Video video(VodSource source) {
    final episodes = [
      for (var i = 1; i <= 3; i++)
        Episode(id: '$i', identity: 'idb-episode:$i', name: '第$i集', url: url),
    ];
    return Video(
      id: 'fixture',
      sourceId: source.id,
      sourceVideoId: 'fixture',
      title: 'IDB 验证影片',
      year: '2026',
      category: '电影',
      remarks: '受控测试数据',
      description: '本地视频与确定性来源，仅供模拟器验收。',
      episodes: episodes,
      playbackLines: [
        PlaybackLine(
          id: 'local',
          identity: 'idb-line',
          name: '本地视频',
          episodes: episodes,
        ),
      ],
    );
  }

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (source.id == 'idb-timeout') {
      throw TimeoutException('controlled idb timeout');
    }
    return VideoPage(
      items: page == 1 ? [video(source)] : [],
      page: page,
      pageCount: 1,
      total: 1,
    );
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [
    const VideoCategory(id: 1, name: '电影'),
  ];
  @override
  Future<Video> fetchDetail(VodSource source, VideoRef ref) async =>
      video(source);
  @override
  Future<Video> resolvePlayback(VodSource source, VideoRef ref) async =>
      video(source);
}

class _ScenarioHome extends StatelessWidget {
  const _ScenarioHome({required this.fileReady, required this.video});
  final bool fileReady;
  final Video video;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('IDB 受控场景')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text('真实产品页面 + 两份相同影片来源 + 90 秒本地视频。\n不修改正常应用偏好；不代表第三方网络测试。'),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                appBar: AppBar(title: const Text('受控搜索')),
                body: const SearchPage(),
              ),
            ),
          ),
          child: const Text('聚合搜索场景'),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: fileReady
              ? () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        PlayerPage(video: video, episode: video.episodes.first),
                  ),
                )
              : null,
          child: const Text('播放器场景'),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => const SourceManagementPage(),
            ),
          ),
          child: const Text('来源健康场景'),
        ),
        if (!fileReady)
          const Text('请先通过 idb 将 playback-fixture.mp4 推入 Documents。'),
      ],
    ),
  );
}

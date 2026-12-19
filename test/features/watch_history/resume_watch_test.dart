import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/download/download_providers.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/playback_selection.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/domain/watch_record.dart';
import 'package:jive/features/player/player_page.dart';
import 'package:jive/features/watch_history/resume_watch.dart';

const _video = Video(id: 'video', sourceId: 'source', title: '测试剧集');
final _source = VodSource(
  id: 'source',
  name: '测试来源',
  baseUri: Uri.parse('https://example.com'),
  adapterType: 'mac_cms_v10',
);

Episode _episode(String id, String name, String identity, {String? url}) =>
    Episode(
      id: id,
      name: name,
      identity: identity,
      url: url ?? 'https://example.com/$identity.m3u8',
    );

PlaybackLine _line(String identity, List<Episode> episodes) => PlaybackLine(
  id: identity,
  name: identity,
  identity: identity,
  episodes: episodes,
);

WatchRecord _record({
  String id = '1',
  String name = '第2集',
  String identity = 'old-second',
  String line = 'line',
  bool completed = false,
}) => WatchRecord(
  video: _video,
  episodeId: id,
  episodeName: name,
  episodeIdentity: identity,
  playbackLineIdentity: line,
  positionMs: 120000,
  durationMs: 1200000,
  updatedAt: DateTime(2026, 11, 12),
  completed: completed,
);

class _Repository implements VideoRepository {
  _Repository(this.video, this.gate);
  final Video video;
  final Completer<void>? gate;
  int resolves = 0;

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    resolves++;
    await gate?.future;
    return video;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Downloads implements DownloadTaskManager {
  _Downloads(this.tasks);
  @override
  final List<DownloadTask> tasks;
  String? chosenTaskId;

  @override
  Future<PlaybackSelection?> selectionForTask(DownloadTask task) async {
    chosenTaskId = task.taskId;
    final episode = _episode(
      task.episodeId,
      task.episodeName,
      task.episodeIdentity,
    );
    return selectionFor(
      _video.copyWith(
        playbackLines: [
          _line(task.playbackLineIdentity, [episode]),
        ],
      ),
      episode,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Capture the production route arguments without starting a native player.
class _RecordingNavigator extends Navigator {
  const _RecordingNavigator({
    required this.onPlayer,
    required super.onGenerateRoute,
  });
  final ValueChanged<PlayerPage> onPlayer;

  @override
  NavigatorState createState() => _RecordingNavigatorState();
}

class _RecordingNavigatorState extends NavigatorState {
  @override
  Future<T?> push<T extends Object?>(Route<T> route) {
    if (route is MaterialPageRoute<T>) {
      final page = route.builder(context);
      if (page is PlayerPage) {
        (widget as _RecordingNavigator).onPlayer(page);
        return Future<T?>.value();
      }
    }
    return super.push(route);
  }
}

Future<({PlayerPage? player, _Repository repository, _Downloads downloads})>
_resume(
  WidgetTester tester, {
  required Video detail,
  required WatchRecord record,
  List<DownloadTask> tasks = const [],
  Future<void> Function()? whileResolving,
}) async {
  PlayerPage? player;
  final gate = whileResolving == null ? null : Completer<void>();
  final repository = _Repository(detail, gate);
  final downloads = _Downloads(tasks);
  final container = ProviderContainer(
    overrides: [
      videoRepositoryProvider.overrideWithValue(repository),
      downloadManagerProvider.overrideWith((_) async => downloads),
      vodSourceRegistryProvider.overrideWith(
        (_) async => VodSourceRegistry([_source], const {}),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(vodSourceRegistryProvider.future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        builder: (_, _) => _RecordingNavigator(
          onPlayer: (value) => player = value,
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => Consumer(
              builder: (context, ref, _) => Scaffold(
                body: TextButton(
                  onPressed: () => resumeWatchRecord(
                    context: context,
                    ref: ref,
                    record: record,
                  ),
                  child: const Text('继续观看'),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('继续观看'));
  if (whileResolving != null) {
    await tester.pump();
    expect(repository.resolves, 1);
    await whileResolving();
    gate!.complete();
  }
  await tester.pumpAndSettle();
  return (player: player, repository: repository, downloads: downloads);
}

DownloadTask _task(
  String taskId, {
  required String id,
  required String name,
  required String identity,
  String line = 'line',
}) => DownloadTask(
  taskId: taskId,
  sourceId: _video.sourceId,
  sourceVideoId: _video.sourceVideoId,
  title: _video.title,
  playbackLineIdentity: line,
  episodeIdentity: identity,
  episodeId: id,
  episodeName: name,
  status: DownloadTaskStatus.completed,
  createdAtMs: 0,
  updatedAtMs: 0,
);

void main() {
  testWidgets('续播解析期间还原播放器只移除加载框，保留新路由', (tester) async {
    final episode = _episode('1', '第2集', 'old-second');
    final result = await _resume(
      tester,
      detail: _video.copyWith(episodes: [episode]),
      record: _record(line: ''),
      whileResolving: () async {
        final loader = tester.element(find.byType(CircularProgressIndicator));
        unawaited(
          Navigator.of(loader).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('已还原')),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      },
    );
    expect(result.player, isNull);
    expect(find.text('已还原'), findsOneWidget);
    expect(
      find.byType(CircularProgressIndicator, skipOffstage: false),
      findsNothing,
    );
    Navigator.pop(tester.element(find.text('已还原')));
    await tester.pumpAndSettle();
    expect(find.text('继续观看').hitTestable(), findsOneWidget);
  });

  testWidgets('reordered episodes match the name before a reused position ID', (
    tester,
  ) async {
    final third = _episode('1', '第3集', 'new-third');
    final second = _episode('2', '第2集', 'new-second');
    final episodes = [third, second];
    final result = await _resume(
      tester,
      detail: _video.copyWith(
        episodes: episodes,
        playbackLines: [_line('line', episodes)],
      ),
      record: _record(),
    );
    expect(result.player?.episode, same(second));
    expect(result.player?.selection?.episode, same(second));
    expect(result.player?.resumePosition, const Duration(minutes: 2));
  });

  testWidgets('stable identity takes priority over the previous name', (
    tester,
  ) async {
    final renamed = _episode('5', '第二集', 'old-second');
    final reusedName = _episode('1', '第2集', 'other');
    final episodes = [reusedName, renamed];
    final result = await _resume(
      tester,
      detail: _video.copyWith(
        episodes: episodes,
        playbackLines: [_line('line', episodes)],
      ),
      record: _record(),
    );
    expect(result.player?.episode, same(renamed));
  });

  testWidgets('missing named episode does not fall back to ID or first item', (
    tester,
  ) async {
    final episodes = [_episode('1', '第3集', 'third')];
    final result = await _resume(
      tester,
      detail: _video.copyWith(
        episodes: episodes,
        playbackLines: [_line('line', episodes)],
      ),
      record: _record(),
    );
    expect(result.player, isNull);
    expect(find.text('原剧集已失效，请进入详情页重新选集'), findsOneWidget);
  });

  testWidgets('legacy unnamed history can use ID without playback lines', (
    tester,
  ) async {
    final second = _episode('1', '第2集', '');
    final result = await _resume(
      tester,
      detail: _video.copyWith(episodes: [second]),
      record: _record(name: '', identity: '', line: ''),
    );
    expect(result.player?.episode, same(second));
    expect(result.player?.selection, isNull);
    expect(result.player?.resumePosition, const Duration(minutes: 2));
  });

  testWidgets(
    'completed history advances from the matched object with zero progress',
    (tester) async {
      final second = _episode('1', '第2集', 'second');
      final third = _episode('1', '第3集', 'third');
      final fourth = _episode('2', '第4集', 'fourth');
      final episodes = [second, third, fourth];
      final result = await _resume(
        tester,
        detail: _video.copyWith(
          episodes: episodes,
          playbackLines: [_line('line', episodes)],
        ),
        record: _record(name: '第3集', identity: 'third', completed: true),
      );
      expect(result.player?.episode, same(fourth));
      expect(result.player?.resumePosition, Duration.zero);
    },
  );

  testWidgets('completed last episode restarts itself', (tester) async {
    final second = _episode('1', '第2集', 'old-second');
    final result = await _resume(
      tester,
      detail: _video.copyWith(
        episodes: [second],
        playbackLines: [
          _line('line', [second]),
        ],
      ),
      record: _record(completed: true),
    );
    expect(result.player?.episode, same(second));
    expect(result.player?.resumePosition, Duration.zero);
  });

  testWidgets('history keeps its non-preferred line when opening the player', (
    tester,
  ) async {
    final preferred = _episode('1', '第2集', 'a');
    final alternate = _episode(
      '1',
      '第2集',
      'b',
      url: 'https://example.com/b.mp4',
    );
    final result = await _resume(
      tester,
      detail: _video.copyWith(
        episodes: [preferred],
        playbackLines: [
          _line('a', [preferred]),
          _line('b', [alternate]),
        ],
      ),
      record: _record(line: 'b', identity: 'b'),
    );
    expect(result.player?.episode, same(alternate));
    expect(result.player?.selection?.playbackLineIdentity, 'b');
    expect(result.player?.selection?.episode, same(alternate));
  });

  testWidgets(
    'missing history line requires selection instead of crossing lines',
    (tester) async {
      final episodes = [_episode('1', '第2集', 'old-second')];
      final result = await _resume(
        tester,
        detail: _video.copyWith(
          episodes: episodes,
          playbackLines: [_line('other', episodes)],
        ),
        record: _record(),
      );
      expect(result.player, isNull);
      expect(find.text('原播放线路已失效，请进入详情页重新选集'), findsOneWidget);
    },
  );

  testWidgets(
    'download match respects history line and name before reused IDs',
    (tester) async {
      final result = await _resume(
        tester,
        detail: _video,
        record: _record(identity: ''),
        tasks: [
          _task(
            'wrong-line',
            id: '1',
            name: '第2集',
            identity: 'second',
            line: 'other',
          ),
          _task('wrong-episode', id: '1', name: '第3集', identity: 'third'),
          _task('correct', id: '2', name: '第2集', identity: 'second'),
        ],
      );
      expect(result.downloads.chosenTaskId, 'correct');
      expect(result.repository.resolves, 0);
      expect(result.player?.selection?.episodeIdentity, 'second');
      expect(result.player?.resumePosition, const Duration(minutes: 2));
    },
  );

  testWidgets(
    'unmatched download falls back to the correctly matched online episode',
    (tester) async {
      final second = _episode('2', '第2集', 'new-second');
      final result = await _resume(
        tester,
        detail: _video.copyWith(
          episodes: [second],
          playbackLines: [
            _line('line', [second]),
          ],
        ),
        record: _record(identity: ''),
        tasks: [_task('wrong', id: '1', name: '第3集', identity: 'third')],
      );
      expect(result.downloads.chosenTaskId, isNull);
      expect(result.repository.resolves, 1);
      expect(result.player?.episode, same(second));
    },
  );
}

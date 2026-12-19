import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/download/download_task.dart';
import 'package:jive/data/offline_progress_repository.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/watch_record.dart';
import 'package:shared_preferences/shared_preferences.dart';

WatchRecord _record(
  int episode, {
  int positionMs = 1000,
  String title = '影片',
  String? name,
}) => WatchRecord(
  video: Video(
    id: 'video',
    title: title,
    sourceId: 'source',
    sourceVideoId: 'video',
  ),
  episodeId: '$episode',
  episodeName: name ?? '第$episode集',
  episodeIdentity: 'episode-$episode',
  playbackLineIdentity: 'line',
  positionMs: positionMs,
  durationMs: 10000,
  updatedAt: DateTime(2026).add(Duration(minutes: episode)),
);

DownloadTask _task(String title, {String episodeName = '第1集'}) => DownloadTask(
  taskId: 'a',
  sourceId: 'source',
  sourceVideoId: 'video',
  title: title,
  playbackLineIdentity: 'line',
  episodeIdentity: 'episode-1',
  episodeId: '1',
  episodeName: episodeName,
  status: DownloadTaskStatus.completed,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'removing a conflicting retry leaves the original season progress intact',
    () async {
      final repository = OfflineProgressRepository();
      await repository.saveWatchRecord(_record(1));
      await repository.removeTask(_task('影片 第二季'));
      expect(await repository.load(), hasLength(1));
      await repository.removeTask(_task('影片 HD'));
      expect(await repository.load(), isEmpty);
    },
  );

  test(
    'saving a reused episode slot preserves other season and trailer progress',
    () async {
      final repository = OfflineProgressRepository();
      await repository.saveWatchRecord(_record(1));
      await repository.saveWatchRecord(
        _record(1, title: '影片 第二季', name: '预告', positionMs: 2000),
      );
      await repository.saveWatchRecord(
        _record(1, title: '影片 第二季', positionMs: 3000),
      );
      await repository.saveWatchRecord(
        _record(1, title: '影片 第二季 HD', name: '第 1 集', positionMs: 4000),
      );
      final restored = OfflineProgressRepository();
      expect(
        (await restored.load()).map((item) => item.positionMs),
        unorderedEquals([1000, 2000, 4000]),
      );
      await restored.removeTask(_task('影片 第二季'));
      expect(
        (await restored.load()).map((item) => item.positionMs),
        unorderedEquals([1000, 2000]),
      );
      await restored.removeTask(_task('影片 第二季', episodeName: '预告'));
      expect((await restored.load()).single.positionMs, 1000);
    },
  );

  test('replaces the same downloaded episode progress', () async {
    final repository = OfflineProgressRepository();
    await repository.saveWatchRecord(_record(1));
    await repository.saveWatchRecord(_record(1, positionMs: 7000));

    final records = await repository.load();
    expect(records, hasLength(1));
    expect(records.single.positionMs, 7000);
    expect(records.single.progress, .7);
  });

  test('keeps only the one hundred most recent episode records', () async {
    final repository = OfflineProgressRepository();
    for (var episode = 1; episode <= 105; episode++) {
      await repository.saveWatchRecord(_record(episode));
    }

    final records = await repository.load();
    expect(records, hasLength(offlineProgressLimit));
    expect(records.first.key, endsWith('episode-105'));
    expect(records.last.key, endsWith('episode-6'));
  });
}

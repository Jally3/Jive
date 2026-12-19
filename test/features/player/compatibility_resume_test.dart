import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/playback/playback_compatibility.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/features/player/compatibility_resume.dart';

void main() {
  test(
    'offline resume requires exact task and never picks duplicate episode names',
    () {
      final offline = PlaybackCompatibilityResume(
        sourceId: 's',
        sourceVideoId: 'v',
        title: 't',
        episodeId: '',
        episodeName: '第04集',
        positionMs: 5000,
        savedAt: DateTime.now(),
        offlineOnly: true,
        offlineTaskId: 'wanted',
      );
      DownloadTask task(String id, {String title = 't'}) => DownloadTask(
        taskId: id,
        sourceId: 's',
        sourceVideoId: 'v',
        title: title,
        playbackLineIdentity: 'line',
        episodeIdentity: 'plugin:episode:https://example.com/$id',
        episodeId: id,
        episodeName: '第04集',
        status: DownloadTaskStatus.completed,
      );
      expect(
        downloadForCompatibilityResume(offline, [
          task('other'),
          task('wanted'),
        ])?.taskId,
        'wanted',
      );
      expect(
        downloadForCompatibilityResume(offline, [
          task('wanted'),
          task('wanted'),
        ]),
        isNull,
      );
      expect(downloadForCompatibilityResume(offline, [task('other')]), isNull);
      expect(
        downloadForCompatibilityResume(offline, [
          task('wanted', title: 't S2'),
        ]),
        isNull,
      );
    },
  );
  final saved = PlaybackCompatibilityResume(
    sourceId: 's',
    sourceVideoId: 'v',
    title: 'test',
    episodeId: '4',
    episodeName: '第04集',
    episodeIdentity: 'ep4',
    lineIdentity: 'line',
    positionMs: 45678,
    savedAt: DateTime.now(),
  );
  const episode = Episode(
    id: '4',
    name: '第04集',
    url: 'https://fresh.example/4.m3u8',
    identity: 'ep4',
  );
  Video video({
    String sourceId = 's',
    String line = 'line',
    List<Episode> episodes = const [episode],
  }) => Video(
    id: 'v',
    sourceId: sourceId,
    sourceVideoId: 'v',
    title: 'test',
    posterUrl: '',
    typeId: 1,
    category: '',
    remarks: '',
    description: '',
    updatedAt: '',
    episodes: episodes,
    playbackLines: [
      PlaybackLine(id: line, identity: line, name: '线路', episodes: episodes),
    ],
  );

  test('resume uses refreshed URL and exact line and episode identities', () {
    final selected = selectionForCompatibilityResume(saved, video());
    expect(selected?.episode.url, 'https://fresh.example/4.m3u8');
    expect(selected?.playbackLineIdentity, 'line');
    expect(selected?.episodeIdentity, 'ep4');
  });

  test('compatibility restart refuses a reused episode slot', () {
    const other = Episode(
      id: '4',
      name: '第04集（上）',
      url: 'https://fresh.example/upper.m3u8',
      identity: 'ep4',
    );
    expect(
      selectionForCompatibilityResume(saved, video(episodes: [other])),
      isNull,
    );
  });

  test('compatibility restart recovers the same part of a shared number', () {
    final lower = PlaybackCompatibilityResume(
      sourceId: 's',
      sourceVideoId: 'v',
      title: 'test',
      episodeId: '4',
      episodeName: '第04集（下）',
      episodeIdentity: 'age:episode:num:4:segment:第04集(下)',
      lineIdentity: 'line',
      positionMs: 1000,
      savedAt: DateTime.now(),
    );
    final parts = [
      for (final name in ['上', '下'])
        Episode(
          id: '4',
          identity: 'age:episode:num:4',
          name: '第04集 ($name)',
          url: 'https://fresh.example/$name.m3u8',
        ),
    ];
    final selection = selectionForCompatibilityResume(
      lower,
      video(episodes: parts),
    );
    expect(selection?.episode, same(parts.last));
    expect(selection?.episodeIdentity, lower.episodeIdentity);
  });

  test('resume refuses another source, missing line or another episode', () {
    expect(
      selectionForCompatibilityResume(
        saved,
        video().copyWith(title: 'test S2'),
      ),
      isNull,
    );
    expect(
      selectionForCompatibilityResume(saved, video(sourceId: 'other')),
      isNull,
    );
    expect(
      selectionForCompatibilityResume(saved, video(line: 'other')),
      isNull,
    );
    expect(
      selectionForCompatibilityResume(
        saved,
        video(
          episodes: [
            const Episode(
              id: '5',
              name: '第05集',
              url: 'https://example.com/5',
              identity: 'ep5',
            ),
          ],
        ),
      ),
      isNull,
    );
  });

  test(
    'plugin handles refresh by unique episode name and reject ambiguity',
    () {
      final plugin = PlaybackCompatibilityResume(
        sourceId: 's',
        sourceVideoId: 'v',
        title: 'test',
        episodeId: 'https://old.example?token=secret',
        episodeName: '第04集',
        episodeIdentity: 'plugin:episode:https://old.example?token=secret',
        lineIdentity: 'line',
        positionMs: 1000,
        savedAt: DateTime.now(),
      );
      const fresh = Episode(
        id: 'https://fresh.example?token=new',
        name: '第04集',
        url: 'https://fresh.example?token=new',
        identity: 'plugin:episode:https://fresh.example?token=new',
      );
      expect(
        selectionForCompatibilityResume(
          plugin,
          video(episodes: [fresh]),
        )?.episode.url,
        fresh.url,
      );
      expect(
        selectionForCompatibilityResume(
          plugin,
          video(episodes: [fresh, fresh]),
        ),
        isNull,
      );
    },
  );
}

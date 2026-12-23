import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/vod_source/adapters/age_adapter.dart';
import 'package:jive/data/vod_source/adapters/mac_cms_v10_adapter.dart';
import 'package:jive/domain/playback_selection.dart';
import 'package:jive/domain/playback_source.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';

void main() {
  test(
    'AGE keeps the validated segment and separates its cache identity',
    () async {
      final client = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'player_jx': {'zj': 'https://cdn.example.com/m3u8/?url='},
              'video': {
                'id': 9,
                'name': '剧名 第二季',
                'playlists': {
                  'line1': [
                    ['第1集（上）', 'upper'],
                    ['第1集（下）', 'lower'],
                    ['第2集', 'second'],
                  ],
                },
              },
            }),
          ),
          200,
        ),
      );
      addTearDown(client.close);
      final video = await AgeAdapter(client).resolvePlayback(
        VodSource(
          id: 'demo05',
          name: '示例动画',
          baseUri: Uri.parse('https://animation.example.invalid'),
          adapterType: AgeAdapter.adapterTypeName,
        ),
        const VideoRef(sourceId: 'demo05', sourceVideoId: '9'),
      );
      const prior = Episode(id: '1', name: '第1集 (下)', url: '');
      final target = matchSourceSwitchEpisode(prior, video.episodes)!;
      final lower = selectionFor(video, target)!;
      final upper = selectionFor(video, video.episodes.first)!;
      expect(lower.episode.name, '第1集（下）');
      expect(lower.playbackSource.url.queryParameters['url'], 'lower');
      expect(lower.episodeIdentity, isNot(upper.episodeIdentity));
      expect(indexOfEpisode(video.episodes, lower.episode), 1);
      expect(
        selectionFor(video, video.episodes.last)!.episodeIdentity,
        'age:episode:num:2',
      );
      final refreshed = refreshSelectionFor(
        freshVideo: video,
        priorEpisode: prior,
        previousSelection: lower,
      )!;
      expect(refreshed.episodeIdentity, lower.episodeIdentity);
      expect(refreshed.playbackSource.url.queryParameters['url'], 'lower');
    },
  );

  test(
    'a higher-ranked line cannot substitute another segment with the same id',
    () {
      const lower = Episode(
        id: '1',
        name: '第1期（下）',
        url: 'https://cdn/lower.mp4',
        identity: 'episode:1',
      );
      const upper = Episode(
        id: '1',
        name: '第1期（上）',
        url: 'https://cdn/upper.m3u8',
        identity: 'episode:1',
      );
      const original = PlaybackLine(
        id: '0',
        name: 'A',
        identity: 'a',
        episodes: [lower],
      );
      const other = PlaybackLine(
        id: '1',
        name: 'B',
        identity: 'b',
        episodes: [upper],
      );
      const video = Video(
        id: '1',
        title: '节目',
        episodes: [lower],
        playbackLines: [original, other],
      );
      final selection = selectionFor(video, lower)!;
      expect(selection.playbackLineIdentity, 'a');
      expect(selection.episode, same(lower));
      expect(
        selectionFor(video.copyWith(playbackLines: [other]), lower),
        isNull,
      );
    },
  );

  test(
    'a preferred line with both episode 3 and its lower half keeps the original line',
    () {
      const original = Episode(
        id: '3',
        name: '第3集',
        url: 'https://a.example.com/play/3',
        identity: 'a:3',
      );
      const direct = Episode(
        id: '3',
        name: '第3集',
        url: 'https://b.example.com/3.m3u8',
        identity: 'b:3',
      );
      const lower = Episode(
        id: '4',
        name: '第3集下',
        url: 'https://b.example.com/lower.m3u8',
        identity: 'b:4',
      );
      const video = Video(
        id: '1',
        title: '节目',
        episodes: [original],
        playbackLines: [
          PlaybackLine(id: '0', name: 'A', identity: 'a', episodes: [original]),
          PlaybackLine(
            id: '1',
            name: 'B',
            identity: 'b',
            episodes: [direct, lower],
          ),
        ],
      );
      expect(preferredPlaybackLine(video)!.identity, 'b');
      final selected = selectionFor(video, original)!;
      expect(selected.playbackLineIdentity, 'a');
      expect(selected.episode, same(original));
      expect(playbackEpisodeFor(video, original), same(original));
    },
  );

  test(
    'duplicate identities require a unique full segment even after reordering',
    () {
      const lower = Episode(
        id: '1',
        name: '第1期（下）',
        url: 'https://cdn/lower.mp4',
        identity: 'episode:1',
      );
      const upper = Episode(
        id: '1',
        name: '第1期（上）',
        url: 'https://cdn/upper.mp4',
        identity: 'episode:1',
      );
      const duplicate = Episode(
        id: '1',
        name: '第1期 (下)',
        url: 'https://cdn/other.mp4',
        identity: 'episode:1',
      );
      Video listing(List<Episode> episodes) => Video(
        id: '1',
        title: '节目',
        episodes: episodes,
        playbackLines: [
          PlaybackLine(id: '0', name: 'A', identity: 'a', episodes: episodes),
        ],
      );
      final original = listing([upper, lower]);
      final selected = selectionFor(original, lower)!;
      expect(selected.episode, same(lower));
      expect(
        selected.episodeIdentity,
        isNot(selectionFor(original, upper)!.episodeIdentity),
      );
      final withDirect = original.copyWith(
        playbackLines: [
          ...original.playbackLines,
          const PlaybackLine(
            id: '1',
            name: 'm3u8',
            identity: 'b',
            episodes: [
              Episode(
                id: '1',
                name: '第1期（下）',
                url: 'https://cdn/lower.m3u8',
                identity: 'episode:1',
              ),
            ],
          ),
        ],
      );
      expect(selectionFor(withDirect, lower)!.playbackLineIdentity, 'a');
      expect(
        selectionFor(listing([duplicate, upper]), lower)!.episodeIdentity,
        selected.episodeIdentity,
      );
      expect(selectionFor(listing([upper, lower, duplicate]), lower), isNull);
      expect(indexOfEpisode([upper, lower, duplicate], lower), isNull);
      expect(
        refreshSelectionFor(
          freshVideo: listing([upper]),
          priorEpisode: lower,
          previousSelection: selected,
        ),
        isNull,
      );
    },
  );

  for (final prefix in ['olevod:episode:99:', 'age:episode:slot:']) {
    test(
      'named history does not follow a reused $prefix slot to a trailer',
      () {
        Episode slot(int position, String name) => Episode(
          id: '99:$position',
          name: name,
          url: 'https://cdn.example.com/$position.mp4',
          identity: '$prefix$position',
        );
        final prior = slot(1, '第1集');
        final trailer = slot(1, '预告片');
        final moved = slot(2, '第 1 集');
        final video = Video(id: '99', title: '节目', episodes: [trailer, moved]);
        expect(playbackEpisodeFor(video, prior), same(moved));
        expect(indexOfEpisode(video.episodes, prior), 1);
        for (final episodes in [
          [trailer],
          [slot(1, '第1集'), moved],
        ]) {
          final changed = video.copyWith(episodes: episodes);
          expect(playbackEpisodeFor(changed, prior), isNull);
          expect(indexOfEpisode(episodes, prior), isNull);
        }
      },
    );
  }

  test('stable history identity still takes priority after a rename', () {
    const prior = Episode(id: '1', name: '第1集', url: '', identity: 'first');
    const renamed = Episode(id: '7', name: '第一集', url: '', identity: 'first');
    const other = Episode(id: '1', name: '第1集', url: '', identity: 'another');
    const video = Video(id: '1', title: '节目', episodes: [other, renamed]);
    expect(playbackEpisodeFor(video, prior), same(renamed));
    expect(indexOfEpisode(video.episodes, prior), 1);
  });

  test(
    'legacy history cannot restore a removed segment by its reused number',
    () {
      const upper = Episode(
        id: '1',
        name: '第1集（上）',
        url: '',
        identity: 'age:episode:num:1',
      );
      const lower = Episode(
        id: '1',
        name: '第1集（下）',
        url: '',
        identity: 'age:episode:num:1',
      );
      const video = Video(id: '1', title: '节目', episodes: [upper]);
      expect(playbackEpisodeFor(video, lower), isNull);
      expect(indexOfEpisode(video.episodes, lower), isNull);
      expect(
        indexOfEpisode(
          video.episodes,
          const Episode(id: '1', name: '第1集下', url: ''),
        ),
        isNull,
      );
    },
  );

  test('MacCMS keeps conflicting URLs visible to the same-name check', () async {
    final client = MockClient(
      (_) async => http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'code': 1,
            'list': [
              {
                'vod_id': 7,
                'vod_name': '测试片',
                'vod_play_url':
                    r'第1集$https://cdn.example.com/one.m3u8#第1集$https://cdn.example.com/two.m3u8',
              },
            ],
          }),
        ),
        200,
      ),
    );
    addTearDown(client.close);
    final video = await MacCmsV10Adapter(client).resolvePlayback(
      _source,
      const VideoRef(sourceId: 'legacy', sourceVideoId: '7'),
    );
    expect(video.playbackLines.single.episodes, hasLength(2));
    expect(selectionFor(video, video.episodes.first), isNull);
  });

  test('missing displayed episode cannot match a renumbered playable id', () {
    const missing = Episode(id: '1', name: '第1集', url: '', identity: 'raw:0');
    const second = Episode(
      id: '1',
      name: '第2集',
      url: 'https://cdn/2.m3u8',
      identity: 'raw:1',
    );
    const video = Video(
      id: '1',
      title: 'Title',
      episodes: [missing, second],
      playbackLines: [
        PlaybackLine(
          id: '0',
          name: 'm3u8',
          identity: 'line:0',
          episodes: [second],
        ),
      ],
    );
    expect(playbackEpisodeFor(video, missing), isNull);
    expect(selectionFor(video, missing), isNull);
    expect(playbackEpisodeFor(video, second), same(second));
    expect(selectionFor(video, second)!.episode, same(second));
  });

  test('displayed metadata selects the same episode in the preferred line', () {
    const metadata = Episode(id: '2', name: '第2集', url: '', identity: 'old:2');
    const first = Episode(
      id: '2',
      name: '第1集',
      url: 'https://cdn/1.m3u8',
      identity: 'ep:1',
    );
    const second = Episode(
      id: '1',
      name: '第2集',
      url: 'https://cdn/2.m3u8',
      identity: 'ep:2',
    );
    const video = Video(
      id: '1',
      title: 'Title',
      episodes: [metadata],
      playbackLines: [
        PlaybackLine(
          id: '0',
          name: 'm3u8',
          identity: 'line:0',
          episodes: [first, second],
        ),
      ],
    );
    final selection = selectionFor(video, metadata)!;
    expect(selection.episode, same(second));
    expect(selection.playbackSource.url.toString(), second.url);
  });

  test('inferPlaybackFormat treats dotted media paths as final', () {
    expect(
      inferPlaybackFormat('https://cdn.example.com/a/1.m3u8'),
      PlaybackFormat.hls,
    );
    expect(
      inferPlaybackFormat('https://cdn.example.com/a/1.mp4'),
      PlaybackFormat.mp4,
    );
  });

  test('inferPlaybackFormat does not treat /m3u8/ directories as HLS', () {
    expect(
      inferPlaybackFormat('https://jx.example.com:8443/m3u8/?url=age_x'),
      PlaybackFormat.unknown,
    );
    expect(
      inferPlaybackFormat('https://cdn.example.com/hls/token'),
      PlaybackFormat.unknown,
    );
  });

  test('inferPlaybackFormat still honors m3u8 query tokens', () {
    expect(
      inferPlaybackFormat('https://play.example.com/token?format=m3u8'),
      PlaybackFormat.hls,
    );
  });

  test('adapter builds stable line and episode identities', () async {
    final adapter = MacCmsV10Adapter(
      MockClient(
        (request) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 1,
              'list': [
                {
                  'vod_id': 7,
                  'vod_name': '测试片',
                  'vod_play_from':
                      '线路A'
                      r'$$$'
                      '线路B',
                  'vod_play_url':
                      r'第1集$https://cdn.example.com/a/1.m3u8#第2集$https://cdn.example.com/a/2.m3u8'
                      r'$$$'
                      r'第1集$https://cdn2.example.com/b/1.m3u8',
                },
              ],
            }),
          ),
          200,
        ),
      ),
    );
    final video = await adapter.resolvePlayback(
      _source,
      const VideoRef(sourceId: 'legacy', sourceVideoId: '7'),
    );
    expect(video.playbackLines, hasLength(2));
    expect(video.playbackLines.first.identity, 'macv10:line:0:线路a');
    expect(video.playbackLines.last.identity, 'macv10:line:1:线路b');
    expect(
      video.playbackLines.first.episodes.first.identity,
      'macv10:episode:0:第1集',
    );
    expect(
      video.playbackLines.first.episodes.last.identity,
      'macv10:episode:1:第2集',
    );
    expect(video.episodes, same(video.playbackLines.first.episodes));
  });

  test(
    'selectionFor requires stable identities and chooses the default line',
    () {
      final video = Video(
        id: '7',
        title: '测试片',
        episodes: [
          const Episode(
            id: '1',
            name: '第1集',
            url: 'https://cdn.example.com/a/1.m3u8',
            identity: 'ep:1',
          ),
        ],
        playbackLines: [
          PlaybackLine(
            id: '0',
            name: '线路1',
            identity: 'line:0',
            episodes: [
              const Episode(
                id: '1',
                name: '第1集',
                url: 'https://cdn.example.com/a/1.m3u8',
                identity: 'ep:1',
              ),
            ],
          ),
        ],
      );
      final selection = selectionFor(video, video.episodes.first);
      expect(selection, isNotNull);
      expect(selection!.hasStableIdentity, isTrue);
      expect(selection.playbackLineIdentity, 'line:0');
      expect(selection.episodeIdentity, 'ep:1');
      expect(selection.playbackSource.format, PlaybackFormat.hls);
    },
  );

  test('selectionFor returns null when identities are missing', () {
    final video = Video(
      id: '7',
      title: '测试片',
      episodes: [const Episode(id: '1', name: '第1集', url: 'https://x/y.m3u8')],
      playbackLines: [
        PlaybackLine(
          id: '0',
          name: '线路1',
          episodes: [
            const Episode(id: '1', name: '第1集', url: 'https://x/y.m3u8'),
          ],
        ),
      ],
    );
    expect(selectionFor(video, video.episodes.first), isNull);
  });

  test('selection prefers a direct m3u8 line over an HTML wrapper', () {
    const wrapper = Episode(
      id: '1',
      name: '第1集',
      url: 'https://v.example.com/play/abc',
      identity: 'ep:1',
    );
    const direct = Episode(
      id: '1',
      name: '第1集',
      url: 'https://cdn.example.com/abc/index.m3u8',
      identity: 'ep:1',
    );
    final video = Video(
      id: '7',
      title: '测试片',
      episodes: const [wrapper],
      playbackLines: const [
        PlaybackLine(
          id: '0',
          name: 'gsyun',
          identity: 'line:wrapper',
          episodes: [wrapper],
        ),
        PlaybackLine(
          id: '1',
          name: 'gsm3u8',
          identity: 'line:m3u8',
          episodes: [direct],
        ),
      ],
    );

    final selection = selectionFor(video, wrapper)!;
    expect(selection.playbackLineIdentity, 'line:m3u8');
    expect(selection.playbackSource.url, Uri.parse(direct.url));
    expect(selection.playbackSource.format, PlaybackFormat.hls);
  });

  test('selectionFor matches the same episode identity across refresh', () {
    final line = PlaybackLine(
      id: '0',
      name: '线路1',
      identity: 'line:0',
      episodes: [
        const Episode(
          id: '1',
          name: '第1集',
          url: 'https://cdn.example.com/old/1.m3u8',
          identity: 'ep:1',
        ),
      ],
    );
    final staleEpisode = const Episode(
      id: '1',
      name: '第1集',
      url: 'https://cdn.example.com/old/1.m3u8',
      identity: 'ep:1',
    );
    final video = Video(
      id: '7',
      title: '测试片',
      episodes: line.episodes,
      playbackLines: [line],
    );
    final selection = selectionFor(video, staleEpisode);
    expect(selection!.episodeIdentity, 'ep:1');
    expect(selection.episode.url, 'https://cdn.example.com/old/1.m3u8');
  });

  test('refreshSelectionFor keeps the current line and uses its fresh URL', () {
    const previousEpisode = Episode(
      id: '1',
      name: '第1集',
      url: 'https://old.example.com/b/1.m3u8',
      identity: 'ep:1',
    );
    final previous = PlaybackSelection(
      sourceId: 'legacy',
      sourceVideoId: '7',
      title: '测试片',
      playbackLineIdentity: 'line:b',
      episodeIdentity: previousEpisode.identity,
      episode: previousEpisode,
      playbackSource: PlaybackSource(
        url: Uri.parse(previousEpisode.url),
        format: PlaybackFormat.hls,
      ),
    );
    const freshEpisode = Episode(
      id: '1',
      name: '第1集',
      url: 'https://fresh.example.com/b/1.m3u8',
      identity: 'ep:1',
    );
    final fresh = Video(
      id: '7',
      title: '测试片',
      sourceId: 'legacy',
      playbackLines: const [
        PlaybackLine(
          id: '0',
          name: 'm3u8',
          identity: 'line:a',
          episodes: [
            Episode(
              id: '1',
              name: '第1集',
              url: 'https://fresh.example.com/a/1.m3u8',
              identity: 'ep:1',
            ),
          ],
        ),
        PlaybackLine(
          id: '1',
          name: '备用线路',
          identity: 'line:b',
          episodes: [freshEpisode],
        ),
      ],
    );

    final refreshed = refreshSelectionFor(
      freshVideo: fresh,
      priorEpisode: previousEpisode,
      previousSelection: previous,
    );

    expect(refreshed, isNotNull);
    expect(refreshed!.playbackLineIdentity, 'line:b');
    expect(refreshed.episode, same(freshEpisode));
    expect(
      refreshed.playbackSource.url,
      Uri.parse('https://fresh.example.com/b/1.m3u8'),
    );
  });

  test(
    'refreshSelectionFor falls back by name only within the current line',
    () {
      const previousEpisode = Episode(
        id: 'old-id',
        name: '第2集',
        url: 'https://old.example.com/2.m3u8',
        identity: 'old-identity',
      );
      final previous = PlaybackSelection(
        sourceId: 'legacy',
        sourceVideoId: '7',
        title: '测试片',
        playbackLineIdentity: 'line:b',
        episodeIdentity: previousEpisode.identity,
        episode: previousEpisode,
        playbackSource: PlaybackSource(
          url: Uri.parse(previousEpisode.url),
          format: PlaybackFormat.hls,
        ),
      );
      const freshMatch = Episode(
        id: 'new-id',
        name: '第2集',
        url: 'https://fresh.example.com/b/2.m3u8',
        identity: 'new-identity',
      );
      final fresh = Video(
        id: '7',
        title: '测试片',
        sourceId: 'legacy',
        playbackLines: const [
          PlaybackLine(
            id: '0',
            name: '默认线路',
            identity: 'line:a',
            episodes: [
              Episode(
                id: 'old-id',
                name: '第2集',
                url: 'https://fresh.example.com/a/2.m3u8',
                identity: 'cross-line-identity',
              ),
            ],
          ),
          PlaybackLine(
            id: '1',
            name: '当前线路',
            identity: 'line:b',
            episodes: [freshMatch],
          ),
        ],
      );

      final refreshed = refreshSelectionFor(
        freshVideo: fresh,
        priorEpisode: previousEpisode,
        previousSelection: previous,
      );

      expect(refreshed, isNotNull);
      expect(refreshed!.playbackLineIdentity, 'line:b');
      expect(refreshed.episodeIdentity, 'new-identity');
      expect(refreshed.episode.url, 'https://fresh.example.com/b/2.m3u8');
    },
  );

  test(
    'refreshSelectionFor returns null when the previous line disappears',
    () {
      const previousEpisode = Episode(
        id: '1',
        name: '第1集',
        url: 'https://old.example.com/b/1.m3u8',
        identity: 'ep:1',
      );
      final previous = PlaybackSelection(
        sourceId: 'legacy',
        sourceVideoId: '7',
        title: '测试片',
        playbackLineIdentity: 'line:b',
        episodeIdentity: previousEpisode.identity,
        episode: previousEpisode,
        playbackSource: PlaybackSource(
          url: Uri.parse(previousEpisode.url),
          format: PlaybackFormat.hls,
        ),
      );
      final fresh = Video(
        id: '7',
        title: '测试片',
        sourceId: 'legacy',
        playbackLines: const [
          PlaybackLine(
            id: '0',
            name: '默认线路',
            identity: 'line:a',
            episodes: [
              Episode(
                id: '1',
                name: '第1集',
                url: 'https://fresh.example.com/a/1.m3u8',
                identity: 'ep:1',
              ),
            ],
          ),
        ],
      );

      expect(
        refreshSelectionFor(
          freshVideo: fresh,
          priorEpisode: previousEpisode,
          previousSelection: previous,
        ),
        isNull,
      );
    },
  );

  test(
    'refreshSelectionFor uses the fresh default line without a selection',
    () {
      const priorEpisode = Episode(
        id: '2',
        name: '第2集',
        url: 'https://old.example.com/2.m3u8',
        identity: 'old-identity',
      );
      const freshEpisode = Episode(
        id: '2',
        name: '第2集',
        url: 'https://fresh.example.com/2.m3u8',
        identity: 'fresh-identity',
      );
      final fresh = Video(
        id: '7',
        title: '测试片',
        sourceId: 'legacy',
        playbackLines: const [
          PlaybackLine(
            id: '0',
            name: '默认 m3u8',
            identity: 'line:default',
            episodes: [freshEpisode],
          ),
        ],
      );

      final refreshed = refreshSelectionFor(
        freshVideo: fresh,
        priorEpisode: priorEpisode,
      );

      expect(refreshed, isNotNull);
      expect(refreshed!.playbackLineIdentity, 'line:default');
      expect(refreshed.episode, same(freshEpisode));
      expect(refreshed.playbackSource.url, Uri.parse(freshEpisode.url));
    },
  );

  test('indexOfEpisode prefers identity then name then id', () {
    const episodes = [
      Episode(id: '1', name: '第1集', url: 'https://a/1', identity: 'ep:1'),
      Episode(id: '2', name: '第2集', url: 'https://a/2', identity: 'ep:2'),
      Episode(id: '3', name: '第3集', url: 'https://a/3', identity: 'ep:3'),
    ];
    expect(
      indexOfEpisode(
        episodes,
        const Episode(id: '9', name: '其他', url: '', identity: 'ep:2'),
      ),
      1,
    );
    expect(
      indexOfEpisode(
        episodes,
        const Episode(id: '9', name: '第3集', url: '', identity: 'missing'),
      ),
      2,
    );
    expect(
      indexOfEpisode(episodes, const Episode(id: '1', name: '其他', url: '')),
      0,
    );
    expect(
      indexOfEpisode(episodes, const Episode(id: 'x', name: '没有', url: '')),
      isNull,
    );
  });
}

final _source = VodSource(
  id: 'legacy',
  name: '测试源',
  baseUri: Uri.parse('https://test.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
);

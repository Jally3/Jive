import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/vod_source/adapters/age_adapter.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/video_feed.dart';
import 'package:jive/domain/vod_source.dart';

final _source = VodSource(
  id: 'demo05',
  name: '示例动画',
  baseUri: Uri.parse('https://catalog.example.invalid:9443'),
  adapterType: AgeAdapter.adapterTypeName,
  notification: '动画示例',
);

void main() {
  test('fetchCategories is local and does not hit the network', () async {
    var requests = 0;
    final adapter = AgeAdapter(
      MockClient((_) async {
        requests += 1;
        return http.Response('{}', 500);
      }),
    );
    final categories = await adapter.fetchCategories(_source);
    expect(requests, 0);
    expect(categories.map((item) => item.name), ['连载', '剧场版', 'WEB']);
  });

  test('fetchPage maps catalog query, totals and cards', () async {
    late Uri requestUri;
    final adapter = AgeAdapter(
      MockClient((request) async {
        requestUri = request.url;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'total': 64,
              'videos': [
                {'id': 42},
                {'id': 43, 'name': '   '},
                {
                  'id': 2026,
                  'name': '测试番',
                  'cover': 'https://cdn.example.com/a.jpg',
                  'uptodate': '第09集',
                  'type': 'TV',
                  'intro': '简介',
                },
              ],
            }),
          ),
          200,
        );
      }),
    );
    final page = await adapter.fetchPage(_source, page: 2, categoryId: 2);
    expect(requestUri.path, '/v2/catalog');
    expect(requestUri.queryParameters['page'], '2');
    expect(requestUri.queryParameters['status'], '连载');
    expect(page.total, 64);
    expect(page.pageCount, 2);
    expect(page.items.single.title, '测试番');
    expect(page.items.single.sourceId, 'demo05');
    expect(page.items.single.remarks, '第09集');
  });

  test('popular feed combines click ordering with category filters', () async {
    late Uri requestUri;
    final adapter = AgeAdapter(
      MockClient((request) async {
        requestUri = request.url;
        return http.Response.bytes(
          utf8.encode(jsonEncode({'total': 0, 'videos': <Object>[]})),
          200,
        );
      }),
    );

    await adapter.fetchFeedPage(
      _source,
      feed: VideoFeed.popular,
      categoryId: 3,
    );

    expect(requestUri.queryParameters['order'], 'click');
    expect(requestUri.queryParameters['genre'], '剧场版');
    expect(adapter.supportedFeeds(_source), {
      VideoFeed.updated,
      VideoFeed.popular,
    });
  });

  test('search uses totalPage and encodes the keyword', () async {
    late Uri requestUri;
    final adapter = AgeAdapter(
      MockClient((request) async {
        requestUri = request.url;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 200,
              'data': {
                'videos': [
                  {'id': 1, 'name': '转生骑士'},
                ],
                'total': 53,
                'totalPage': 3,
              },
            }),
          ),
          200,
        );
      }),
    );
    final page = await adapter.fetchPage(_source, keyword: '转生');
    expect(requestUri.path, '/v2/search');
    expect(requestUri.queryParameters['query'], '转生');
    expect(page.pageCount, 3);
    expect(page.total, 53);
    expect(page.items.single.title, '转生骑士');
  });

  test('resolvePlayback drops VIP lines and prefers line1', () async {
    final adapter = AgeAdapter(
      MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'player_jx': {'zj': 'https://jx.example.com/m3u8/?url='},
              'player_vip': 'xigua,qq',
              'player_label_arr': {
                'xigua': '西瓜',
                'line3': '线路三',
                'line1': '线路一',
              },
              'video': {
                'id': 9,
                'name': '连载番',
                'cover': 'https://cdn.example.com/a.jpg',
                'intro': '简介',
                'year': '2026',
                'area': '日本',
                'writer': '作者',
                'uptodate': '第02集',
                'playlists': {
                  'xigua': [
                    ['第01集', 'age_vip'],
                  ],
                  'line3': [
                    ['第01集', 'age_wj'],
                    ['第02集', 'age_wj2'],
                  ],
                  'line1': [
                    ['第01集', 'age_ff'],
                    ['第02集', 'age_ff2'],
                  ],
                },
              },
            }),
          ),
          200,
        ),
      ),
    );
    final detail = await adapter.fetchDetail(
      _source,
      const VideoRef(sourceId: 'demo05', sourceVideoId: '9'),
    );
    expect(detail.episodes, hasLength(2));
    expect(detail.episodes.first.url, isEmpty);
    expect(detail.year, '2026');

    final playable = await adapter.resolvePlayback(
      _source,
      const VideoRef(sourceId: 'demo05', sourceVideoId: '9'),
    );
    expect(playable.playbackLines.map((line) => line.name), ['线路一', '线路三']);
    expect(
      playable.episodes.first.url,
      'https://jx.example.com/m3u8/?url=age_ff',
    );
    expect(playable.episodes.first.identity, 'age:episode:num:1');
  });

  test('rejects missing details and empty non-VIP playlists', () async {
    Future<void> expectFailure(Object payload) async {
      final adapter = AgeAdapter(
        MockClient(
          (_) async =>
              http.Response.bytes(utf8.encode(jsonEncode(payload)), 200),
        ),
      );
      await expectLater(
        adapter.resolvePlayback(
          _source,
          const VideoRef(sourceId: 'demo05', sourceVideoId: '1'),
        ),
        throwsA(isA<VideoDataException>()),
      );
    }

    await expectFailure({'video': {}});
    await expectFailure({
      'player_vip': 'line1',
      'video': {
        'id': 1,
        'name': '只有VIP',
        'playlists': {
          'line1': [
            ['第01集', 'age_x'],
          ],
        },
      },
    });
  });
}

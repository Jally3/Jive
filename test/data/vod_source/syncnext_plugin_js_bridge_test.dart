import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/adapters/syncnext_plugin_adapter.dart';
import 'package:jive/data/vod_source/adapters/syncnext_plugin_models.dart';
import 'package:jive/data/vod_source/adapters/syncnext_plugin_runtime.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/domain/vod_source.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'cancelled catalog work stays cancelled when a busy JS session drains',
    () async {
      final urls = <String>[];
      final ready = Completer<void>();
      final response = Completer<http.Response>();
      final client = MockClient((request) async {
        urls.add(request.url.path);
        if (!ready.isCompleted) ready.complete();
        return response.future;
      });
      final session = await JsPluginSession.fromBundle(
        client: client,
        bundle: SyncnextPluginBundle(
          config: SyncnextPluginConfig.fromJson({
            'name': 'test',
            'host': 'https://site.test',
            'files': ['app.js'],
            'pages': [
              {
                'title': 'test',
                'key': 'index',
                'url': 'https://site.test/catalog',
                'javascript': 'load',
              },
            ],
          }),
          scripts: [
            (
              name: 'app.js',
              source: r'''
        function load(url) {
          $http.fetch({url: url}).then(function () { $next.toMedias("[]"); });
        }
      ''',
            ),
          ],
        ),
      );
      addTearDown(session.dispose);
      final adapter = SyncnextPluginAdapter(
        client,
        sessionFactory: ({required client, required pluginConfigUri}) async =>
            session,
      );
      final health = SourceHealthService();
      addTearDown(health.dispose);
      final repo = VideoRepositoryImpl(
        adapterResolver: (_) => adapter,
        healthService: health,
      );
      addTearDown(repo.dispose);
      final source = VodSource(
        id: 'test',
        name: 'test',
        baseUri: Uri.https('site.test'),
        adapterType: adapter.adapterType,
        pluginConfigUri: Uri.https('site.test', 'config.json'),
      );
      await adapter.fetchCategories(source);
      final busy = session.invoke('load', url: 'https://site.test/busy');
      await ready.future;
      final stop = Completer<void>();
      var dispatches = 0;
      final pending = repo.fetchPageWithHealth(
        source,
        abortTrigger: stop.future,
        timedOut: () => true,
        onDispatch: () => dispatches++,
      );
      await Future<void>.delayed(Duration.zero);
      stop.complete();
      await expectLater(pending, throwsA(isA<http.RequestAbortedException>()));
      response.complete(http.Response('done', 200));
      await busy;
      await session.invoke('load', url: 'https://site.test/after');
      expect(urls, ['/busy', '/after']);
      expect(dispatches, 0);
      expect(
        health.stateFor(source, SourceCapability.list).samples.single.outcome,
        SourceHealthOutcome.neutral,
      );
    },
    skip: !(Platform.isMacOS || Platform.isIOS),
  );

  test(
    'js http fetch delivers html without going through Promise evaluate',
    () async {
      final client = MockClient((request) async {
        expect(request.url.host, 'html.example.invalid');
        return http.Response.bytes(
          utf8.encode(
            '<a class="module-poster-item module-item" href="/d/1/" title="男生女生向前冲">'
            '<img data-original="https://cdn.example.com/a.jpg">'
            '</a>',
          ),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });

      final session = await JsPluginSession.fromBundle(
        client: client,
        bundle: SyncnextPluginBundle(
          config: SyncnextPluginConfig.fromJson({
            'name': '示例站点乙',
            'host': 'https://html.example.invalid',
            'files': ['app.js'],
            'pages': [
              {
                'key': 'index',
                'title': '今日更新',
                'url': 'https://html.example.invalid/label/new/',
                'javascript': 'buildMedias',
              },
            ],
            'episodes': {'javascript': 'Episodes'},
            'player': {'javascript': 'Player'},
          }),
          scripts: [
            (
              name: 'app.js',
              source: r'''
function buildMedias(inputURL) {
  $http.fetch({ url: inputURL, method: "GET" }).then(function (res) {
    var ok = res && res.statusCode === 200 && String(res.body).indexOf("module-poster-item") >= 0;
    $next.toMedias(JSON.stringify([{
      id: "https://html.example.invalid/d/1/",
      title: ok ? "男生女生向前冲" : "missing",
      coverURLString: "https://cdn.example.com/a.jpg",
      descriptionText: String(res.statusCode),
      detailURLString: "https://html.example.invalid/d/1/"
    }]));
  }).catch(function (error) {
    $next.emptyView(String(error || "fetch failed"));
  });
}
''',
            ),
          ],
        ),
      );
      addTearDown(session.dispose);

      final result = await session
          .invoke(
            'buildMedias',
            url: 'https://html.example.invalid/label/new/',
            timeout: const Duration(seconds: 8),
          )
          .timeout(const Duration(seconds: 10));

      expect(result.isEmptyView, isFalse, reason: '${result.payload}');
      expect(result.isMedias, isTrue);
      final decoded = decodePluginJson(result.payload);
      expect(decoded, isA<List>());
      expect((decoded as List).first['title'], '男生女生向前冲');
    },
    skip: !(Platform.isMacOS || Platform.isIOS),
  );
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/vod_source/vod_source_config.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jive/domain/vod_settings.dart';

const _remoteJson = '''
{
  "sources": [
    {
      "id": "remote-b",
      "name": "远端B",
      "baseUri": "https://b.example.com/api.php/provide/vod",
      "adapterType": "mac_cms_v10",
      "priority": 2
    },
    {
      "id": "remote-a",
      "name": "远端A",
      "baseUri": "https://a.example.com/api.php/provide/vod",
      "adapterType": "mac_cms_v10",
      "priority": 1
    },
    {
      "id": "remote-http",
      "name": "明文源",
      "baseUri": "http://c.example.com/api.php/provide/vod",
      "adapterType": "mac_cms_v10",
      "priority": 3
    }
  ]
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'no configured catalog skips HTTP and leaves fallback available',
    () async {
      final original = VodSettings.current;
      addTearDown(() => VodSettings.current = original);
      VodSettings.current = VodSettings.fromJson('{}');
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response('failed', 500);
      });
      await VodSourceConfig().load(client: client);
      expect(requests, 0);
    },
  );

  test('loads and sorts remote sources, filtering non-HTTPS ones', () async {
    final client = MockClient(
      (request) async => http.Response.bytes(utf8.encode(_remoteJson), 200),
    );
    final sources = await VodSourceConfig().load(client: client);
    expect(sources.map((s) => s.id), ['remote-a', 'remote-b']);
  });

  test('retains remote entries which are listed but default off', () async {
    final raw = jsonEncode({
      'sources': [
        {'id': 'demo15', 'baseUri': 'https://example.com', 'enabled': false},
      ],
    });
    final sources = await VodSourceConfig().load(
      client: MockClient((_) async => http.Response(raw, 200)),
    );
    expect(sources.single.id, 'demo15');
    expect(sources.single.enabled, isFalse);
  });

  test('uses the last successful remote config when remote fails', () async {
    final preferences = await SharedPreferences.getInstance();
    final config = VodSourceConfig(preferences: preferences);
    final successfulClient = MockClient(
      (request) async => http.Response.bytes(utf8.encode(_remoteJson), 200),
    );
    await config.load(client: successfulClient);

    final failingClient = MockClient(
      (request) async => http.Response('oops', 500),
    );
    final sources = await config.load(client: failingClient);

    expect(sources.map((s) => s.id), ['remote-a', 'remote-b']);
  });

  test(
    'does not replace the last successful cache with an empty remote',
    () async {
      final preferences = await SharedPreferences.getInstance();
      final config = VodSourceConfig(preferences: preferences);
      final successfulClient = MockClient(
        (request) async => http.Response.bytes(utf8.encode(_remoteJson), 200),
      );
      await config.load(client: successfulClient);

      final emptyClient = MockClient(
        (request) async => http.Response('{"sources": []}', 200),
      );
      final sources = await config.load(client: emptyClient);

      expect(sources.map((s) => s.id), ['remote-a', 'remote-b']);
      await Future<void>.delayed(Duration.zero);
      expect(
        preferences.getString('vod_source_config_remote_cache'),
        _remoteJson,
      );
    },
  );

  test('isolates malformed entries in remote and cached config', () async {
    final raw = jsonEncode({
      'sources': [
        {'id': 'broken', 'baseUri': 'https://[invalid'},
        {'id': 'valid', 'baseUri': 'https://example.com'},
        42,
      ],
    });
    final config = VodSourceConfig();
    expect(
      (await config.load(
        client: MockClient((_) async => http.Response(raw, 200)),
      )).map((source) => source.id),
      ['valid'],
    );
    expect(
      (await config.load(
        client: MockClient((_) async => http.Response('', 500)),
      )).map((source) => source.id),
      ['valid'],
    );
  });

  test(
    'cached startup does not wait for remote and saves refresh for next launch',
    () async {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        'vod_source_config_remote_cache',
        _remoteJson,
      );
      final response = Completer<http.Response>();
      final requested = Completer<void>();
      final client = MockClient((_) {
        requested.complete();
        return response.future;
      });
      final config = VodSourceConfig(preferences: preferences);
      final cached = await config.load(client: client);
      expect(cached.map((source) => source.id), ['remote-a', 'remote-b']);
      await requested.future;
      expect(response.isCompleted, isFalse);
      response.complete(
        http.Response.bytes(
          utf8.encode(_remoteJson.replaceAll('remote-a', 'new-a')),
          200,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        preferences.getString('vod_source_config_remote_cache'),
        contains('new-a'),
      );
      // The active snapshot stays unchanged while the next launch uses the refresh.
      expect(cached.first.id, 'remote-a');
      final next = await config.load(
        client: MockClient((_) async => http.Response('', 500)),
      );
      expect(next.first.id, 'new-a');
      await Future<void>.delayed(Duration.zero);
      expect(
        preferences.getString('vod_source_config_remote_cache'),
        contains('new-a'),
      );
    },
  );

  test('returns empty on first launch when remote fails', () async {
    final client = MockClient((request) async => http.Response('oops', 500));
    final sources = await VodSourceConfig().load(client: client);
    expect(sources, isEmpty);
  });

  test('returns empty on first launch when remote is empty', () async {
    final client = MockClient(
      (request) async => http.Response('{"sources": []}', 200),
    );
    final sources = await VodSourceConfig().load(client: client);
    expect(sources, isEmpty);
  });

  test('returns empty on first launch when remote throws', () async {
    final client = MockClient((request) async => throw Exception('network'));
    final sources = await VodSourceConfig().load(client: client);
    expect(sources, isEmpty);
  });
}

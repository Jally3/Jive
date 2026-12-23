import 'dart:typed_data';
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
    // Exercise the asset fallback without depending on a private catalog.
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      if (message == null ||
          utf8.decode(Uint8List.sublistView(message)) !=
              'config/vod_sources.json') {
        return null;
      }
      final raw = jsonEncode({
        'sources': [
          for (final id in [
            'demo05',
            'demo13',
            'demo26',
            'demo25',
            'demo36',
            'demo35',
            'demo22',
            'demo14',
          ])
            {
              'id': id,
              'baseUri': 'https://$id.example.invalid',
              'adapterType': id == 'demo05'
                  ? 'age_v2'
                  : id == 'demo26'
                  ? 'olevod_v1'
                  : 'syncnext_plugin',
              'pluginConfigUri':
                  'https://plugins.example.invalid/$id/config.json',
            },
        ],
      });
      return ByteData.sublistView(utf8.encode(raw));
    });
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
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
    },
  );

  test('falls back to the bundled asset when remote fails', () async {
    final client = MockClient((request) async => http.Response('oops', 500));
    final sources = await VodSourceConfig().load(client: client);
    expect(sources, isNotEmpty);
  });

  test('falls back to the bundled asset when remote is empty', () async {
    final client = MockClient(
      (request) async => http.Response('{"sources": []}', 200),
    );
    final sources = await VodSourceConfig().load(client: client);
    expect(sources, isNotEmpty);
  });

  test('falls back to the bundled asset when remote throws', () async {
    final client = MockClient((request) async => throw Exception('network'));
    final sources = await VodSourceConfig().load(client: client);
    expect(sources, isNotEmpty);
  });

  test('forceLocalAsset is off so startup prefers remote config', () {
    expect(VodSourceConfig.forceLocalAsset, isFalse);
  });

  test('bundled asset supports different adapter types as fallback', () async {
    final client = MockClient((request) async => http.Response('oops', 500));
    final sources = await VodSourceConfig().load(client: client);
    expect(sources.map((s) => s.id), contains('demo05'));
    expect(
      sources.map((s) => s.id),
      containsAll([
        'demo13',
        'demo26',
        'demo25',
        'demo36',
        'demo35',
        'demo22',
        'demo14',
      ]),
    );
    expect(
      sources.firstWhere((s) => s.id == 'demo14').adapterType,
      'syncnext_plugin',
    );
  });
}

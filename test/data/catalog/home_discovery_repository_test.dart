import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jive/data/catalog/home_discovery_repository.dart';
import '../../fixtures/home_discovery_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'cache first, daily ETag validation and 304 preserves source time',
    () async {
      var now = DateTime.utc(2026, 11, 13, 2);
      var calls = 0;
      final client = MockClient((request) async {
        expect(
          request.url.toString(),
          'https://hey-rickytse.com/api/home/v1/discovery',
        );
        calls++;
        if (calls == 1) {
          return http.Response(
            jsonEncode(discoveryFixture()),
            200,
            headers: {
              'etag': 'W/"r1"',
              'content-type': 'application/json; charset=utf-8',
            },
          );
        }
        expect(request.headers['If-None-Match'], 'W/"r1"');
        return http.Response('', 304);
      });
      final prefs = await SharedPreferences.getInstance();
      final repo = HomeDiscoveryRepository(
        client: client,
        preferences: prefs,
        clock: () => now,
      );
      final initial = (await repo.fetch())!;
      await repo.revalidate();
      expect(calls, 1);
      now = now.add(const Duration(days: 1));
      final reopened = HomeDiscoveryRepository(
        client: client,
        preferences: prefs,
        clock: () => now,
      );
      expect((await reopened.fetch())!.revision, 'r1');
      expect(calls, 1);
      final validated = (await reopened.revalidate())!;
      expect(calls, 2);
      expect(validated.generatedAt, initial.generatedAt);
      expect(
        validated.categories['movie']!.listFetchedAt,
        initial.categories['movie']!.listFetchedAt,
      );
      expect(
        jsonDecode(
          prefs.getString(HomeDiscoveryRepository.cacheKey)!,
        )['validatedAt'],
        now.toIso8601String(),
      );
    },
  );
  test(
    'concurrent validation has one request and offline cache expires locally',
    () async {
      final response = Completer<http.Response>();
      var calls = 0;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        HomeDiscoveryRepository.cacheKey,
        jsonEncode({
          'bundle': discoveryFixture(),
          'etag': 'r1',
          'validatedAt': '2026-11-13T00:00:00Z',
        }),
      );
      final repo = HomeDiscoveryRepository(
        client: MockClient((_) {
          calls++;
          return response.future;
        }),
        preferences: prefs,
        clock: () => DateTime.utc(2026, 11, 21),
      );
      expect(
        (await repo.fetch())!.visibleAt(DateTime.utc(2026, 11, 21)).banners,
        isEmpty,
      );
      final first = repo.revalidate();
      final second = repo.revalidate();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      response.complete(http.Response('', 503));
      expect((await first)!.revision, 'r1');
      expect((await second)!.revision, 'r1');
    },
  );
  test(
    '503 without cache returns null and corrupt response keeps old bundle',
    () async {
      final repo = HomeDiscoveryRepository(
        client: MockClient((_) async => http.Response('', 503)),
      );
      expect(await repo.fetch(), isNull);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        HomeDiscoveryRepository.cacheKey,
        jsonEncode({'bundle': discoveryFixture(), 'etag': 'r1'}),
      );
      final cached = HomeDiscoveryRepository(
        client: MockClient(
          (_) async => http.Response('{"schemaVersion":2}', 200),
        ),
        preferences: prefs,
      );
      expect((await cached.fetch(forceRefresh: true))!.revision, 'r1');
    },
  );
}

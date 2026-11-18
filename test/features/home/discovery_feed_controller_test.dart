import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jive/data/catalog/home_discovery_repository.dart';
import 'package:jive/domain/home_discovery.dart';
import 'package:jive/features/home/controllers/discovery_feed_controller.dart';
import '../../fixtures/home_discovery_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'loads metadata without VOD and keeps independent scope order',
    () async {
      SharedPreferences.setMockInitialValues({});
      var calls = 0;
      final c = DiscoveryFeedController(
        HomeDiscoveryRepository(
          client: MockClient((request) async {
            calls++;
            expect(request.url.path, '/api/home/v1/discovery');
            return http.Response(
              jsonEncode(discoveryFixture()),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        ),
        clock: () => DateTime.utc(2026, 11, 13),
      );
      addTearDown(c.dispose);
      await c.load();
      expect(calls, 1);
      expect(c.visibleItems.map((e) => e.id), ['douban:1', 'douban:2']);
      c.selectScope(DiscoveryScope.movie);
      expect(c.visibleItems.single.id, 'douban:2');
    },
  );
  testWidgets('local expiry updates both list and banners without network', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    var now = DateTime.utc(2026, 11, 19, 23, 59, 59);
    final c = DiscoveryFeedController(
      HomeDiscoveryRepository(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode(discoveryFixture()),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      ),
      clock: () => now,
    );
    await c.load();
    var notifications = 0;
    c.addListener(() => notifications++);
    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(c.visibleItems, isEmpty);
    expect(c.view!.banners, isEmpty);
    expect(notifications, greaterThan(0));
    c.dispose();
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:jive/domain/vod_settings.dart';

void main() {
  test('empty settings have no remote catalog or source policies', () {
    final settings = VodSettings.fromJson('{}');
    expect(settings.catalogUrl, isEmpty);
    expect(settings.profiles, isEmpty);
    expect(settings.retiredIds, isEmpty);
    expect(settings.limitedSearchId, isNull);
    expect(settings.legacyId, 'legacy');
  });

  test(
    'reads independent deployment settings and preserves resolver templates',
    () {
      final settings = VodSettings.fromJson('''{
      "catalogUrl":"https://catalog.example.invalid/sources.json",
      "resolver":"https://player.example.invalid/?url=",
      "lineOrder":["b","a"],
      "legacyId":"previous",
      "profiles":{"first":"restricted"},
      "retiredIds":["old"]
    }''');
      expect(
        settings.catalogUrl,
        'https://catalog.example.invalid/sources.json',
      );
      expect(settings.resolver, 'https://player.example.invalid/?url=');
      expect(settings.lineOrder, ['b', 'a']);
      expect(settings.legacyId, 'previous');
      expect(settings.profiles['first'], 'restricted');
      expect(settings.retiredIds, contains('old'));
    },
  );

  test('rejects insecure or malformed endpoints', () {
    for (final url in [
      'http://example.invalid',
      'https://',
      'https://user@example.invalid',
    ]) {
      expect(
        () => VodSettings.fromJson('{"catalogUrl":"$url"}'),
        throwsFormatException,
      );
    }
  });
}

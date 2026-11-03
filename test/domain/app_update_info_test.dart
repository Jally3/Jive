import 'package:flutter_test/flutter_test.dart';
import 'package:jive/domain/app_update_info.dart';

void main() {
  test('parses optional integrity metadata and rejects malformed values', () {
    final manifest = <String, Object?>{
      'latestVersionName': '1.2.0',
      'apkUrl': 'https://example.com/app.apk',
      'apkSha256': 'A' * 64,
      'apkSizeBytes': 1234,
    };
    final update = AppUpdateInfo.tryParse(manifest)!;
    expect(update.apkSha256, 'a' * 64);
    expect(update.apkSizeBytes, 1234);
    for (final invalid in ['', 'abc', null, 12]) {
      expect(
        AppUpdateInfo.tryParse({...manifest, 'apkSha256': invalid}),
        isNull,
      );
    }
    for (final invalid in [0, -1, '1234', 1.5, null]) {
      expect(
        AppUpdateInfo.tryParse({...manifest, 'apkSizeBytes': invalid}),
        isNull,
      );
    }
    final legacy = AppUpdateInfo.tryParse({
      'versionName': '1.2.0',
      'apkUrl': 'https://example.com/app.apk',
    })!;
    expect(legacy.apkSha256, isNull);
    expect(legacy.apkSizeBytes, isNull);
  });
  test('parses a valid version manifest', () {
    final update = AppUpdateInfo.tryParse({
      'latestVersionName': '1.0.14',
      'apkUrl': 'https://download.example.com/jive.apk',
      'updatePromptEnabled': false,
      'releaseNotes': [' Fix playback ', '', 42, 'TV controls'],
    });

    expect(update, isNotNull);
    expect(update!.versionName, '1.0.14');
    expect(update.apkUrl.host, 'download.example.com');
    expect(update.updatePromptEnabled, isFalse);
    expect(update.releaseNotes, ['Fix playback', 'TV controls']);
  });

  test('accepts the legacy versionName key and defaults prompt to enabled', () {
    final update = AppUpdateInfo.tryParse({
      'versionName': '1.0.15',
      'apkUrl': 'https://download.example.com/jive.apk',
    });

    expect(update?.versionName, '1.0.15');
    expect(update?.updatePromptEnabled, isTrue);
  });

  test('defaults a non-boolean prompt flag to enabled', () {
    final update = AppUpdateInfo.tryParse({
      'latestVersionName': '1.0.15',
      'apkUrl': 'https://download.example.com/jive.apk',
      'updatePromptEnabled': 'false',
    });

    expect(update?.updatePromptEnabled, isTrue);
  });

  test('rejects invalid or insecure manifests', () {
    expect(AppUpdateInfo.tryParse(null), isNull);
    expect(
      AppUpdateInfo.tryParse({
        'latestVersionName': '1.0.14',
        'apkUrl': 'http://download.example.com/jive.apk',
      }),
      isNull,
    );
    expect(
      AppUpdateInfo.tryParse({
        'latestVersionName': 'not-a-version',
        'apkUrl': 'https://download.example.com/jive.apk',
      }),
      isNull,
    );
  });

  test('compares version names by numeric segments', () {
    expect(compareVersionNames('1.0.14', '1.0.13'), 1);
    expect(compareVersionNames('1.10.0', '1.9.9'), 1);
    expect(compareVersionNames('1.0', '1.0.0'), 0);
    expect(compareVersionNames('v2.0.0+8', '1.99.99+100'), 1);
  });

  test('orders pre-release versions before stable versions', () {
    expect(compareVersionNames('1.0.0-beta.2', '1.0.0-beta.1'), 1);
    expect(compareVersionNames('1.0.0', '1.0.0-rc.1'), 1);
    expect(compareVersionNames('invalid', '1.0.0'), isNull);
  });
}

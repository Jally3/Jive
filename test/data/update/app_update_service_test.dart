import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/update/app_update_service.dart';
import 'package:jive/domain/app_update_info.dart';

void main() {
  final manifestUri = Uri.parse('https://example.com/version.json');
  test(
    'browser fallback uses the public Pgyer page instead of a transient download',
    () async {
      Uri? opened;
      final service = AppUpdateService(
        openExternalUrl: (uri) async {
          opened = uri;
          return true;
        },
      );
      final update = AppUpdateInfo(
        versionName: '1.1.7',
        updatePromptEnabled: true,
        apkUrl: Uri.parse(
          'https://hey-rickytse.com/api/updates/v1/download/${'a' * 32}',
        ),
        downloadPageUrl: Uri.parse('https://www.pgyer.com/jive-android'),
      );
      expect(await service.openDownload(update), isTrue);
      expect(opened.toString(), 'https://www.pgyer.com/jive-android');
    },
  );

  test(
    'manual failures are distinguishable while automatic checks stay silent',
    () async {
      for (final response in [
        http.Response('unavailable', 503),
        http.Response('invalid json', 200),
      ]) {
        final service = AppUpdateService(
          manifestUri: manifestUri,
          currentVersionName: () async => '1.1.7',
          client: MockClient((_) async => response),
        );
        expect(await service.checkForUpdate(), isNull);
        await expectLater(
          service.checkForUpdate(reportErrors: true),
          throwsA(isA<AppUpdateCheckException>()),
        );
      }
      final offline = AppUpdateService(
        manifestUri: manifestUri,
        currentVersionName: () async => '1.1.7',
        client: MockClient((_) async => throw Exception('offline')),
      );
      await expectLater(
        offline.checkForUpdate(reportErrors: true),
        throwsA(isA<AppUpdateCheckException>()),
      );
    },
  );

  test('returns an update when remote version name is newer', () async {
    final service = AppUpdateService(
      manifestUri: manifestUri,
      currentVersionName: () async => '1.0.13',
      client: MockClient(
        (_) async => http.Response('''{
            "latestVersionCode": 1,
            "latestVersionName": "1.0.14",
            "apkUrl": "https://example.com/jive.apk",
            "releaseNotes": ["Fix playback"]
          }''', 200),
      ),
    );

    final update = await service.checkForUpdate();

    expect(update?.versionName, '1.0.14');
    expect(update?.releaseNotes, ['Fix playback']);
  });

  test('returns null when current version is up to date', () async {
    final service = AppUpdateService(
      manifestUri: manifestUri,
      currentVersionName: () async => '1.0.14',
      client: MockClient(
        (_) async => http.Response('''{
            "latestVersionName": "1.0.14",
            "apkUrl": "https://example.com/jive.apk"
          }''', 200),
      ),
    );

    expect(await service.checkForUpdate(), isNull);
  });

  test('returns null when update prompts are explicitly disabled', () async {
    final service = AppUpdateService(
      manifestUri: manifestUri,
      currentVersionName: () async => '1.0.13',
      client: MockClient(
        (_) async => http.Response('''{
            "latestVersionName": "1.0.14",
            "apkUrl": "https://example.com/jive.apk",
            "updatePromptEnabled": false
          }''', 200),
      ),
    );

    expect(await service.checkForUpdate(), isNull);
  });

  test('uses version name and ignores APK build number fields', () async {
    final service = AppUpdateService(
      manifestUri: manifestUri,
      currentVersionName: () async => '2.0.0',
      client: MockClient(
        (_) async => http.Response('''{
            "latestVersionCode": 999999,
            "latestVersionName": "1.9.9",
            "apkUrl": "https://example.com/jive.apk"
          }''', 200),
      ),
    );

    expect(await service.checkForUpdate(), isNull);
  });

  test('network and invalid response failures degrade to no update', () async {
    final failingService = AppUpdateService(
      manifestUri: manifestUri,
      currentVersionName: () async => '1.0.13',
      client: MockClient((_) async => throw Exception('offline')),
    );
    final invalidService = AppUpdateService(
      manifestUri: manifestUri,
      currentVersionName: () async => '1.0.13',
      client: MockClient((_) async => http.Response('not json', 200)),
    );

    expect(await failingService.checkForUpdate(), isNull);
    expect(await invalidService.checkForUpdate(), isNull);
  });

  test('opens a valid APK URL with the injected external launcher', () async {
    Uri? openedUri;
    final service = AppUpdateService(
      openExternalUrl: (uri) async {
        openedUri = uri;
        return true;
      },
    );
    final update = AppUpdateInfo(
      versionName: '1.0.14',
      apkUrl: Uri.parse('https://example.com/jive.apk'),
      updatePromptEnabled: true,
    );

    expect(await service.openDownload(update), isTrue);
    expect(openedUri, update.apkUrl);
  });
}

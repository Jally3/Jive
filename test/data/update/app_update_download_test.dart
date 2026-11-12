import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/update/app_update_download.dart';
import 'package:jive/data/update/app_update_installer.dart';
import 'package:jive/data/update/pgyer_public_download.dart';
import 'package:jive/domain/app_update_info.dart';

class FakeInstaller implements AppUpdateInstaller {
  FakeInstaller(this.directory);
  final Directory directory;
  final validations = <String>[];
  final installations = <String>[];
  bool allowed = true;
  bool reject = false;
  int settingsCalls = 0;
  Completer<UpdateInstallResult>? pendingInstall;
  int cancelledInstallations = 0;
  @override
  Future<String> prepareDirectory() async => directory.path;
  @override
  Future<void> validate(String path, AppUpdateInfo update) async {
    validations.add(path);
    if (reject) throw const UpdateDownloadException('安装包签名不匹配');
  }

  @override
  Future<UpdateInstallResult> install(String path, AppUpdateInfo update) async {
    installations.add(path);
    if (pendingInstall != null) return pendingInstall!.future;
    return allowed
        ? UpdateInstallResult.opened
        : UpdateInstallResult.permissionRequired;
  }

  @override
  Future<void> openSettings() async {
    settingsCalls++;
  }

  @override
  Future<void> cancelInstall() async {
    cancelledInstallations++;
  }
}

AppUpdateInfo update({String? hash, int? size}) => AppUpdateInfo(
  versionName: '1.2.0',
  apkUrl: Uri.parse('https://example.com/app.apk'),
  updatePromptEnabled: true,
  apkSha256: hash,
  apkSizeBytes: size,
);

class _PublicPage implements PgyerPublicDownload {
  final result = Completer<ResolvedApkDownload?>();
  int calls = 0, cancels = 0;
  @override
  Future<ResolvedApkDownload?> resolve(Uri page) {
    calls++;
    return result.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}

void main() {
  late Directory directory;
  late FakeInstaller installer;
  late AppUpdateDownload download;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('jive-update-test-');
    installer = FakeInstaller(directory);
  });
  tearDown(() async {
    download.dispose();
    // dispose cancels outstanding work asynchronously.
    await Future<void>.delayed(Duration.zero);
    if (await directory.exists()) await directory.delete(recursive: true);
  });
  AppUpdateDownload create({
    http.Client Function()? client,
    AppUpdateInfo? info,
    Duration timeout = const Duration(seconds: 30),
    PgyerPublicDownload? publicPage,
  }) => download = AppUpdateDownload(
    update: info ?? update(),
    installer: installer,
    clientFactory:
        client ??
        () => MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
    timeout: timeout,
    publicPage: publicPage,
  );

  AppUpdateInfo publicUpdate() => AppUpdateInfo(
    versionName: '1.1.7',
    updatePromptEnabled: true,
    apkUrl: Uri.parse('https://example.com/legacy.apk'),
    apkSizeBytes: 3,
    downloadMode: AppUpdateDownloadMode.pgyerPage,
    downloadPageUrl: Uri.parse('https://www.pgyer.com/${'a' * 32}'),
  );

  AppUpdateInfo apiUpdate() => AppUpdateInfo(
    versionName: '1.1.7',
    apkUrl: Uri.parse('https://example.com/legacy.apk'),
    updatePromptEnabled: true,
    downloadMode: AppUpdateDownloadMode.pgyerPage,
    downloadPageUrl: Uri.parse('https://www.pgyer.com/${'a' * 32}'),
    pgyerApiKey: 'test-account-key',
    apkSizeBytes: 3,
  );

  test(
    'phone resolves install API without a page and keeps key off CDN',
    () async {
      final page = _PublicPage();
      final requests = <http.Request>[];
      create(
        info: apiUpdate(),
        publicPage: page,
        client: () => MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/apiv2/app/install') {
            expect(request.url.host, 'www.pgyer.com');
            expect(request.url.queryParameters['_api_key'], 'test-account-key');
            expect(request.url.queryParameters['buildKey'], 'a' * 32);
            expect(request.followRedirects, isFalse);
            expect(request.headers['user-agent'], contains('Android'));
            return http.Response(
              '',
              302,
              headers: {
                'location': 'https://oss.pgyer.com/app.apk?auth_key=temporary',
              },
            );
          }
          expect(request.url.host, 'oss.pgyer.com');
          expect(request.url.toString(), isNot(contains('test-account-key')));
          expect(
            request.headers.values.join(),
            isNot(contains('test-account-key')),
          );
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      await download.start();
      expect(download.stage, UpdateDownloadStage.ready);
      expect(page.calls, 0);
      expect(requests.length, 2);
      expect(installer.validations.length, 1);
      expect(installer.installations, isEmpty);
    },
  );

  test(
    'API failure retries by resolving again and does not display upstream secrets',
    () async {
      var calls = 0;
      create(
        info: apiUpdate(),
        client: () => MockClient((request) async {
          if (request.url.host == 'www.pgyer.com') {
            calls++;
            if (calls == 1) {
              return http.Response(
                '{"code":1055,"message":"test-account-key"}',
                200,
              );
            }
            return http.Response(
              '',
              302,
              headers: {'location': 'https://oss.pgyer.com/app.apk'},
            );
          }
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      await download.start();
      expect(download.stage, UpdateDownloadStage.failed);
      expect(download.message, isNot(contains('test-account-key')));
      await download.start();
      expect(calls, 2);
      expect(download.stage, UpdateDownloadStage.ready);
    },
  );

  test('cancel during install API lookup ignores late CDN result', () async {
    final response = Completer<http.Response>();
    var calls = 0;
    create(
      info: apiUpdate(),
      client: () => MockClient((_) {
        calls++;
        return response.future;
      }),
    );
    final running = download.start();
    await Future<void>.delayed(Duration.zero);
    await download.cancel();
    response.complete(
      http.Response(
        '',
        302,
        headers: {'location': 'https://oss.pgyer.com/app.apk'},
      ),
    );
    await running;
    expect(download.stage, UpdateDownloadStage.cancelled);
    expect(calls, 1);
    expect(installer.validations, isEmpty);
  });

  test(
    'API rejects insecure or unknown redirects without downloading',
    () async {
      for (final target in [
        'http://oss.pgyer.com/app.apk',
        'https://evil.example/app.apk',
        'https://oss.pgyer.com/app.apk?_api_key=test-account-key',
      ]) {
        var calls = 0;
        create(
          info: apiUpdate(),
          client: () => MockClient((_) async {
            calls++;
            return http.Response('', 302, headers: {'location': target});
          }),
        );
        await download.start();
        expect(download.stage, UpdateDownloadStage.failed);
        expect(calls, 1);
        download.dispose();
      }
    },
  );

  test('waiting for a page is not subject to the HTTP idle timeout', () async {
    final page = _PublicPage();
    create(
      info: publicUpdate(),
      publicPage: page,
      timeout: const Duration(milliseconds: 1),
    );
    final running = download.start();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(download.stage, UpdateDownloadStage.resolving);
    await download.cancel();
    await running;
    expect(download.stage, UpdateDownloadStage.cancelled);
  });

  test(
    'closing the public page cancels without HTTP and retry reopens it',
    () async {
      final page = _PublicPage();
      var requests = 0;
      create(
        info: publicUpdate(),
        publicPage: page,
        client: () => MockClient((_) async {
          requests++;
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      final running = download.start();
      page.result.complete(null);
      await running;
      expect(download.stage, UpdateDownloadStage.cancelled);
      await download.start();
      expect(page.calls, 2);
      expect(requests, 0);
      expect(installer.installations, isEmpty);
    },
  );

  test(
    'public page resolves on the phone before download and scopes session headers',
    () async {
      final page = _PublicPage();
      final requests = <http.Request>[];
      create(
        info: publicUpdate(),
        publicPage: page,
        client: () => MockClient((request) async {
          requests.add(request);
          if (request.url.host == 'oss.pgyer.com') {
            return http.Response(
              '',
              302,
              headers: {
                'location': 'https://pgyer-apps-cfw.appmeme.com/app.apk',
              },
            );
          }
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      final running = download.start();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(download.stage, UpdateDownloadStage.resolving);
      expect(requests, isEmpty);
      page.result.complete(
        ResolvedApkDownload.fromNative({
          'url': 'https://oss.pgyer.com/app.apk',
          'userAgent': 'Android WebView',
          'cookie': 'session=private',
          'referer': 'https://www.pgyer.com/${'a' * 32}',
        }),
      );
      await running;
      expect(download.stage, UpdateDownloadStage.ready);
      expect(requests.first.headers['cookie'], 'session=private');
      expect(requests.last.headers.containsKey('cookie'), isFalse);
      expect(requests.last.headers['user-agent'], 'Android WebView');
      expect(installer.validations, hasLength(1));
    },
  );

  test(
    'closing the public page invalidates late resolution without starting HTTP',
    () async {
      final page = _PublicPage();
      var calls = 0;
      create(
        info: publicUpdate(),
        publicPage: page,
        client: () => MockClient((_) async {
          calls++;
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      final running = download.start();
      await Future<void>.delayed(Duration.zero);
      await download.cancel();
      page.result.complete(
        ResolvedApkDownload.fromNative({
          'url': 'https://oss.pgyer.com/app.apk',
        }),
      );
      await running;
      expect(page.cancels, 1);
      expect(calls, 0);
      expect(download.stage, UpdateDownloadStage.cancelled);
    },
  );

  test(
    'streams progress then validates and waits for explicit install',
    () async {
      final body = StreamController<List<int>>();
      final progress = <int>[];
      create(
        client: () => MockClient.streaming(
          (request, _) async =>
              http.StreamedResponse(body.stream, 200, contentLength: 3),
        ),
      );
      download.addListener(() => progress.add(download.receivedBytes));
      final running = download.start();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      body.add([1]);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(download.stage, UpdateDownloadStage.downloading);
      expect(download.receivedBytes, 1);
      body.add([2, 3]);
      await body.close();
      await running;
      expect(progress, contains(1));
      expect(download.stage, UpdateDownloadStage.ready);
      expect(await File(download.apkPath!).readAsBytes(), [1, 2, 3]);
      expect(installer.validations.single, endsWith('.part'));
      expect(installer.installations, isEmpty);
      await download.install();
      expect(download.stage, UpdateDownloadStage.ready);
      expect(download.message, contains('安装器'));
    },
  );

  test('verifies SHA256 and manifest size before package validation', () async {
    create(
      info: update(
        hash:
            '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81',
        size: 3,
      ),
    );
    await download.start();
    expect(download.stage, UpdateDownloadStage.ready);
  });

  test('hash mismatch deletes the download and cannot install', () async {
    create(info: update(hash: '0' * 64));
    await download.start();
    expect(download.stage, UpdateDownloadStage.failed);
    expect(download.message, contains('校验'));
    expect(directory.listSync(), isEmpty);
    expect(installer.validations, isEmpty);
    await download.install();
    expect(installer.installations, isEmpty);
  });

  test(
    'follows the backend redirect to Pgyer CDN while keeping in-app validation',
    () async {
      final urls = <Uri>[];
      create(
        info: AppUpdateInfo(
          versionName: '1.1.7',
          updatePromptEnabled: true,
          apkUrl: Uri.parse(
            'https://hey-rickytse.com/api/updates/v1/download/${'a' * 32}',
          ),
          apkSizeBytes: 3,
        ),
        client: () => MockClient((request) async {
          urls.add(request.url);
          if (request.url.host == 'hey-rickytse.com') {
            return http.Response(
              '',
              302,
              headers: {
                'location': 'https://oss.pgyer.com/app.apk?auth_key=temporary',
              },
            );
          }
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      await download.start();
      expect(download.stage, UpdateDownloadStage.ready);
      expect(urls.map((uri) => uri.host), [
        'hey-rickytse.com',
        'oss.pgyer.com',
      ]);
      expect(installer.validations, hasLength(1));
      expect(installer.installations, isEmpty);
    },
  );

  test('rejects truncated, empty and excessive payloads', () async {
    for (final size in [0, 2, 4]) {
      create(
        info: update(size: 3),
        client: () => MockClient(
          (_) async => http.Response.bytes(List.filled(size, 1), 200),
        ),
      );
      await download.start();
      expect(download.stage, UpdateDownloadStage.failed);
      expect(directory.listSync(), isEmpty);
      download.dispose();
    }
  });

  test('rejects insecure redirect before requesting it', () async {
    final urls = <Uri>[];
    create(
      client: () => MockClient((request) async {
        urls.add(request.url);
        return http.Response(
          '',
          302,
          headers: {'location': 'http://example.com/app.apk'},
        );
      }),
    );
    await download.start();
    expect(download.stage, UpdateDownloadStage.failed);
    expect(urls.length, 1);
    expect(installer.validations, isEmpty);
  });

  test(
    'cancel interrupts pending response and retry ignores late response',
    () async {
      final pending = Completer<http.Response>();
      var attempt = 0;
      create(
        client: () => MockClient((_) async {
          attempt++;
          return attempt == 1
              ? pending.future
              : http.Response.bytes([1, 2, 3], 200);
        }),
      );
      final running = download.start();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await download.cancel();
      await running;
      expect(download.stage, UpdateDownloadStage.cancelled);
      expect(directory.listSync(), isEmpty);
      await download.start();
      pending.complete(http.Response.bytes([9], 200));
      await Future<void>.delayed(Duration.zero);
      expect(download.stage, UpdateDownloadStage.ready);
      expect(await File(download.apkPath!).readAsBytes(), [1, 2, 3]);
    },
  );

  test(
    'permission flow never automatically installs after settings return',
    () async {
      create();
      installer.allowed = false;
      await download.start();
      await download.install();
      expect(download.stage, UpdateDownloadStage.permissionRequired);
      await download.openSettings();
      installer.allowed = true;
      expect(installer.installations.length, 1);
      await download.install();
      expect(installer.installations.length, 2);
      expect(download.stage, UpdateDownloadStage.ready);
    },
  );

  test('rejects package validation failure and supports fresh retry', () async {
    create();
    installer.reject = true;
    await download.start();
    expect(download.stage, UpdateDownloadStage.failed);
    expect(directory.listSync(), isEmpty);
    installer.reject = false;
    await download.start();
    expect(download.stage, UpdateDownloadStage.ready);
  });

  test('first response timeout fails without retaining files', () async {
    create(
      client: () => MockClient((_) => Completer<http.Response>().future),
      timeout: const Duration(milliseconds: 20),
    );
    await download.start();
    expect(download.stage, UpdateDownloadStage.failed);
    expect(directory.listSync(), isEmpty);
  });

  test(
    'unknown length still reports bytes and validates completed content',
    () async {
      final body = StreamController<List<int>>();
      create(
        client: () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(body.stream, 200),
        ),
      );
      final running = download.start();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      body.add([1, 2]);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(download.totalBytes, isNull);
      expect(download.progress, isNull);
      expect(download.receivedBytes, 2);
      await body.close();
      await running;
      expect(download.stage, UpdateDownloadStage.ready);
    },
  );

  test('cancel during a body stream removes the partial file', () async {
    final body = StreamController<List<int>>();
    create(
      client: () => MockClient.streaming(
        (_, _) async => http.StreamedResponse(body.stream, 200),
      ),
    );
    final running = download.start();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    body.add([1]);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await download.cancel();
    await running;
    await body.close();
    expect(download.stage, UpdateDownloadStage.cancelled);
    expect(directory.listSync(), isEmpty);
    expect(installer.validations, isEmpty);
  });

  test('idle body timeout fails and releases the download', () async {
    final body = StreamController<List<int>>();
    create(
      client: () => MockClient.streaming(
        (_, _) async => http.StreamedResponse(body.stream, 200),
      ),
      timeout: const Duration(milliseconds: 30),
    );
    await download.start();
    await body.close();
    expect(download.stage, UpdateDownloadStage.failed);
    expect(download.message, contains('超时'));
    expect(directory.listSync(), isEmpty);
  });

  test(
    'rejects partial responses, impossible lengths and redirect loops',
    () async {
      for (final response in [
        http.StreamedResponse(Stream.value([1]), 206, contentLength: 1),
        http.StreamedResponse(
          Stream.value([1]),
          200,
          headers: {'content-range': 'bytes 0-0/5'},
        ),
        http.StreamedResponse(Stream.value([1]), 200, contentLength: 5),
        http.StreamedResponse(Stream.value([1]), 200, contentLength: 536870913),
      ]) {
        create(client: () => MockClient.streaming((_, _) async => response));
        await download.start();
        expect(download.stage, UpdateDownloadStage.failed);
        expect(directory.listSync(), isEmpty);
        download.dispose();
      }
      var requests = 0;
      create(
        client: () => MockClient((_) async {
          requests++;
          return http.Response('', 302, headers: {'location': '/loop.apk'});
        }),
      );
      await download.start();
      expect(requests, 6);
      expect(download.stage, UpdateDownloadStage.failed);
    },
  );

  test(
    'closing while native installation is preparing invalidates its request',
    () async {
      create();
      await download.start();
      installer.pendingInstall = Completer<UpdateInstallResult>();
      final installing = download.install();
      for (var i = 0; i < 100 && installer.installations.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(installer.installations.length, 1);
      await download.cancel();
      expect(installer.cancelledInstallations, 1);
      expect(download.stage, UpdateDownloadStage.cancelled);
      installer.pendingInstall!.complete(UpdateInstallResult.opened);
      await installing;
      expect(download.stage, UpdateDownloadStage.cancelled);
    },
  );

  test(
    'repeated start shares one transfer and install checks file again',
    () async {
      var requests = 0;
      create(
        client: () => MockClient((_) async {
          requests++;
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      await Future.wait([download.start(), download.start()]);
      expect(requests, 1);
      await File(download.apkPath!).writeAsBytes([9, 9, 9]);
      await download.install();
      expect(download.stage, UpdateDownloadStage.failed);
      expect(installer.installations, isEmpty);
      expect(directory.listSync(), isEmpty);
    },
  );
}

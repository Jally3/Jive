import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/update/pgyer_public_download.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('download context scopes cookies to the original CDN origin', () {
    final request = ResolvedApkDownload.fromNative({
      'url': 'https://oss.pgyer.com/app.apk?auth_key=temporary',
      'userAgent': 'Android WebView',
      'referer': 'https://www.pgyer.com/${'a' * 32}',
      'cookie': 'session=private',
    });
    expect(
      request.headersFor(
        Uri.parse('https://oss.pgyer.com/redirect.apk'),
      )['cookie'],
      'session=private',
    );
    expect(
      request
          .headersFor(Uri.parse('https://pgyer-apps-cfw.appmeme.com/app.apk'))
          .containsKey('cookie'),
      isFalse,
    );
    expect(
      request.headersFor(
        Uri.parse('https://oss.pgyer.com/app.apk'),
      )['user-agent'],
      'Android WebView',
    );
    expect(
      () => request.headersFor(Uri.parse('https://evil.example/app.apk')),
      throwsFormatException,
    );
  });
  test('rejects unsafe URLs and header injection from a page result', () {
    for (final url in [
      'http://oss.pgyer.com/app.apk',
      'https://oss.pgyer.com.evil.example/app.apk',
      'https://user:password@oss.pgyer.com/app.apk',
    ]) {
      expect(
        () => ResolvedApkDownload.fromNative({
          'url': url,
          'userAgent': 'Android',
        }),
        throwsFormatException,
      );
    }
    expect(
      () => ResolvedApkDownload.fromNative({
        'url': 'https://oss.pgyer.com/app.apk',
        'cookie': 'a=b\r\nsecret: value',
      }),
      throwsFormatException,
    );
  });
  test(
    'cancel returns a null page result and cannot masquerade as a download',
    () async {
      const channel = MethodChannel('test/public-page');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'open');
        expect(call.arguments, {'url': 'https://www.pgyer.com/${'a' * 32}'});
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final resolver = AndroidPgyerPublicDownload(channel: channel);
      expect(
        await resolver.resolve(Uri.parse('https://www.pgyer.com/${'a' * 32}')),
        isNull,
      );
    },
  );
}

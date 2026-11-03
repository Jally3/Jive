import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/update/app_update_installer.dart';
import 'package:jive/domain/app_update_info.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/jive/update');
  const installer = AndroidAppUpdateInstaller(channel: channel);
  final update = AppUpdateInfo(
    versionName: '1.2.0',
    apkUrl: Uri.parse('https://example.com/app.apk'),
    updatePromptEnabled: true,
    apkSha256: 'a' * 64,
    apkSizeBytes: 3,
  );
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  test(
    'passes exact package integrity information across the native boundary',
    () async {
      MethodCall? received;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            received = call;
            return 'opened';
          });
      expect(
        await installer.install('/private/updates/jive-update.apk', update),
        UpdateInstallResult.opened,
      );
      expect(received!.method, 'install');
      expect(received!.arguments, {
        'path': '/private/updates/jive-update.apk',
        'versionName': '1.2.0',
        'sha256': 'a' * 64,
        'sizeBytes': 3,
      });
    },
  );

  test(
    'permission requirement is not reported as an opened installer',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => 'permissionRequired');
      expect(
        await installer.install('/private/updates/jive-update.apk', update),
        UpdateInstallResult.permissionRequired,
      );
    },
  );

  test(
    'unknown native result fails rather than claiming installer opened',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => null);
      await expectLater(
        installer.install('/private/updates/jive-update.apk', update),
        throwsStateError,
      );
    },
  );
}

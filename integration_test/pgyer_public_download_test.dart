import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jive/data/update/app_update_download.dart';
import 'package:jive/domain/app_update_info.dart';

/// Dedicated emulator acceptance: tap download on the visible native Pgyer page.
/// This test does not confirm installation or use an account API key.
/// Flutter test removes the app on exit. Never run this on a personal device.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('public Pgyer page hands a complete validated APK back to Jive', (
    tester,
  ) async {
    final download = AppUpdateDownload(
      update: AppUpdateInfo(
        versionName: '1.1.7',
        updatePromptEnabled: true,
        apkUrl: Uri.parse('https://hey-rickytse.com/jive-1.1.7.apk'),
        downloadMode: AppUpdateDownloadMode.pgyerPage,
        downloadPageUrl: Uri.parse(
          'https://www.pgyer.com/ae590d5a5f874224a196a751dce9e101',
        ),
        apkSizeBytes: 30123778,
      ),
    );
    addTearDown(download.dispose);
    var lastStage = download.stage;
    var lastBytes = 0;
    download.addListener(() {
      if (download.stage != lastStage ||
          download.receivedBytes - lastBytes >= 5 * 1024 * 1024) {
        debugPrint(
          'PUBLIC_PAGE_DEVICE stage=${download.stage.name} bytes=${download.receivedBytes}',
        );
        lastStage = download.stage;
        lastBytes = download.receivedBytes;
      }
    });
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('站内更新真机验证'))),
    );
    final started = DateTime.now();
    await tester.runAsync(
      () => download.start().timeout(const Duration(minutes: 3)),
    );
    expect(download.stage, UpdateDownloadStage.ready, reason: download.message);
    expect(await File(download.apkPath!).length(), 30123778);
    debugPrint(
      'PUBLIC_PAGE_DEVICE validated bytes=${download.receivedBytes} elapsedMs=${DateTime.now().difference(started).inMilliseconds}',
    );
    await tester.pumpAndSettle();
  });
}

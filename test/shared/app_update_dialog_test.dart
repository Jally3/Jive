import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/data/update/app_update_service.dart';
import 'package:jive/data/update/app_update_download.dart';
import 'package:jive/data/update/app_update_installer.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/domain/app_update_info.dart';
import 'package:jive/shared/app_update_dialog.dart';

class _FakeGateway implements AppUpdateGateway {
  var openCalls = 0;

  @override
  Future<AppUpdateInfo?> checkForUpdate({bool reportErrors = false}) async =>
      null;

  @override
  Future<bool> openDownload(AppUpdateInfo update) async {
    openCalls++;
    return true;
  }
}

class _Installer implements AppUpdateInstaller {
  _Installer(this.path);
  final String path;
  int installations = 0;
  bool allowed = true;
  @override
  Future<String> prepareDirectory() async => path;
  @override
  Future<void> validate(String path, AppUpdateInfo update) async {}
  @override
  Future<UpdateInstallResult> install(String path, AppUpdateInfo update) async {
    installations++;
    return allowed
        ? UpdateInstallResult.opened
        : UpdateInstallResult.permissionRequired;
  }

  @override
  Future<void> openSettings() async {}
  @override
  Future<void> cancelInstall() async {}
}

void main() {
  testWidgets(
    'concurrent automatic and manual checks show a single update dialog',
    (tester) async {
      final update = AppUpdateInfo(
        versionName: '1.2.0',
        apkUrl: Uri.parse('https://example.com/app.apk'),
        updatePromptEnabled: true,
      );
      final gateway = _FakeGateway();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                unawaited(
                  showAppUpdateDialog(
                    context,
                    update: update,
                    gateway: gateway,
                  ),
                );
                unawaited(
                  showAppUpdateDialog(
                    context,
                    update: update,
                    gateway: gateway,
                  ),
                );
              },
              child: const Text('show'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('show'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 1.2.0', skipOffstage: false), findsOneWidget);
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 1.2.0'), findsNothing);
      // Closing the first prompt must allow a later explicit check to show it again.
      await tester.tap(find.text('show'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 1.2.0', skipOffstage: false), findsOneWidget);
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('downloads inside dialog and requires a second click to install', (
    tester,
  ) async {
    final gateway = _FakeGateway();
    final update = AppUpdateInfo(
      versionName: '1.0.14',
      apkUrl: Uri.parse('https://example.com/jive.apk'),
      updatePromptEnabled: true,
      releaseNotes: const ['• 1、修复播放失败', '2. 优化电视操作'],
    );
    final directory = Directory.systemTemp.createTempSync(
      'jive-update-widget-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final installer = _Installer(directory.path);
    final download = AppUpdateDownload(
      update: update,
      installer: installer,
      clientFactory: () =>
          MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showAppUpdateDialog(
              context,
              update: update,
              gateway: gateway,
              download: download,
            ),
            child: const Text('show'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();

    expect(find.text('发现新版本 1.0.14'), findsOneWidget);
    expect(find.text('1、'), findsOneWidget);
    expect(find.text('2、'), findsOneWidget);
    expect(find.text('修复播放失败'), findsOneWidget);
    expect(find.text('优化电视操作'), findsOneWidget);
    expect(find.textContaining('•'), findsNothing);
    final laterButton = find.widgetWithText(OutlinedButton, '稍后');
    final downloadButton = find.widgetWithText(FilledButton, '立即更新');
    expect(
      tester.getSize(laterButton).width,
      tester.getSize(downloadButton).width,
    );
    expect(tester.getSize(laterButton).height, 48);
    expect(tester.getSize(downloadButton).height, 48);
    final laterStyle = tester.widget<OutlinedButton>(laterButton).style!;
    expect(
      laterStyle.foregroundColor?.resolve(const <WidgetState>{}),
      AppPalette.light.text,
    );
    expect(
      laterStyle.backgroundColor?.resolve(const <WidgetState>{}),
      AppPalette.light.elevated,
    );

    await tester.runAsync(() async {
      await tester.tap(find.text('立即更新'));
      await download.start();
    });
    await tester.pumpAndSettle();
    expect(gateway.openCalls, 0);
    expect(installer.installations, 0);
    expect(find.text('发现新版本 1.0.14'), findsOneWidget);
    expect(find.text('立即安装'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('立即安装'));
      // Let disk verification and the method boundary finish in the real zone.
      for (var i = 0; i < 100 && download.busy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await tester.pumpAndSettle();
    expect(installer.installations, 1);
    expect(find.text('立即安装'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
  });

  testWidgets('wrapped release notes align with the body after the number', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final gateway = _FakeGateway();
    final update = AppUpdateInfo(
      versionName: '1.0.14',
      apkUrl: Uri.parse('https://example.com/jive.apk'),
      updatePromptEnabled: true,
      releaseNotes: const ['新增蜂窝网络下载开关、网络切换暂停及单次继续授权，并优化等待网络时的状态提示'],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showAppUpdateDialog(context, update: update, gateway: gateway),
            child: const Text('show'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();

    final number = find.byKey(const ValueKey('app-update-note-number-0'));
    final content = find.byKey(const ValueKey('app-update-note-content-0'));
    expect(
      tester.getTopLeft(content).dx,
      greaterThan(tester.getTopLeft(number).dx),
    );
    expect(
      tester.getSize(content).height,
      greaterThan(tester.getSize(number).height),
    );
  });

  testWidgets('later closes the dialog without opening download', (
    tester,
  ) async {
    final gateway = _FakeGateway();
    final update = AppUpdateInfo(
      versionName: '1.0.14',
      apkUrl: Uri.parse('https://example.com/jive.apk'),
      updatePromptEnabled: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showAppUpdateDialog(context, update: update, gateway: gateway),
            child: const Text('show'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();

    expect(gateway.openCalls, 0);
    expect(find.text('发现新版本 1.0.14'), findsNothing);
  });

  testWidgets('shows streamed progress and back cancels without installation', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      'jive-update-progress-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final installer = _Installer(directory.path);
    final body = StreamController<List<int>>();
    final update = AppUpdateInfo(
      versionName: '1.2.0',
      apkUrl: Uri.parse('https://example.com/app.apk'),
      updatePromptEnabled: true,
    );
    final download = AppUpdateDownload(
      update: update,
      installer: installer,
      clientFactory: () => MockClient.streaming(
        (_, _) async =>
            http.StreamedResponse(body.stream, 200, contentLength: 4),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppUpdateDialog(
              context,
              update: update,
              gateway: _FakeGateway(),
              download: download,
            ),
            child: const Text('show'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('立即更新'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      body.add([1, 2]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
    expect(find.textContaining('50%'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.binding.handlePopRoute();
      await download.cancel();
      await body.close();
    });
    await tester.pumpAndSettle();
    expect(find.text('发现新版本 1.2.0'), findsNothing);
    expect(installer.installations, 0);
    expect(directory.listSync(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'failure exposes retry and explicit browser fallback on narrow screen',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final directory = Directory.systemTemp.createTempSync(
        'jive-update-retry-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final installer = _Installer(directory.path);
      final gateway = _FakeGateway();
      final update = AppUpdateInfo(
        versionName: '1.2.0',
        apkUrl: Uri.parse('https://example.com/app.apk'),
        updatePromptEnabled: true,
      );
      var attempt = 0;
      final download = AppUpdateDownload(
        update: update,
        installer: installer,
        clientFactory: () => MockClient((_) async {
          attempt++;
          return attempt == 1
              ? http.Response('', 500)
              : http.Response.bytes([1, 2, 3], 200);
        }),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppUpdateDialog(
                context,
                update: update,
                gateway: gateway,
                download: download,
              ),
              child: const Text('show'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('show'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('立即更新'));
        await download.start();
      });
      await tester.pumpAndSettle();
      expect(find.text('重新下载'), findsOneWidget);
      expect(gateway.openCalls, 0);
      await tester.tap(find.text('浏览器下载'));
      await tester.pumpAndSettle();
      expect(gateway.openCalls, 1);
      await tester.runAsync(() async {
        await tester.tap(find.text('重新下载'));
        await download.start();
      });
      await tester.pumpAndSettle();
      expect(find.text('立即安装'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'permission settings return leaves install confirmation available',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'jive-update-permission-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final installer = _Installer(directory.path)..allowed = false;
      final update = AppUpdateInfo(
        versionName: '1.2.0',
        apkUrl: Uri.parse('https://example.com/app.apk'),
        updatePromptEnabled: true,
      );
      final download = AppUpdateDownload(
        update: update,
        installer: installer,
        clientFactory: () =>
            MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppUpdateDialog(
                context,
                update: update,
                gateway: _FakeGateway(),
                download: download,
              ),
              child: const Text('show'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('show'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('立即更新'));
        await download.start();
      });
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('立即安装'));
        for (var i = 0; i < 100 && download.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('去授权'), findsOneWidget);
      await tester.tap(find.text('去授权'));
      await tester.pumpAndSettle();
      installer.allowed = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(installer.installations, 1);
      expect(find.text('立即安装'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    },
  );
}

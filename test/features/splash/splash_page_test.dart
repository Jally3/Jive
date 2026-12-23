import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/app/app.dart';
import 'package:jive/data/download/download_providers.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/update/app_update_service.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/data/vod_source/vod_source_config.dart';
import 'package:jive/features/download/download_management_page.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/domain/app_update_info.dart';
import 'package:jive/features/splash/splash_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _testSource = VodSource(
  id: 'legacy',
  name: '测试源',
  baseUri: Uri.parse('https://test.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
);

class _FakeRepository implements VideoRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => const VideoPage(items: [], page: 1, pageCount: 1);

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async =>
      const [];

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => const Video(id: '1', title: 't');

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

class _FakeUpdateGateway implements AppUpdateGateway {
  _FakeUpdateGateway([this.update]);

  final AppUpdateInfo? update;
  var checkCalls = 0;

  @override
  Future<AppUpdateInfo?> checkForUpdate({bool reportErrors = false}) async {
    checkCalls++;
    return update;
  }

  @override
  Future<bool> openDownload(AppUpdateInfo update) async => true;
}

ProviderContainer _container({
  required Future<VodSourceRegistry> Function() registry,
  AppUpdateGateway? updateGateway,
}) => ProviderContainer(
  overrides: [
    videoRepositoryProvider.overrideWithValue(_FakeRepository()),
    vodSourceRegistryProvider.overrideWith((ref) => registry()),
    downloadTasksProvider.overrideWith(
      (ref) => Stream.value(const <DownloadTask>[]),
    ),
    appUpdateGatewayProvider.overrideWithValue(
      updateGateway ?? _FakeUpdateGateway(),
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('shows logo and Jive while sources are loading', (tester) async {
    final gate = Completer<VodSourceRegistry>();
    final container = _container(registry: () => gate.future);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const JiveApp()),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('splash-page')), findsOneWidget);
    expect(find.byKey(const ValueKey('splash-logo')), findsOneWidget);
    expect(find.text('Jive'), findsOneWidget);
    expect(find.byKey(const ValueKey('floating-nav-bar')), findsNothing);

    gate.complete(VodSourceRegistry([_testSource], const {}));
    await tester.pump();
    await tester.pump(splashMinHold);
  });

  testWidgets('keeps splash until the minimum hold elapses', (tester) async {
    final container = _container(
      registry: () async => VodSourceRegistry([_testSource], const {}),
    );
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const JiveApp()),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('splash-page')), findsOneWidget);
    expect(find.byKey(const ValueKey('floating-nav-bar')), findsNothing);

    await tester.pump(splashMinHold);
    expect(find.byKey(const ValueKey('splash-page')), findsNothing);
    expect(find.byKey(const ValueKey('floating-nav-bar')), findsOneWidget);
  });

  testWidgets('retry reloads failed config through the real registry', (
    tester,
  ) async {
    var calls = 0;
    final container = ProviderContainer(
      overrides: [
        vodSourceConfigProvider.overrideWith((_) async {
          calls++;
          return calls == 1 ? <VodSource>[] : [_testSource];
        }),
        videoRepositoryProvider.overrideWithValue(_FakeRepository()),
        downloadTasksProvider.overrideWith(
          (_) => Stream.value(const <DownloadTask>[]),
        ),
        appUpdateGatewayProvider.overrideWithValue(_FakeUpdateGateway()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const JiveApp()),
    );
    await tester.pumpAndSettle();
    expect(find.text('没有可用的来源'), findsOneWidget);
    expect(calls, 1);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    await tester.pump(splashMinHold);
    await tester.pump();
    expect(find.byKey(const ValueKey('floating-nav-bar')), findsOneWidget);
  });

  testWidgets('registry errors expose retry and offline actions', (
    tester,
  ) async {
    final container = _container(
      registry: () async => throw StateError('来源加载失败'),
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const JiveApp()),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('查看离线下载'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('startup failure can open downloads and return to retry', (
    tester,
  ) async {
    final container = _container(
      registry: () async => VodSourceRegistry([], {}),
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const JiveApp()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看离线下载'));
    await tester.pumpAndSettle();
    expect(find.byType(DownloadManagementPage), findsOneWidget);
    expect(find.text('下载管理'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('checks for an update after the home shell appears', (
    tester,
  ) async {
    final gateway = _FakeUpdateGateway(
      AppUpdateInfo(
        versionName: '1.0.14',
        apkUrl: Uri.parse('https://example.com/jive.apk'),
        updatePromptEnabled: true,
        releaseNotes: const ['修复播放失败'],
      ),
    );
    final container = _container(
      registry: () async => VodSourceRegistry([_testSource], const {}),
      updateGateway: gateway,
    );
    await container.read(vodSourceRegistryProvider.future);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const JiveApp()),
    );
    await tester.pump();
    expect(gateway.checkCalls, 0);

    await tester.pump(splashMinHold);
    await tester.pumpAndSettle();

    expect(gateway.checkCalls, 1);
    expect(find.text('发现新版本 1.0.14'), findsOneWidget);
  });
}

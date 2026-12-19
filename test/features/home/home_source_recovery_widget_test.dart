import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/catalog/home_discovery_repository.dart';
import 'package:jive/data/content/content_filter_policy.dart';
import 'package:jive/data/playback/trace/playback_trace_config.dart';
import 'package:jive/data/vod_source/vod_source_adapter.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/data/vod_source/vod_source_preferences.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/detail/detail_page.dart';
import 'package:jive/features/home/home_page.dart';
import 'package:jive/features/search/search_launch_request.dart';
import 'package:jive/shared/double_back_exit_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../../fixtures/home_discovery_fixture.dart';

VideoPage _result(
  String id, {
  int page = 1,
  int count = 1,
  bool blocked = false,
}) => VideoPage(
  items: [
    Video(
      id: '$page',
      title: '$id 影片 $page',
      sourceId: id,
      category: blocked ? '午夜剧场' : '电影',
    ),
  ],
  page: page,
  pageCount: count,
);

class _ReadOnlyPreferences extends InMemorySharedPreferencesStore {
  _ReadOnlyPreferences() : super.empty();

  @override
  Future<bool> setValue(String type, String key, Object value) async => false;
}

class _Source implements VodSourceAdapter {
  final calls = <String>[];
  final pending = <String, Completer<VideoPage>>{};
  bool filtered = false;
  bool pauseCurrent = false;
  bool failCategories = false;
  bool valid = false;
  bool failLookup = false;
  bool? progressPainted;
  bool Function()? isPainted;
  final categories = <String>[];
  final searches = <String>[];

  @override
  String get adapterType => 'test';
  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async {
    categories.add(source.id);
    if (failCategories) throw const FormatException();
    return [VideoCategory(id: 7, name: '${source.id}频道')];
  }

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    if (keyword != null) {
      searches.add(source.id);
      if (failLookup) throw TimeoutException('查找超时');
      return VideoPage(
        items: [
          Video(
            id: 'lookup',
            sourceId: source.id,
            title: '示例剧',
            year: '2026',
            category: '内地剧',
          ),
        ],
        page: 1,
        pageCount: 1,
      );
    }
    calls.add('${source.id}$page');
    if (source.id == 'A' && !pauseCurrent) {
      if (valid) return _result('A');
      if (filtered) {
        return _result(
          'A',
          page: page,
          count: 2,
          blocked: page == 1 && categoryId == null,
        );
      }
      throw TimeoutException('首屏超时');
    }
    progressPainted ??= isPainted!();
    return (pending[source.id] = Completer<VideoPage>()).future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late ProviderContainer container;
  late _Source adapter;
  late ValueNotifier<bool> active;
  late List<VodSource> sources;
  final indicator = find.byKey(const ValueKey('source-indicator-button'));

  Future<void> show(
    WidgetTester tester, {
    bool filtered = false,
    String ids = 'ABCDE',
    bool offline = false,
    bool emptyCache = false,
    bool normalWithCategoryFailure = false,
    bool visible = true,
    bool android = false,
    bool filterEnabled = true,
    bool discovery = false,
    bool cooling = false,
  }) async {
    active = ValueNotifier(visible);
    adapter = _Source()
      ..filtered = filtered
      ..valid = normalWithCategoryFailure
      ..failCategories = normalWithCategoryFailure
      ..pauseCurrent = emptyCache
      ..isPainted = () => find.text('取消探测').evaluate().isNotEmpty;
    sources = [
      for (final id in ids.split(''))
        VodSource(
          id: id,
          name: '源$id',
          baseUri: Uri.https('$id.test'),
          adapterType: 'test',
        ),
    ];
    final entryKey = jsonEncode([
      'A',
      connectionFingerprint(sources.first),
      true,
      'page',
      null,
      1,
    ]);
    SharedPreferences.setMockInitialValues({
      'selected_vod_source_id': 'A',
      'content_filter_enabled': filterEnabled,
      if (emptyCache)
        'home-vod-browse/v1': jsonEncode({
          entryKey: {
            'fetchedAt': DateTime.now().toIso8601String(),
            'payload': {'items': [], 'page': 1, 'pageCount': 4},
          },
        }),
    });
    container = ProviderContainer(
      overrides: [
        vodSourceRegistryProvider.overrideWith(
          (ref) async => VodSourceRegistry(sources, {'test': adapter}),
        ),
        if (discovery)
          homeDiscoveryRepositoryProvider.overrideWith((_) {
            final data = discoveryFixture(
              fetchedAt: DateTime.now().toUtc().toIso8601String(),
            );
            data['items']['douban:1']['seasonNumber'] = 1;
            return HomeDiscoveryRepository(
              client: MockClient(
                (_) async =>
                    http.Response.bytes(utf8.encode(jsonEncode(data)), 200),
              ),
            );
          }),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(active.dispose);
    await container.read(vodSourceRegistryProvider.future);
    if (!filterEnabled) {
      container.read(selectedVodSourceProvider);
      await tester.pump();
      expect(container.read(selectedVodSourceProvider).value?.id, 'A');
    }
    if (offline) {
      container
          .read(sourceHealthServiceProvider)
          .updateNetwork('none', offline: true);
    }
    if (cooling) {
      final health = container.read(sourceHealthServiceProvider);
      await health.ready;
      health.completeOperation(
        health.beginOperation(sources.first, SourceCapability.list),
        SourceHealthOutcome.failure,
        reason: SourceFailureReason.rateLimited,
      );
    }
    final home = Scaffold(
      body: HomePage(active: active),
      bottomNavigationBar: TextButton(
        onPressed: () => active.value = false,
        child: const Text('搜索'),
      ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: android ? DoubleBackExitScope(child: home) : home,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets(
    'timeout covers navigation, updates progress, and installs the first valid page once',
    (tester) async {
      await show(tester);
      expect(find.text('当前来源响应超时'), findsOneWidget);
      expect(find.text('正在自动查询可用来源…'), findsOneWidget);
      expect(find.text('取消探测'), findsOneWidget);
      expect(find.text('搜索').hitTestable(), findsNothing);
      expect(adapter.progressPainted, isTrue);
      expect(adapter.calls, ['A1', 'B1', 'C1', 'D1']);
      adapter.pending['B']!.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await tester.pump();
      expect(find.textContaining('已完成 1 / 4'), findsOneWidget);
      adapter.pending['C']!.complete(_result('C'));
      await tester.pumpAndSettle();
      expect(find.text('取消探测'), findsNothing);
      expect(find.text('C 影片 1'), findsOneWidget);
      expect(find.text('C频道'), findsOneWidget);
      expect(
        find.descendant(of: indicator, matching: find.text('临时')),
        findsOneWidget,
      );
      expect(adapter.categories, ['A', 'C']);
      expect(adapter.calls, ['A1', 'B1', 'C1', 'D1']);
      expect(container.read(selectedVodSourceProvider).value?.id, 'A');
      expect(
        (await SharedPreferences.getInstance()).getString(
          'selected_vod_source_id',
        ),
        'A',
      );
      expect(find.text('首页已临时切换到源C'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('首页已临时切换到源C'), findsNothing);
      await tester.tap(indicator);
      await tester.pumpAndSettle();
      expect(find.text('将源C设为默认'), findsOneWidget);
      await tester.tap(find.text('切回源A'));
      await tester.pumpAndSettle();
      expect(find.text('临时'), findsNothing);
      expect(find.text('自动找源'), findsOneWidget);
      expect(adapter.calls.where((s) => s == 'B1'), hasLength(1));
    },
  );

  testWidgets(
    'no candidate keeps the error and a manual selector without a progress overlay',
    (tester) async {
      await show(tester, ids: 'A');
      await tester.pumpAndSettle();
      expect(find.text('暂无可探测的备用来源'), findsOneWidget);
      expect(find.text('取消探测'), findsNothing);
      expect(find.text('切换来源'), findsOneWidget);
      expect(adapter.calls, ['A1']);
    },
  );

  testWidgets(
    'list cooldown goes straight to a batch with a generic failure message',
    (tester) async {
      const prefix = 'JIVE_HOME_RECOVERY ';
      final reports = <Map<String, dynamic>>[];
      final original = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null && message.startsWith(prefix)) {
          reports.add(jsonDecode(message.substring(prefix.length)));
        }
      };
      try {
        await show(tester, cooling: true);
        expect(find.text('当前来源暂时无法加载'), findsOneWidget);
        expect(adapter.calls, ['B1', 'C1', 'D1']);
        await tester.tap(find.text('取消探测'));
        await tester.pumpAndSettle();
      } finally {
        debugPrint = original;
      }
      if (PlaybackTraceConfig.enabled) {
        expect(reports.single['reason'], 'cooling');
        expect(reports.single['outcome'], 'cancelled');
        expect(reports.single['requests'], 3);
      } else {
        expect(reports, isEmpty);
      }
    },
  );

  testWidgets(
    'discovery opens the temporary source detail and keeps it on return',
    (tester) async {
      await show(tester, discovery: true);
      adapter.pending['C']!.complete(_result('C'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(PageView));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(adapter.searches, ['C']);
      expect(
        tester
            .widget<VideoDetailPage>(find.byType(VideoDetailPage))
            .video
            .globalId,
        'C:lookup',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('临时'), findsOneWidget);
      expect(container.read(selectedVodSourceProvider).value?.id, 'A');
      expect(adapter.calls.where((key) => key == 'C1'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'normal search after a failed temporary lookup still prioritizes the default',
    (tester) async {
      await show(tester, discovery: true);
      adapter.failLookup = true;
      adapter.pending['C']!.complete(_result('C'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(PageView));
      await tester.pumpAndSettle();
      expect(adapter.searches, ['C']);
      await tester.tap(find.text('前往搜索页'));
      await tester.pumpAndSettle();
      final request = container.read(searchLaunchRequestProvider)!;
      expect(request.mode, SearchLaunchMode.normal);
      expect(request.sourceId, 'A');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a pull down on a short list refreshes without starting pagination',
    (tester) async {
      await show(tester);
      adapter.pending['C']!.complete(_result('C', count: 3));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(RefreshIndicator), const Offset(0, 350));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(adapter.calls.skip(4), ['C1']);
      adapter.pending['C']!.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await tester.pumpAndSettle();
      expect(find.text('C 影片 1'), findsOneWidget);
      expect(find.textContaining('已保留原内容'), findsOneWidget);
    },
  );

  testWidgets('only category failure leaves healthy first page alone', (
    tester,
  ) async {
    await show(tester, normalWithCategoryFailure: true);
    await tester.pumpAndSettle();
    expect(find.text('A 影片 1'), findsOneWidget);
    expect(find.text('取消探测'), findsNothing);
    expect(adapter.calls, ['A1']);
  });

  testWidgets(
    'waiting for first visibility does not lose the initial attempt',
    (tester) async {
      await show(tester, visible: false);
      expect(adapter.calls, isEmpty);
      active.value = true;
      await tester.pump();
      await tester.pump();
      expect(adapter.calls, ['A1', 'B1', 'C1', 'D1']);
      await tester.tap(find.text('取消探测'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'offline page offers downloads, reconnecting restores actions without probing',
    (tester) async {
      await show(tester, offline: true);
      await tester.pumpAndSettle();
      expect(find.text('查看离线下载'), findsOneWidget);
      expect(adapter.calls, isEmpty);
      container.read(sourceHealthServiceProvider).updateNetwork('wifi');
      await tester.pumpAndSettle();
      expect(find.text('自动找源'), findsOneWidget);
      expect(find.text('当前网络不可用'), findsNothing);
      expect(adapter.calls, isEmpty);
    },
  );

  testWidgets('empty persisted page is rechecked once behind the barrier', (
    tester,
  ) async {
    await show(tester, emptyCache: true);
    expect(adapter.progressPainted, isTrue);
    expect(find.text('正在重新检查当前来源…'), findsOneWidget);
    adapter.pending['A']!.complete(_result('A'));
    await tester.pumpAndSettle();
    expect(find.text('A 影片 1'), findsOneWidget);
    expect(adapter.calls, ['A1']);
  });

  testWidgets(
    'cancel during the page two rescue prevents late failure from starting probes',
    (tester) async {
      await show(tester, emptyCache: true);
      adapter.pending['A']!.complete(
        const VideoPage(items: [], page: 1, pageCount: 3),
      );
      await tester.pump();
      expect(find.text('正在加载当前来源的下一页…'), findsOneWidget);
      await tester.tap(find.text('取消探测'));
      await tester.pumpAndSettle();
      adapter.pending['A']!.completeError(TimeoutException('late timeout'));
      await tester.pumpAndSettle();
      expect(adapter.calls, ['A1', 'A2']);
      expect(find.text('自动找源'), findsOneWidget);
      adapter.pauseCurrent = false;
      adapter.filtered = true;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(adapter.calls, ['A1', 'A2', 'A1', 'A2']);
      expect(find.text('A 影片 2'), findsOneWidget);
    },
  );

  testWidgets(
    'system back in batch two and pull refresh leave the manual guard active',
    (tester) async {
      await show(tester, ids: 'ABCDEFGH', android: true);
      await tester.pump(const Duration(seconds: 3));
      expect(find.textContaining('已完成 3 / 7 · 第 2 批'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('再按一次退出应用'), findsNothing);
      adapter.pending['F']!.complete(_result('F'));
      await tester.pumpAndSettle();
      await tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      expect(adapter.calls, ['A1', 'B1', 'C1', 'D1', 'E1', 'F1', 'G1', 'A1']);
      expect(find.text('取消探测'), findsNothing);
    },
  );

  testWidgets(
    'a protected retry that still has no results never tries another source',
    (tester) async {
      await show(tester, emptyCache: true);
      await tester.tap(find.text('取消探测'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试'));
      await tester.pump();
      adapter.pending['A']!.complete(
        const VideoPage(items: [], page: 1, pageCount: 2),
      );
      await tester.pump();
      await tester.pump();
      expect(adapter.calls, ['A1', 'A1', 'A2']);
      adapter.pending['A']!.complete(
        const VideoPage(items: [], page: 2, pageCount: 2),
      );
      await tester.pumpAndSettle();
      expect(adapter.calls, ['A1', 'A1', 'A2']);
      expect(find.text('自动找源'), findsOneWidget);
      expect(find.text('暂无可探测的备用来源'), findsNothing);
    },
  );

  testWidgets(
    'first visible request uses the saved filter and can still recover',
    (tester) async {
      await show(tester, filterEnabled: false);
      expect(find.text('取消探测'), findsOneWidget);
      adapter.pending['C']!.complete(_result('C', blocked: true));
      await tester.pumpAndSettle();
      expect(find.text('C 影片 1'), findsOneWidget);
      expect(adapter.calls, ['A1', 'B1', 'C1', 'D1']);
    },
  );

  testWidgets(
    'a second recovery can be cancelled on C and later switch to D with A still the default',
    (tester) async {
      await show(tester);
      adapter.pending['C']!.complete(_result('C'));
      await tester.pumpAndSettle();
      await container
          .read(contentFilterEnabledProvider.notifier)
          .setEnabled(false);
      await tester.pump();
      adapter.pending['C']!.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await tester.pumpAndSettle();
      expect(find.text('取消探测'), findsNothing);
      await tester.tap(find.text('自动找源'));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.text('取消探测'));
      await tester.pumpAndSettle();
      expect(find.text('C频道'), findsOneWidget);
      await tester.tap(find.text('自动找源'));
      await tester.pump();
      await tester.pump();
      adapter.pending['D']!.complete(_result('D'));
      await tester.pumpAndSettle();
      expect(find.text('D 影片 1'), findsOneWidget);
      expect(find.text('切回源A'), findsOneWidget);
      expect(container.read(selectedVodSourceProvider).value?.id, 'A');
    },
  );

  for (final event in ['lifecycle', 'network', 'manual', 'filter', 'route']) {
    testWidgets(
      '$event change invalidates the round and keeps the page interactive',
      (tester) async {
        await show(tester);
        expect(find.text('取消探测'), findsOneWidget);
        switch (event) {
          case 'lifecycle':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            await tester.pump();
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          case 'network':
            container
                .read(sourceHealthServiceProvider)
                .updateNetwork('cellular');
          case 'manual':
            await container
                .read(selectedVodSourceProvider.notifier)
                .select(sources.first);
          case 'filter':
            await container
                .read(contentFilterEnabledProvider.notifier)
                .setEnabled(false);
          case 'route':
            final nav = tester.state<NavigatorState>(find.byType(Navigator));
            unawaited(
              nav.push(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('其他页面')),
                ),
              ),
            );
            await tester.pumpAndSettle();
            nav.pop();
        }
        adapter.pending['B']!.complete(_result('B'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(find.text('取消探测'), findsNothing);
        expect(find.text('自动找源'), findsOneWidget);
        expect(find.text('B 影片 1'), findsNothing);
        expect(adapter.calls.where((key) => key == 'B1'), hasLength(1));
      },
    );
  }

  testWidgets(
    'temporary source survives tab switches and falls back when removed',
    (tester) async {
      await show(tester);
      adapter.pending['C']!.complete(_result('C'));
      await tester.pumpAndSettle();
      active.value = false;
      await tester.pump();
      active.value = true;
      await tester.pumpAndSettle();
      expect(find.text('C 影片 1'), findsOneWidget);
      sources = sources.where((s) => s.id != 'C').toList();
      container.invalidate(vodSourceRegistryProvider);
      await tester.pumpAndSettle();
      expect(find.text('临时'), findsNothing);
      expect(find.text('自动找源'), findsOneWidget);
      expect(adapter.calls.where((key) => key == 'B1'), hasLength(1));
    },
  );

  for (final back in [false, true]) {
    testWidgets(
      'cancel through ${back ? "system back" : "button"} prevents a late switch and automatic retry',
      (tester) async {
        await show(tester);
        expect(find.text('取消探测'), findsOneWidget);
        if (back) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.text('取消探测'));
        }
        await tester.pumpAndSettle();
        expect(find.text('搜索').hitTestable(), findsOneWidget);
        adapter.pending['B']!.complete(_result('B'));
        await tester.pumpAndSettle();
        expect(find.text('B 影片 1'), findsNothing);
        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();
        expect(adapter.calls, ['A1', 'B1', 'C1', 'D1', 'A1']);
        await tester.tap(find.text('自动找源'));
        await tester.pump();
        await tester.pump();
        expect(find.text('取消探测'), findsOneWidget);
        await tester.tap(find.text('取消探测'));
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'leaving the tab invalidates pending results and does not run a second round',
    (tester) async {
      await show(tester);
      expect(find.text('取消探测'), findsOneWidget);
      active.value = false;
      await tester.pumpAndSettle();
      adapter.pending['C']!.complete(_result('C'));
      active.value = true;
      await tester.pumpAndSettle();
      expect(find.text('取消探测'), findsNothing);
      expect(find.text('C 影片 1'), findsNothing);
      expect(adapter.calls.where((s) => s == 'B1'), hasLength(1));
    },
  );

  testWidgets(
    'a fully filtered first page recovers page two and survives category navigation',
    (tester) async {
      await show(tester, filtered: true);
      await tester.pumpAndSettle();
      expect(find.text('A 影片 2'), findsOneWidget);
      expect(adapter.calls, ['A1', 'A2']);
      await tester.tap(find.text('A频道'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      expect(find.text('A 影片 2'), findsOneWidget);
      expect(adapter.calls, ['A1', 'A2', 'A1']);
    },
  );

  testWidgets(
    'a user can persist the displayed temporary source without reloading it',
    (tester) async {
      await show(tester);
      expect(find.text('取消探测'), findsOneWidget);
      adapter.pending['D']!.complete(_result('D'));
      await tester.pumpAndSettle();
      await tester.tap(indicator);
      await tester.pumpAndSettle();
      await tester.tap(find.text('将源D设为默认'));
      await tester.pumpAndSettle();
      expect(find.text('临时'), findsNothing);
      expect(find.text('D 影片 1'), findsOneWidget);
      expect(adapter.calls.where((s) => s == 'D1'), hasLength(1));
      expect(
        (await SharedPreferences.getInstance()).getString(
          'selected_vod_source_id',
        ),
        'D',
      );
    },
  );

  testWidgets(
    'failed persistence leaves the default and temporary selection intact',
    (tester) async {
      await show(tester);
      adapter.pending['D']!.complete(_result('D'));
      await tester.pumpAndSettle();
      await tester.tap(indicator);
      await tester.pumpAndSettle();
      SharedPreferencesStorePlatform.instance = _ReadOnlyPreferences();
      SharedPreferences.resetStatic();
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      await tester.tap(find.text('将源D设为默认'));
      await tester.pumpAndSettle();
      expect(find.text('来源切换失败，请重试'), findsOneWidget);
      expect(container.read(selectedVodSourceProvider).value?.id, 'A');
      expect(find.text('将源D设为默认'), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString(
          'selected_vod_source_id',
        ),
        isNull,
      );
    },
  );

  testWidgets('exhaustion leaves manual actions and the original error', (
    tester,
  ) async {
    await show(tester, ids: 'ABC');
    expect(find.text('取消探测'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('取消探测'), findsNothing);
    expect(find.textContaining('本次未找到'), findsOneWidget);
    expect(find.textContaining('首屏超时'), findsOneWidget);
    expect(find.text('切换来源'), findsOneWidget);
    expect(adapter.calls, ['A1', 'B1', 'C1']);
  });
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/data/vod_source/vod_source_config.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/data/vod_source/vod_source_customization_store.dart';
import 'package:jive/data/vod_source/vod_source_customization_provider.dart';
import 'package:jive/domain/vod_source_customization.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/shared/source_selector.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/features/settings/source_management_page.dart';

List<VodSource> _sources(int count) => List.generate(
  count,
  (i) => VodSource(
    id: 's$i',
    name: '源$i',
    baseUri: Uri.parse('https://api.s$i.example.com/api.php/provide/vod'),
    adapterType: 'mac_cms_v10',
  ),
);

Future<void> _pumpSheet(
  WidgetTester tester, {
  required List<VodSource> sources,
  String? selectedId,
  double textScale = 1,
  ThemeData? theme,
  VodSourceCustomizationStore? store,
  VideoRepository? repository,
  SourceHealthService? healthService,
}) async {
  final container = ProviderContainer(
    overrides: [
      if (repository != null)
        videoRepositoryProvider.overrideWithValue(repository),
      if (healthService != null)
        sourceHealthServiceProvider.overrideWithValue(healthService),
      if (store != null)
        vodSourceCustomizationStoreProvider.overrideWithValue(store),
      vodSourceRegistryProvider.overrideWith(
        (ref) async => VodSourceRegistry(sources, {}),
      ),
    ],
  );
  await container.read(vodSourceRegistryProvider.future);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  SourceSelectorSheet.show(context, selectedId: selectedId),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

VodSource _site({
  required String id,
  required String name,
  String adapterType = 'syncnext_plugin',
}) => VodSource(
  id: id,
  name: name,
  baseUri: Uri.parse('https://$id.example.com'),
  adapterType: adapterType,
  notification: '画质更高',
);

Future<void> _enterManagement(WidgetTester tester) async {
  if (find.text('管理来源').hitTestable().evaluate().isNotEmpty) {
    await tester.tap(find.text('管理来源').hitTestable());
    await tester.pumpAndSettle();
  }
}

Future<void> _openSourceMenu(WidgetTester tester, String id) async {
  await _enterManagement(tester);
  await tester.tap(find.byKey(ValueKey('source-menu-$id')));
}

Future<void> _pinSource(WidgetTester tester, String id) async {
  await _openSourceMenu(tester, id);
  await tester.pumpAndSettle();
  await tester.tap(find.text('置顶'));
  await tester.pumpAndSettle();
}

double _sheetPixels(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey('source-list')),
        matching: find.byType(Scrollable),
      ),
    )
    .position
    .pixels;

class _FailingStore extends VodSourceCustomizationStore {
  bool fail = true;
  @override
  Future<VodSourceCustomizations> load() async => VodSourceCustomizations();
  @override
  Future<void> save(VodSourceCustomizations value) async {
    if (fail) throw StateError('disk full');
    await super.save(value);
  }
}

class _SlowStore extends VodSourceCustomizationStore {
  final completion = Completer<void>();
  @override
  Future<VodSourceCustomizations> load() async => VodSourceCustomizations();
  @override
  Future<void> save(VodSourceCustomizations value) => completion.future;
}

class _CheckRepository implements VideoRepository {
  final pending = <String, Completer<VideoPage>>{};
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) => pending.putIfAbsent(source.id, Completer<VideoPage>.new).future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ProbeRepository extends _CheckRepository
    implements HealthAwareVideoRepository {
  final requestedSizes = <int?>[];

  @override
  Future<VideoPage> fetchPageWithHealth(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
    int? pageSize,
    Duration? timeout,
    Future<void>? abortTrigger,
    bool Function()? timedOut,
    void Function()? onDispatch,
    bool automatic = false,
  }) {
    requestedSizes.add(pageSize);
    return fetchPage(source, page: page);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'one management entry can enable and disable a restricted source',
    (tester) async {
      final sources = [
        _site(id: 'demo05', name: '示例动画', adapterType: 'age_v2'),
        _site(id: 'demo15', name: '示例影库', adapterType: 'mac_cms_v10'),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            vodSourceConfigProvider.overrideWith((ref) async => sources),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => SourceSelectorSheet.show(context),
                  child: const Text('打开来源'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开来源'));
      await tester.pumpAndSettle();
      expect(find.text('示例动画').hitTestable(), findsOneWidget);
      expect(find.text('网络受限 · 1'), findsNothing);
      expect(find.text('示例影库'), findsNothing);
      await tester.tap(find.text('管理来源'));
      await tester.pumpAndSettle();
      expect(find.text('管理更多来源'), findsNothing);
      await tester.tap(find.byTooltip('展开网络受限'));
      await tester.pumpAndSettle();
      expect(find.text('网络受限 · 1'), findsOneWidget);
      final toggle = find.byKey(const ValueKey('source-access-demo15'));
      expect(tester.widget<Switch>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).value, isTrue);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.text('网络受限 · 1'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('示例动画')).dy,
        lessThan(tester.getTopLeft(find.text('示例影库')).dy),
      );

      await tester.tap(find.text('管理来源'));
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.text('网络受限 · 1'), findsNothing);
      expect(find.text('示例影库'), findsNothing);
    },
  );

  testWidgets(
    'management follows the published catalog without adding retired sources',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'vod_source_config_remote_cache':
            '{"sources":[{"id":"demo01","name":"示例片库","baseUri":"https://example.org"}]}',
      });
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: SourceManagementPage())),
      );
      await tester.pumpAndSettle();
      expect(find.text('示例片库'), findsOneWidget);
      expect(find.text('旧来源甲'), findsNothing);
      expect(find.text('旧来源乙'), findsNothing);
      expect(find.textContaining('当前不可用 ·'), findsNothing);
    },
  );

  testWidgets(
    'quick probe samples all enabled sources and publishes each result as it arrives',
    (tester) async {
      final repo = _ProbeRepository();
      final sources = [..._sources(3), _site(id: 'site', name: '站点')];
      await _pumpSheet(tester, sources: sources, repository: repo);
      await tester.tap(find.text('快速检测'));
      await tester.pump();
      expect(repo.requestedSizes, [3, 3, 3, 3]);
      expect(repo.pending.keys, contains('site'));
      repo.pending['s0']!.complete(
        const VideoPage(
          items: [Video(id: '1', title: '影片')],
          page: 1,
          pageCount: 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('有样本'), findsOneWidget);
      expect(find.text('检测 1/4'), findsOneWidget);
      repo.pending['s1']!.completeError(TimeoutException('timeout'));
      repo.pending['s2']!.completeError(const FormatException());
      repo.pending['site']!.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await tester.pumpAndSettle();
      expect(find.text('超时'), findsOneWidget);
      expect(find.text('检测失败'), findsOneWidget);
      expect(find.text('快速检测'), findsOneWidget);
      expect(find.text('样本无内容'), findsOneWidget);
    },
  );

  testWidgets('closing the picker during a probe stops queued sources', (
    tester,
  ) async {
    final repo = _ProbeRepository();
    await _pumpSheet(tester, sources: _sources(6), repository: repo);
    await tester.tap(find.text('快速检测'));
    await tester.pump();
    expect(repo.pending.length, 4);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    for (final request in repo.pending.values) {
      request.complete(const VideoPage(items: [], page: 1, pageCount: 1));
    }
    await tester.pumpAndSettle();
    expect(repo.requestedSizes.length, 4);
    expect(find.text('打开'), findsOneWidget);
  });

  for (final dark in [false, true]) {
    testWidgets(
      'current source has an inline highlight in ${dark ? 'dark' : 'light'} mode',
      (tester) async {
        await _pumpSheet(
          tester,
          sources: _sources(2),
          selectedId: 's1',
          theme: dark ? buildDarkTheme() : buildLightTheme(),
        );
        Finder row(String id) => find.byKey(ValueKey('source-row-$id'));
        expect(
          find.descendant(of: row('s1'), matching: find.text('当前')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: row('s0'), matching: find.text('当前')),
          findsNothing,
        );
        Color? rowColor(String id) => tester
            .widget<Material>(
              find
                  .descendant(of: row(id), matching: find.byType(Material))
                  .first,
            )
            .color;
        expect(rowColor('s1'), isNot(rowColor('s0')));
        expect(
          tester.getSize(row('s1')).height,
          tester.getSize(row('s0')).height,
        );
      },
    );
  }

  testWidgets(
    'selector shortcuts pin and edit notes without selecting a source',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'selected_vod_source_id': 's0',
        VodSourceCustomizationStore.storageKey:
            '{"schemaVersion":1,"sources":{"s1":{"displayName":"别名","tags":["movie"],"note":"旧备注"}}}',
      });
      await _pumpSheet(
        tester,
        sources: _sources(3),
        selectedId: 's0',
        textScale: 1.3,
      );
      final menu = find.byKey(const ValueKey('source-quick-menu-s1'));
      expect(tester.getSize(menu).width, greaterThanOrEqualTo(44));
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      Future<void> choose(String label) async {
        await tester.tap(menu);
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
      }

      await choose('置顶');
      await tester.pumpAndSettle();
      expect(find.text('选择来源'), findsOneWidget);
      expect(find.byIcon(Icons.push_pin), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('别名')).dy,
        greaterThan(tester.getTopLeft(find.text('源0')).dy),
      );

      await choose('编辑备注');
      await tester.pumpAndSettle();
      expect(find.text('编辑备注'), findsOneWidget);
      expect(find.byKey(const ValueKey('source-display-name')), findsNothing);
      expect(find.byType(FilterChip), findsNWidgets(4));
      final movie = find.widgetWithText(FilterChip, '电影');
      final variety = find.widgetWithText(FilterChip, '综艺');
      expect(tester.widget<FilterChip>(movie).selected, isTrue);
      expect(tester.widget<FilterChip>(variety).selected, isFalse);
      await tester.tap(variety);
      await tester.pumpAndSettle();
      final note = find.byKey(const ValueKey('source-note'));
      expect(tester.widget<TextField>(note).controller!.text, '旧备注');
      await tester.enterText(note, '新备注');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('选择来源'), findsOneWidget);
      expect(find.text('新备注'), findsOneWidget);
      expect(find.byIcon(Icons.push_pin), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('selected_vod_source_id'), 's0');

      await _openSourceMenu(tester, 's1');
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(note).controller!.text, '新备注');
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '电影'))
            .selected,
        isTrue,
      );
      expect(tester.widget<FilterChip>(variety).selected, isTrue);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      await choose('编辑备注');
      await tester.pumpAndSettle();
      await tester.enterText(note, '');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('api.s1.example.com'), findsNothing);
      await choose('取消置顶');
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.push_pin), findsNothing);
      expect(prefs.getString('selected_vod_source_id'), 's0');
    },
  );

  testWidgets(
    'single source menu opens an automatic diagnostic and can close back to its inline result',
    (tester) async {
      final repository = _CheckRepository();
      await _pumpSheet(tester, sources: _sources(1), repository: repository);
      await _openSourceMenu(tester, 's0');
      await tester.pumpAndSettle();
      await tester.tap(find.text('检测来源'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text('来源健康记录'), findsOneWidget);
      expect(find.text('取消检测'), findsOneWidget);
      repository.pending['s0']!.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.textContaining('列表可用'), findsOneWidget);
      expect(find.textContaining('源0：列表检测成功'), findsNothing);
      expect(find.text('搜索尚未验证'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.textContaining('列表可用'), findsOneWidget);
    },
  );

  testWidgets(
    'settings probes only the tapped source and leaves a disabled source disabled',
    (tester) async {
      final repository = _CheckRepository();
      final sources = _sources(2);
      sources[1] = sources[1].withAccess(enabled: false, search: true);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            videoRepositoryProvider.overrideWithValue(repository),
            vodSourceRegistryProvider.overrideWith(
              (_) async => VodSourceRegistry(sources, {}),
            ),
          ],
          child: const MaterialApp(home: SourceManagementPage()),
        ),
      );
      await tester.pumpAndSettle();

      final probe = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == '探测源1',
      );
      final row = find.byKey(const ValueKey('managed-source-s1'));
      final toggle = find.byKey(const ValueKey('source-access-s1'));
      await tester.tap(probe);
      await tester.pump();
      await tester.pump();

      expect(repository.pending.keys, unorderedEquals(['s1']));
      expect(tester.widget<IconButton>(probe).onPressed, isNull);
      expect(
        find.descendant(of: row, matching: find.text('列表检测中')),
        findsOneWidget,
      );
      expect(find.text('来源健康记录'), findsNothing);

      repository.pending['s1']!.completeError(TimeoutException('timeout'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: row, matching: find.text('列表检测失败')),
        findsOneWidget,
      );
      expect(find.text('列表检测失败'), findsOneWidget);
      expect(tester.widget<IconButton>(probe).onPressed, isNotNull);
      expect(tester.widget<Switch>(toggle).value, isFalse);
    },
  );

  testWidgets(
    'a collapsed management group probes its own sources without expanding',
    (tester) async {
      final repository = _CheckRepository();
      final sources = [
        _site(id: 'demo01', name: '示例片库', adapterType: 'mac_cms_v10'),
        _site(
          id: 'demo15',
          name: '示例影库',
          adapterType: 'mac_cms_v10',
        ).withAccess(enabled: false, search: true),
        _site(id: 'demo17', name: '示例资源', adapterType: 'mac_cms_v10'),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            videoRepositoryProvider.overrideWithValue(repository),
            vodSourceRegistryProvider.overrideWith(
              (_) async => VodSourceRegistry(sources, {}),
            ),
          ],
          child: const MaterialApp(home: SourceManagementPage()),
        ),
      );
      await tester.pumpAndSettle();

      final probe = find.byTooltip('检测网络受限（2 个来源）');
      final expand = find.byTooltip('展开网络受限');
      expect(find.text('示例影库'), findsNothing);
      expect(tester.getCenter(probe).dx, lessThan(tester.getCenter(expand).dx));
      await tester.tap(probe);
      await tester.pump();
      await tester.pump();

      expect(repository.pending.keys, unorderedEquals(['demo15', 'demo17']));
      expect(find.text('示例影库'), findsNothing);
      expect(expand, findsOneWidget);
      repository.pending['demo15']!.completeError(TimeoutException('timeout'));
      repository.pending['demo17']!.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await tester.pumpAndSettle();

      await tester.tap(expand);
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('managed-source-demo15'));
      expect(
        find.descendant(of: row, matching: find.text('列表检测失败')),
        findsOneWidget,
      );
      expect(find.textContaining('列表可用'), findsOneWidget);
      final toggle = find.byKey(const ValueKey('source-access-demo15'));
      expect(tester.widget<Switch>(toggle).value, isFalse);
    },
  );

  testWidgets(
    'settings batch action cancels queued sources and shows the remaining count',
    (tester) async {
      final repository = _CheckRepository();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            videoRepositoryProvider.overrideWithValue(repository),
            vodSourceRegistryProvider.overrideWith(
              (_) async => VodSourceRegistry(_sources(4), {}),
            ),
          ],
          child: const MaterialApp(home: SourceManagementPage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('检测已开启来源'));
      await tester.pump();
      await tester.pump();
      expect(find.text('检测列表中 · 剩余 4 个'), findsOneWidget);
      await tester.tap(find.text('取消排队'));
      await tester.pump();
      expect(find.text('检测列表中 · 剩余 2 个'), findsOneWidget);
      for (final request in repository.pending.values) {
        request.complete(const VideoPage(items: [], page: 1, pageCount: 1));
      }
      await tester.pumpAndSettle();
      expect(repository.pending, hasLength(2));
      expect(find.text('检测已开启来源').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('batch check reports each result without a duplicate header', (
    tester,
  ) async {
    final repository = _CheckRepository();
    await _pumpSheet(tester, sources: _sources(2), repository: repository);
    await _enterManagement(tester);
    await tester.tap(find.text('检测已开启来源'));
    await tester.pump();
    await tester.pump();
    repository.pending['s0']!.complete(
      const VideoPage(items: [], page: 1, pageCount: 1),
    );
    repository.pending['s1']!.completeError(TimeoutException('timeout'));
    await tester.pumpAndSettle();
    expect(find.textContaining('列表检测完成：'), findsNothing);
    expect(find.textContaining('列表可用'), findsOneWidget);
    expect(find.text('列表检测失败'), findsOneWidget);
    expect(find.text('搜索尚未验证'), findsNWidgets(2));
  });

  testWidgets('latest shared list result replaces an older legacy indicator', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'source_health_s0':
          '{"ok":true,"latencyMs":12,"checkedAt":"2026-10-17T12:00:00"}',
    });
    final service = SourceHealthService(
      preferences: SharedPreferences.getInstance,
    );
    addTearDown(service.dispose);
    await service.ready;
    final source = _sources(1).single;
    try {
      await service.observe(
        source,
        SourceCapability.list,
        () => Future<VideoPage>.error(TimeoutException('timeout')),
      );
    } on TimeoutException {
      // The actual UI must prefer the newer failure over the old successful check.
    }
    await _pumpSheet(tester, sources: [source], healthService: service);
    await _enterManagement(tester);
    expect(find.text('列表检测失败'), findsOneWidget);
    expect(find.textContaining('列表可用'), findsNothing);
  });

  testWidgets(
    'clearing health does not redisplay an old compatibility result',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'source_health_s0':
            '{"ok":true,"latencyMs":12,"checkedAt":"2026-10-28T12:00:00"}',
      });
      final service = SourceHealthService(
        clock: () => DateTime(2026, 10, 29),
        preferences: SharedPreferences.getInstance,
      );
      addTearDown(service.dispose);
      await _pumpSheet(tester, sources: _sources(1), healthService: service);
      await _enterManagement(tester);
      expect(find.textContaining('列表可用'), findsOneWidget);
      await tester.tap(find.text('搜索尚未验证'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除健康记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.textContaining('列表可用'), findsNothing);
    },
  );

  testWidgets('management stays in the selector and cannot switch sources', (
    tester,
  ) async {
    await _pumpSheet(tester, sources: _sources(3), selectedId: 's0');
    expect(find.byKey(const ValueKey('source-menu-s1')), findsNothing);
    await tester.tap(find.text('管理来源'));
    await tester.pumpAndSettle();
    expect(find.byType(SourceSelectorSheet), findsOneWidget);
    expect(find.byType(SourceManagementPage), findsNothing);
    expect(find.text('完成'), findsOneWidget);
    await tester.tap(find.text('源1'));
    await tester.pumpAndSettle();
    expect(
      (await SharedPreferences.getInstance()).getString(
        'selected_vod_source_id',
      ),
      isNull,
    );
    await _pinSource(tester, 's1');
    expect(
      tester.getTopLeft(find.text('源1')).dy,
      lessThan(tester.getTopLeft(find.text('源0')).dy),
    );
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('source-menu-s1')), findsNothing);
    await tester.tap(find.text('源1'));
    await tester.pumpAndSettle();
    expect(find.byType(SourceSelectorSheet), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getString(
        'selected_vod_source_id',
      ),
      's1',
    );
  });

  testWidgets('bottoming is persistent reversible and exclusive with pinning', (
    tester,
  ) async {
    await _pumpSheet(tester, sources: _sources(3), selectedId: 's0');
    await tester.tap(find.text('管理来源'));
    await tester.pumpAndSettle();
    await _openSourceMenu(tester, 's0');
    await tester.pumpAndSettle();
    await tester.tap(find.text('置底'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('源0')).dy,
      greaterThan(tester.getTopLeft(find.text('源2')).dy),
    );
    expect(
      (await SharedPreferences.getInstance()).getString(
        'selected_vod_source_id',
      ),
      isNull,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('源0')).dy,
      lessThan(tester.getTopLeft(find.text('源2')).dy),
    );
    await tester.tap(find.text('管理来源'));
    await tester.pumpAndSettle();
    await _pinSource(tester, 's0');
    expect(
      tester.getTopLeft(find.text('源0')).dy,
      lessThan(tester.getTopLeft(find.text('源1')).dy),
    );
    await _openSourceMenu(tester, 's0');
    await tester.pumpAndSettle();
    expect(find.text('置底'), findsOneWidget);
    await tester.tap(find.text('置底'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('源0')).dy,
      greaterThan(tester.getTopLeft(find.text('源2')).dy),
    );
    await _openSourceMenu(tester, 's0');
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消置底'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('源0')).dy,
      lessThan(tester.getTopLeft(find.text('源1')).dy),
    );
  });

  testWidgets(
    'saving a dismissed editor does not pop the underlying selector',
    (tester) async {
      final store = _SlowStore();
      await _pumpSheet(
        tester,
        sources: _sources(1),
        selectedId: 's0',
        store: store,
      );
      await _openSourceMenu(tester, 's0');
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('source-note')),
        '保存中返回',
      );
      await tester.tap(find.text('保存'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 20));
      store.completion.complete();
      await tester.pumpAndSettle();
      expect(find.byType(SourceSelectorSheet), findsOneWidget);
      expect(find.text('编辑来源'), findsNothing);
    },
  );

  testWidgets('pinning a scrolled source reveals its new position', (
    tester,
  ) async {
    await _pumpSheet(tester, sources: _sources(30), selectedId: 's0');
    await _enterManagement(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('source-menu-s25')));
    await tester.pumpAndSettle();
    expect(_sheetPixels(tester), greaterThan(0));
    await _pinSource(tester, 's25');
    expect(_sheetPixels(tester), 0);
    expect(find.text('源25').hitTestable(), findsOneWidget);
  });

  testWidgets('mode changes keep the same source in view', (tester) async {
    await _pumpSheet(tester, sources: _sources(30), selectedId: 's0');
    await Scrollable.ensureVisible(
      tester.element(find.text('源25')),
      alignment: .5,
    );
    await tester.pumpAndSettle();
    final source = find.text('源25').hitTestable();
    expect(source, findsOneWidget);
    await _enterManagement(tester);
    expect(source, findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(source, findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
  });

  testWidgets('removed bottom sources can be cleared from an empty directory', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      VodSourceCustomizationStore.storageKey:
          '{"schemaVersion":1,"demotedSourceIds":["removed"]}',
    });
    await _pumpSheet(tester, sources: []);
    await _enterManagement(tester);
    await tester.tap(find.text('已不可用的个性化来源（1）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('已不可用的个性化来源'), findsNothing);
    final raw = (await SharedPreferences.getInstance()).getString(
      VodSourceCustomizationStore.storageKey,
    )!;
    expect(raw, isNot(contains('removed')));
  });

  testWidgets('long aliases fit the home source button on narrow screens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      VodSourceCustomizationStore.storageKey:
          '{"schemaVersion":1,"sources":{"s0":{"displayName":"这是一个用于验证来源名称最大长度的超长中文私人别名测试文本"}}}',
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vodSourceRegistryProvider.overrideWith(
            (ref) async => VodSourceRegistry(_sources(1), {}),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                const Text('Jive'),
                const Spacer(),
                const SourceIndicatorButton(overrideSelectedId: 's0'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'removing the last tag clears an old filter before adding new tags',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        VodSourceCustomizationStore.storageKey:
            '{"schemaVersion":1,"sources":{"s0":{"tags":["variety"]}}}',
      });
      await _pumpSheet(tester, sources: _sources(2), selectedId: 's0');
      await tester.tap(find.byKey(const ValueKey('source-tag-filter')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('source-tag-variety')));
      await tester.pumpAndSettle();
      await _openSourceMenu(tester, 's0');
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterChip, '综艺'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      await _openSourceMenu(tester, 's0');
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterChip, '电影'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('源0'), findsOneWidget);
      expect(find.text('源1'), findsOneWidget);
      expect(find.text('筛选'), findsOneWidget);
    },
  );

  testWidgets('tag menu opens below its button and marks the active filter', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      VodSourceCustomizationStore.storageKey:
          '{"schemaVersion":1,"sources":{"s0":{"tags":["movie"]}}}',
    });
    await _pumpSheet(tester, sources: _sources(2), selectedId: 's0');

    final filter = find.byKey(const ValueKey('source-tag-filter'));
    final movie = find.byKey(const ValueKey('source-tag-movie'));
    Finder checkmark(Finder option) =>
        find.descendant(of: option, matching: find.byIcon(Icons.check_rounded));

    final filterBottom = tester.getBottomLeft(filter).dy;
    await tester.tap(filter);
    await tester.pumpAndSettle();
    final all = find.widgetWithText(PopupMenuItem<String>, '全部');
    expect(tester.getTopLeft(all).dy, greaterThan(filterBottom));
    expect(checkmark(all), findsOneWidget);
    expect(checkmark(movie), findsNothing);

    await tester.tap(movie);
    await tester.pumpAndSettle();
    await tester.tap(filter);
    await tester.pumpAndSettle();
    expect(checkmark(movie), findsOneWidget);
    expect(checkmark(all), findsNothing);
  });

  testWidgets('mode changes preserve personal tag filtering', (tester) async {
    SharedPreferences.setMockInitialValues({
      VodSourceCustomizationStore.storageKey:
          '{"schemaVersion":1,"sources":{"s0":{"tags":["movie"]},"site":{"tags":["movie"]}}}',
    });
    await _pumpSheet(
      tester,
      sources: [
        ..._sources(2),
        _site(id: 'site', name: '高清源'),
      ],
      selectedId: 's0',
    );
    await tester.tap(find.byKey(const ValueKey('source-tag-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('source-tag-movie')));
    await tester.pumpAndSettle();
    await _enterManagement(tester);
    expect(find.text('高清源').hitTestable(), findsOneWidget);
    expect(find.text('源0').hitTestable(), findsOneWidget);
    expect(find.text('源1'), findsNothing);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('高清源').hitTestable(), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('source-tag-filter')),
        matching: find.text('电影'),
      ),
      findsOneWidget,
    );
    expect(find.byType(SourceManagementPage), findsNothing);
  });

  testWidgets('failed save retains input and can be retried', (tester) async {
    final store = _FailingStore();
    await _pumpSheet(
      tester,
      sources: _sources(1),
      selectedId: 's0',
      store: store,
    );
    await _openSourceMenu(tester, 's0');
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('source-display-name')),
      '保留输入',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(find.text('保留输入'), findsOneWidget);
    store.fail = false;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('保留输入'), findsOneWidget);
    expect(find.text('编辑来源'), findsNothing);
  });

  testWidgets('restoring a source clears annotations and pinning only', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      VodSourceCustomizationStore.storageKey:
          '{"schemaVersion":1,"sources":{"s1":{"displayName":"别名","tags":["movie"],"note":"老片全"}},"pinnedSourceIds":["s1"]}',
      'selected_vod_source_id': 's0',
    });
    await _pumpSheet(tester, sources: _sources(2), selectedId: 's0');
    await _openSourceMenu(tester, 's1');
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复此源设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复'));
    await tester.pumpAndSettle();
    expect(find.text('别名'), findsNothing);
    expect(find.text('老片全'), findsNothing);
    expect(find.text('源1'), findsOneWidget);
    expect(find.byKey(const ValueKey('source-tag-movie')), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getString(
        'selected_vod_source_id',
      ),
      's0',
    );
  });

  testWidgets('tagged sources and editor fit narrow screens with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      VodSourceCustomizationStore.storageKey:
          '{"schemaVersion":1,"sources":{"s0":{"displayName":"这是比较长的私人来源名称","tags":["movie","series","animation","variety"],"note":"这是一条比较长的私人备注用于测试显示"}}}',
    });
    await _pumpSheet(
      tester,
      sources: _sources(2),
      selectedId: 's0',
      textScale: 2,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('source-tag-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('source-tag-variety')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _openSourceMenu(tester, 's0');
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('edits personal tags and filters without selecting a source', (
    tester,
  ) async {
    await _pumpSheet(tester, sources: _sources(3), selectedId: 's0');
    await _openSourceMenu(tester, 's1');
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('source-display-name')),
      '综艺库',
    );
    await tester.enterText(find.byKey(const ValueKey('source-note')), ' 更新快 ');
    await tester.tap(find.widgetWithText(FilterChip, '综艺'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('综艺库'), findsOneWidget);
    expect(find.text('更新快'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('source-tag-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('source-tag-variety')));
    await tester.pumpAndSettle();
    expect(find.text('源0'), findsNothing);
    expect(find.text('综艺库'), findsOneWidget);
    expect(find.byType(SourceSelectorSheet), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getString(
        'selected_vod_source_id',
      ),
      isNull,
    );
    await tester.tap(find.byKey(const ValueKey('source-tag-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('source-tag-movie')));
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有标记为电影'), findsOneWidget);
    await tester.tap(find.text('显示全部'));
    await tester.pumpAndSettle();
    expect(find.text('源0'), findsOneWidget);
  });

  testWidgets(
    'pinning changes list order without selecting and survives reopening',
    (tester) async {
      await _pumpSheet(tester, sources: _sources(3), selectedId: 's0');
      await _enterManagement(tester);
      await _pinSource(tester, 's2');
      expect(
        tester.getTopLeft(find.text('源2')).dy,
        lessThan(tester.getTopLeft(find.text('源0')).dy),
      );
      expect(
        (await SharedPreferences.getInstance()).getString(
          'selected_vod_source_id',
        ),
        isNull,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('源2')).dy,
        lessThan(tester.getTopLeft(find.text('源1')).dy),
      );
      expect(
        (await SharedPreferences.getInstance()).getString(
          VodSourceCustomizationStore.storageKey,
        ),
        contains('s2'),
      );
    },
  );

  testWidgets('cancel discards edits and manage opens the same source list', (
    tester,
  ) async {
    await _pumpSheet(tester, sources: _sources(2), selectedId: 's0');
    await _openSourceMenu(tester, 's0');
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('source-display-name')),
      '未保存',
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('未保存'), findsNothing);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('选择来源'), findsOneWidget);
    expect(find.text('源0').hitTestable(), findsOneWidget);
  });
  testWidgets('sheet caps its width and stays centered on wide screens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpSheet(tester, sources: _sources(3), selectedId: 's0');

    final rect = tester.getRect(find.byType(SourceSelectorSheet));
    expect(rect.width, lessThanOrEqualTo(600));
    expect(rect.center.dx, closeTo(640, 1));
  });

  testWidgets('focus moves into the sheet when it opens', (tester) async {
    await _pumpSheet(tester, sources: _sources(3), selectedId: 's0');

    final sheetScope = FocusScope.of(
      tester.element(find.byType(SourceSelectorSheet)),
    );
    final primary = FocusManager.instance.primaryFocus;
    expect(primary, isNotNull);
    expect(
      primary == sheetScope || primary!.ancestors.contains(sheetScope),
      isTrue,
    );
  });

  testWidgets('source sheet puts the selected source above available sources', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      VodSourceCustomizationStore.storageKey:
          '{"schemaVersion":1,"pinnedSourceIds":["demo12"]}',
    });
    final sources = [
      ..._sources(30),
      _site(id: 'demo12', name: '示例资源甲', adapterType: 'mac_cms_v10'),
    ];
    await _pumpSheet(tester, sources: sources, selectedId: 's25');

    final selected = find.text('源25');
    expect(selected.hitTestable(), findsOneWidget);
    expect(selected, findsOneWidget);
    expect(_sheetPixels(tester), 0);
    expect(
      tester.getBottomLeft(selected).dy,
      lessThan(tester.getTopLeft(find.text('示例资源甲')).dy),
    );
  });

  testWidgets(
    'source sheet stays at the top when the first source is selected',
    (tester) async {
      final sources = _sources(30);
      await _pumpSheet(tester, sources: sources, selectedId: 's0');

      expect(_sheetPixels(tester), 0);
    },
  );

  testWidgets('source sheet groups enabled sources by availability', (
    tester,
  ) async {
    await _pumpSheet(
      tester,
      sources: [
        ..._sources(1),
        _site(id: 'demo12', name: '示例资源甲', adapterType: 'mac_cms_v10'),
        _site(id: 'demo05', name: '示例动画', adapterType: 'age_v2'),
        _site(id: 'demo28', name: '示例资源乙', adapterType: 'mac_cms_v10'),
      ],
      selectedId: 's0',
    );

    expect(find.byType(TabBar), findsNothing);
    final rows = ['源0', '可用 · 2', '示例动画', '示例资源甲', '部分可用 · 1', '示例资源乙'];
    for (var i = 1; i < rows.length; i++) {
      expect(
        tester.getTopLeft(find.text(rows[i - 1])).dy,
        lessThan(tester.getTopLeft(find.text(rows[i])).dy),
      );
    }
  });

  testWidgets(
    'source sheet shows other sources when a site source is selected',
    (tester) async {
      await _pumpSheet(
        tester,
        sources: [
          ..._sources(2),
          _site(id: 'demo14', name: '示例站点'),
        ],
        selectedId: 'demo14',
      );

      expect(find.text('示例站点'), findsOneWidget);
      expect(find.text('源0'), findsOneWidget);
    },
  );
}

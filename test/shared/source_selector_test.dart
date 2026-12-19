import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/data/vod_source/vod_source_customization_store.dart';
import 'package:jive/data/vod_source/vod_source_customization_provider.dart';
import 'package:jive/domain/vod_source_customization.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/shared/source_selector.dart';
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
  if (find.text('管理').hitTestable().evaluate().isNotEmpty) {
    await tester.tap(find.text('管理').hitTestable());
    await tester.pumpAndSettle();
  }
}

Future<void> _openSourceMenu(WidgetTester tester, String id) async {
  await _enterManagement(tester);
  await tester.tap(find.byKey(ValueKey('source-menu-$id')));
}

double _sheetPixels(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey('source-list-collection')),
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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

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
      final pin = find.byKey(const ValueKey('source-pin-s1'));
      final edit = find.byKey(const ValueKey('source-edit-note-s1'));
      expect(tester.getSize(pin).width, greaterThanOrEqualTo(44));
      expect(tester.getSize(edit).width, greaterThanOrEqualTo(44));
      await tester.tap(pin);
      await tester.pumpAndSettle();
      expect(find.text('选择来源'), findsOneWidget);
      expect(find.byTooltip('取消置顶别名'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('别名')).dy,
        lessThan(tester.getTopLeft(find.text('源0')).dy),
      );

      await tester.tap(edit);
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
      expect(find.byTooltip('取消置顶别名'), findsOneWidget);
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
      await tester.tap(edit);
      await tester.pumpAndSettle();
      await tester.enterText(note, '');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('api.s1.example.com'), findsOneWidget);
      await tester.tap(pin);
      await tester.pumpAndSettle();
      expect(find.byTooltip('置顶别名'), findsOneWidget);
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

  testWidgets('batch check reports each result without a duplicate header', (
    tester,
  ) async {
    final repository = _CheckRepository();
    await _pumpSheet(tester, sources: _sources(2), repository: repository);
    await _enterManagement(tester);
    await tester.tap(find.text('检测全部列表'));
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
    await tester.tap(find.text('管理'));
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
    await tester.tap(find.byKey(const ValueKey('source-pin-s1')));
    await tester.pumpAndSettle();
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
    await tester.tap(find.text('管理'));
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
      greaterThan(tester.getTopLeft(find.text('源2')).dy),
    );
    await tester.tap(find.text('管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('source-pin-s0')));
    await tester.pumpAndSettle();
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
    await _pumpSheet(tester, sources: _sources(30), selectedId: 's25');
    expect(_sheetPixels(tester), greaterThan(0));
    await _enterManagement(tester);
    await tester.tap(find.byKey(const ValueKey('source-pin-s25')));
    await tester.pumpAndSettle();
    expect(_sheetPixels(tester), 0);
    expect(find.text('源25').hitTestable(), findsOneWidget);
  });

  testWidgets('mode changes retain the source scroll offset', (tester) async {
    await _pumpSheet(tester, sources: _sources(30), selectedId: 's25');
    final before = _sheetPixels(tester);
    await _enterManagement(tester);
    expect(_sheetPixels(tester), before);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(_sheetPixels(tester), before);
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
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '全部'))
            .selected,
        isTrue,
      );
    },
  );

  testWidgets('mode changes preserve filtering and the selected site tab', (
    tester,
  ) async {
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
    await tester.tap(find.byKey(const ValueKey('source-tag-movie')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('高清站'));
    await tester.pumpAndSettle();
    await _enterManagement(tester);
    expect(find.text('高清源').hitTestable(), findsOneWidget);
    expect(find.text('源0').hitTestable(), findsNothing);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('高清源').hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('source-tag-movie')))
          .selected,
      isTrue,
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
      await tester.tap(find.byKey(const ValueKey('source-pin-s2')));
      await tester.pumpAndSettle();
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
        lessThan(tester.getTopLeft(find.text('源0')).dy),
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

  testWidgets('source sheet scrolls the selected source into view', (
    tester,
  ) async {
    final sources = _sources(30);
    await _pumpSheet(tester, sources: sources, selectedId: 's25');

    expect(_sheetPixels(tester), greaterThan(0));
    final sheetRect = tester.getRect(find.byType(SourceSelectorSheet));
    final selectedRect = tester.getRect(find.text('源25'));
    expect(selectedRect.top, greaterThanOrEqualTo(sheetRect.top));
    expect(selectedRect.bottom, lessThanOrEqualTo(sheetRect.bottom));
  });

  testWidgets(
    'source sheet stays at the top when the first source is selected',
    (tester) async {
      final sources = _sources(30);
      await _pumpSheet(tester, sources: sources, selectedId: 's0');

      expect(_sheetPixels(tester), 0);
    },
  );

  testWidgets('source sheet splits collection and site sources into tabs', (
    tester,
  ) async {
    await _pumpSheet(
      tester,
      sources: [
        ..._sources(2),
        _site(id: 'age', name: '新 AGE', adapterType: 'age_v2'),
        _site(id: 'dbku', name: '独播库'),
      ],
      selectedId: 's0',
    );

    expect(find.text(SourceSelectorSheet.collectionTabLabel), findsOneWidget);
    expect(find.text(SourceSelectorSheet.siteTabLabel), findsOneWidget);
    expect(find.text('源0'), findsOneWidget);
    expect(find.textContaining('不一定稳定').hitTestable(), findsNothing);

    await tester.tap(find.text(SourceSelectorSheet.siteTabLabel));
    await tester.pumpAndSettle();
    expect(find.text('独播库'), findsOneWidget);
    expect(find.text('新 AGE'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('新 AGE')).dy,
      lessThan(tester.getTopLeft(find.text('独播库')).dy),
    );
    expect(
      find.textContaining(SourceSelectorSheet.siteTabHint).hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets(
    'source sheet opens the site tab when a site source is selected',
    (tester) async {
      await _pumpSheet(
        tester,
        sources: [
          ..._sources(2),
          _site(id: 'dbku', name: '独播库'),
        ],
        selectedId: 'dbku',
      );

      expect(find.text('独播库'), findsOneWidget);
      expect(
        find.textContaining(SourceSelectorSheet.siteTabHint).hitTestable(),
        findsOneWidget,
      );
    },
  );
}

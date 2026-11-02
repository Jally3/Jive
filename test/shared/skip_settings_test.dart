import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jive/data/playback/skip_policy.dart';
import 'package:jive/data/playback/autoplay_preferences.dart';
import 'package:jive/shared/skip_settings.dart';
import 'package:jive/shared/app_toast.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import '../data/playback/skip_policy_transactions_test.dart'
    show FailingPreferences;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<ProviderContainer> mount(
    WidgetTester tester, {
    Future<void> Function(bool)? onMark,
    Duration? duration,
    ValueChanged<SkipPolicyEdit>? onSaved,
    double textScale = 1,
  }) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(20),
              child: SkipSettingsBlock(
                videoGlobalId: 'a',
                duration: duration,
                onMarkCurrentPosition: onMark,
                onSaved: onSaved,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return c;
  }

  testWidgets('toolbar aligns both state arrows to their trailing edges', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await mount(tester);
    expect(find.text('连播'), findsOneWidget);
    for (final key in ['skip-intro-button', 'skip-outro-button']) {
      final button = find.byKey(ValueKey(key));
      final arrow = find.descendant(
        of: button,
        matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
      );
      expect(
        tester.getRect(button).right - tester.getRect(arrow).right,
        lessThanOrEqualTo(12),
      );
    }
    expect(
      tester.getRect(find.byKey(const ValueKey('auto-play-next-switch'))).top,
      tester.getRect(find.byKey(const ValueKey('skip-intro-button'))).top,
    );
  });

  testWidgets(
    'presets use a compact aligned menu and a separate custom dialog',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final container = await mount(tester);
      final intro = find.byKey(const ValueKey('skip-intro-button'));
      final anchor = tester.getRect(intro);
      await tester.tap(intro);
      await tester.pumpAndSettle();
      final menu = find.byKey(const ValueKey('app-anchored-menu-surface'));
      expect(tester.getSize(menu).width, lessThan(220));
      expect(tester.getRect(menu).left, closeTo(anchor.left, 1));
      expect(find.text('跳过片头'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('skip-intro-custom')));
      await tester.pumpAndSettle();
      expect(menu, findsNothing);
      expect(find.byType(Dialog), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(container.read(skipPolicyProvider('a')).value, const SkipPolicy());
    },
  );

  testWidgets(
    'large text wraps the toolbar and grows the menu without overflow',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await mount(tester, textScale: 1.8);
      expect(tester.takeException(), isNull);
      final intro = find.byKey(const ValueKey('skip-intro-button'));
      final toggle = find.byKey(const ValueKey('auto-play-next-switch'));
      expect(
        tester.getRect(toggle).top,
        greaterThanOrEqualTo(tester.getRect(intro).bottom),
      );
      await tester.tap(intro);
      await tester.pumpAndSettle();
      final menu = tester.getRect(
        find.byKey(const ValueKey('app-anchored-menu-surface')),
      );
      expect(menu.left, greaterThanOrEqualTo(12));
      expect(menu.right, lessThanOrEqualTo(308));
      expect(menu.width, greaterThan(132));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'autoplay has a separate accessible target and toggles from its label',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final container = await mount(tester);
      final toggle = tester.getSemantics(
        find.byKey(const ValueKey('auto-play-next-switch')),
      );
      expect(
        toggle.rect.height,
        lessThan(tester.getSize(find.byType(SkipSettingsBlock)).height),
      );
      await tester.tap(find.byKey(const ValueKey('auto-play-next-switch')));
      await tester.pumpAndSettle();
      expect(container.read(autoPlayNextProvider).value, false);
      await tester.tap(find.byKey(const ValueKey('auto-play-next-switch')));
      await tester.pumpAndSettle();
      expect(container.read(autoPlayNextProvider).value, true);
      semantics.dispose();
    },
  );

  testWidgets(
    'detail presets have eight second undo independent of ordinary toast',
    (tester) async {
      final c = await mount(tester);
      await tester.tap(find.byKey(const ValueKey('skip-intro-button')));
      await tester.pumpAndSettle();
      expect(find.text('当前位置作为片头结束'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('skip-intro-30')));
      await tester.pumpAndSettle();
      expect(c.read(skipPolicyProvider('a')).value?.introSeconds, 30);
      final context = tester.element(find.byType(SkipSettingsBlock));
      showAppToast(context, '下载开始');
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('撤销'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(c.read(skipPolicyProvider('a')).value?.introSeconds, 0);
    },
  );

  testWidgets('undo expires eight seconds after saving', (tester) async {
    await mount(tester);
    await tester.tap(find.byKey(const ValueKey('skip-intro-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('skip-intro-30')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 7));
    expect(find.text('撤销'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('撤销'), findsNothing);
  });

  testWidgets('custom conflict remains editable and retries with valid input', (
    tester,
  ) async {
    final c = await mount(tester, duration: const Duration(seconds: 100));
    await tester.tap(find.byKey(const ValueKey('skip-intro-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('skip-intro-custom')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '100');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('片头与片尾时长冲突，请至少保留 2 秒正片'), findsOneWidget);
    expect(find.text('100'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '92');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(c.read(skipPolicyProvider('a')).value?.introSeconds, 92);
    await tester.pump(const Duration(seconds: 8));
  });

  testWidgets('player marker closes picker then invokes position capture', (
    tester,
  ) async {
    bool? marked;
    await mount(tester, onMark: (intro) async => marked = intro);
    await tester.tap(find.byKey(const ValueKey('skip-outro-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('标记当前位置'));
    await tester.pumpAndSettle();
    expect(marked, isFalse);
    expect(find.text('当前位置作为片尾开始'), findsNothing);
  });
  testWidgets(
    'preset failed write stays open and retries with last successful value',
    (tester) async {
      final platform = FailingPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      SharedPreferences.resetStatic();
      final c = await mount(tester);
      platform.fail = true;
      await tester.tap(find.byKey(const ValueKey('skip-intro-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('skip-intro-30')));
      await tester.pumpAndSettle();
      expect(find.text('保存失败，请重试'), findsOneWidget);
      expect(c.read(skipPolicyProvider('a')).value, const SkipPolicy());
      platform.fail = false;
      await tester.tap(find.byKey(const ValueKey('skip-intro-30')));
      await tester.pumpAndSettle();
      expect(c.read(skipPolicyProvider('a')).value?.introSeconds, 30);
      await tester.pump(const Duration(seconds: 8));
    },
  );

  testWidgets(
    'saved callback survives a responsive layout change without a duplicate notice',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      SkipPolicyEdit? edit;
      final c = await mount(tester, onSaved: (value) => edit = value);
      await tester.tap(find.byKey(const ValueKey('skip-intro-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('skip-intro-custom')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '600');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(edit?.seconds, 600);
      expect(find.text('自动播放下一集'), findsOneWidget);
      expect(find.text('撤销'), findsNothing);
      expect(
        await c.read(skipPolicyProvider('a').notifier).undo(edit!),
        isTrue,
      );
    },
  );
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/app/widgets/floating_nav_bar.dart';

import '../../support/navigation_frames.dart';

Future<void> _pumpNav(
  WidgetTester tester, {
  required ValueNotifier<int> selected,
  bool showUpdateDot = false,
  bool reducedMotion = false,
  bool highContrast = false,
  double textScale = 1,
  ValueChanged<int>? onSelect,
}) => tester.pumpWidget(
  MaterialApp(
    theme: buildDarkTheme(),
    home: MediaQuery(
      data: MediaQueryData(
        disableAnimations: reducedMotion,
        highContrast: highContrast,
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(
        bottomNavigationBar: ValueListenableBuilder<int>(
          valueListenable: selected,
          builder: (context, index, _) => FloatingNavBar(
            selectedIndex: index,
            onSelect: onSelect ?? (value) => selected.value = value,
            showUpdateDot: showUpdateDot,
          ),
        ),
      ),
    ),
  ),
);

void main() {
  final impact = find.byKey(const ValueKey('nav-tab-shatter'));
  const htmlTiming = bool.fromEnvironment('JIVE_NAV_SHATTER_HTML_TIMING');
  const nearRecoilPeak = Duration(milliseconds: (htmlTiming ? 165 : 210) + 82);
  const farRecoilPeak = Duration(milliseconds: (htmlTiming ? 205 : 250) + 82);

  testWidgets('high contrast uses a solid surface and exposes tap semantics', (
    tester,
  ) async {
    final selected = ValueNotifier(0);
    addTearDown(selected.dispose);
    final semantics = tester.ensureSemantics();
    await _pumpNav(
      tester,
      selected: selected,
      highContrast: true,
      textScale: 2,
    );

    expect(find.byKey(const ValueKey('nav-backlight')), findsNothing);
    final surface = find.byKey(const ValueKey('floating-nav-surface'));
    expect(tester.widget<Material>(surface).color, AppPalette.dark.surface);
    expect(tester.getSize(surface).height, greaterThan(60));
    expect(
      tester.getSemantics(find.text('我的')),
      matchesSemantics(
        label: '我的',
        isButton: true,
        hasSelectedState: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets(
    'resizing cancels the flight and the next tap uses the new layout',
    (tester) async {
      final selected = ValueNotifier(0);
      addTearDown(selected.dispose);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1;
      await _pumpNav(tester, selected: selected);

      await tester.tap(find.text('我的'));
      await tester.pump();
      await tester.pump();
      expect(impact, findsOneWidget);
      tester.view.physicalSize = const Size(300, 680);
      await tester.pump();
      await tester.pump();
      expect(impact, findsNothing);

      await tester.tap(find.text('搜索'));
      await tester.pump();
      await tester.pump();
      expect(impact, findsOneWidget);
      await tester.pump(nearRecoilPeak);
      final icon = find.byKey(const ValueKey('bottom-nav-icon-scale-1'));
      expect(
        tester.widget<Transform>(icon).transform.getMaxScaleOnAxis(),
        greaterThan(1.1),
      );
    },
  );

  testWidgets('route coverage and background clear the effect without replay', (
    tester,
  ) async {
    final selected = ValueNotifier(0);
    addTearDown(selected.dispose);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await _pumpNav(tester, selected: selected);

    await tester.tap(find.text('搜索'));
    await tester.pump();
    await tester.pump();
    expect(impact, findsOneWidget);
    final context = tester.element(find.text('首页'));
    showDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(content: Text('覆盖导航')),
    );
    await tester.pump();
    expect(impact, findsNothing);
    Navigator.of(context).pop();
    await pumpNavigationFrames(tester);
    expect(impact, findsNothing);

    await tester.tap(find.text('我的'));
    await tester.pump();
    await tester.pump();
    expect(impact, findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(impact, findsNothing);
    expect(selected.value, 2);
  });

  testWidgets(
    'direct taps switch immediately and recoil only the impact icon',
    (tester) async {
      final selected = ValueNotifier(0);
      addTearDown(selected.dispose);
      await _pumpNav(tester, selected: selected, showUpdateDot: true);
      final label = find.text('我的');
      final badge = find.byKey(const ValueKey('bottom-nav-update-dot'));
      await tester.tap(label);
      expect(selected.value, 2);
      await tester.pump();
      await tester.pump();
      final labelPosition = tester.getCenter(label);
      final badgePosition = tester.getCenter(badge);
      final icon = find.byKey(const ValueKey('bottom-nav-icon-scale-2'));
      await tester.pump(farRecoilPeak);
      expect(impact, findsOneWidget);
      expect(
        tester.widget<Transform>(icon).transform.getMaxScaleOnAxis(),
        greaterThan(1.1),
      );
      expect(tester.getCenter(label), labelPosition);
      expect(tester.getCenter(badge), badgePosition);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<Transform>(icon).transform.getMaxScaleOnAxis(), 1);
    },
  );

  testWidgets(
    'repeat and programmatic changes skip the effect and rapid taps retarget it',
    (tester) async {
      final selected = ValueNotifier(0);
      addTearDown(selected.dispose);
      final tapped = <int>[];
      await _pumpNav(
        tester,
        selected: selected,
        onSelect: (index) {
          tapped.add(index);
          selected.value = index;
        },
      );
      await tester.tap(find.text('首页'));
      await tester.pump();
      expect(tapped, [0]);
      expect(impact, findsNothing);
      selected.value = 2;
      await tester.pump();
      expect(impact, findsNothing);
      await tester.tap(find.text('搜索'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(impact, findsOneWidget);
      await tester.tap(find.text('首页'));
      await tester.pump();
      await tester.pump();
      await tester.pump(farRecoilPeak);
      double scale(int index) => tester
          .widget<Transform>(
            find.byKey(ValueKey('bottom-nav-icon-scale-$index')),
          )
          .transform
          .getMaxScaleOnAxis();
      expect(tapped, [0, 1, 0]);
      expect(scale(0), greaterThan(1.1));
      expect(scale(1), 1);
      await _pumpNav(tester, selected: selected, reducedMotion: true);
      expect(impact, findsNothing);
      expect(scale(0), 1);
      await tester.tap(find.text('我的'));
      await tester.pump();
      expect(selected.value, 2);
      expect(impact, findsNothing);
    },
  );
}

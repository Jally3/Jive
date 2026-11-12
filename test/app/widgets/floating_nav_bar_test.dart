import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/app/widgets/floating_nav_bar.dart';
import 'package:jive/app/widgets/nav_reflection.dart';

import '../../support/navigation_frames.dart';

NavReflectionColors _colors(WidgetTester tester) =>
    (tester
                .widget<CustomPaint>(
                  find.byKey(const ValueKey('nav-reflection')),
                )
                .painter!
            as NavReflectionPainter)
        .controller
        .colors;

Animation<double> _breath(WidgetTester tester) =>
    (tester
                .widget<CustomPaint>(
                  find.byKey(const ValueKey('nav-backlight')),
                )
                .painter!
            as NavBacklightPainter)
        .breath;

Future<void> _pumpNav(
  WidgetTester tester, {
  required ValueNotifier<int> selected,
  required ValueNotifier<double> distance,
  bool showUpdateDot = false,
  bool reducedMotion = false,
  ValueChanged<int>? onSelect,
}) => tester.pumpWidget(
  MaterialApp(
    theme: buildDarkTheme(),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: reducedMotion),
      child: Scaffold(
        bottomNavigationBar: ValueListenableBuilder<int>(
          valueListenable: selected,
          builder: (context, index, _) => FloatingNavBar(
            selectedIndex: index,
            onSelect: onSelect ?? (value) => selected.value = value,
            showUpdateDot: showUpdateDot,
            scrollDistance: distance,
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

  testWidgets(
    'resizing cancels the flight and the next tap uses the new layout',
    (tester) async {
      final selected = ValueNotifier(0);
      final distance = ValueNotifier(0.0);
      addTearDown(selected.dispose);
      addTearDown(distance.dispose);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1;
      await _pumpNav(tester, selected: selected, distance: distance);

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
    final distance = ValueNotifier(0.0);
    addTearDown(selected.dispose);
    addTearDown(distance.dispose);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await _pumpNav(tester, selected: selected, distance: distance);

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
      final distance = ValueNotifier(0.0);
      addTearDown(selected.dispose);
      addTearDown(distance.dispose);
      await _pumpNav(
        tester,
        selected: selected,
        distance: distance,
        showUpdateDot: true,
      );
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
      final distance = ValueNotifier(0.0);
      addTearDown(selected.dispose);
      addTearDown(distance.dispose);
      final tapped = <int>[];
      await _pumpNav(
        tester,
        selected: selected,
        distance: distance,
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
      await _pumpNav(
        tester,
        selected: selected,
        distance: distance,
        reducedMotion: true,
      );
      expect(impact, findsNothing);
      expect(scale(0), 1);
      await tester.tap(find.text('我的'));
      await tester.pump();
      expect(selected.value, 2);
      expect(impact, findsNothing);
    },
  );

  testWidgets('backlight breathes without changing the selected palette', (
    tester,
  ) async {
    final selected = ValueNotifier(0);
    final distance = ValueNotifier(0.0);
    addTearDown(selected.dispose);
    addTearDown(distance.dispose);
    await _pumpNav(tester, selected: selected, distance: distance);
    final backlight = find.byKey(const ValueKey('nav-backlight'));
    expect(backlight, findsOneWidget);
    final breath = _breath(tester);
    final initialPhase = breath.value;
    final initialColors = _colors(tester);
    await tester.pump(const Duration(milliseconds: 900));
    expect(breath.value, greaterThan(initialPhase));
    expect(_colors(tester), initialColors);
  });

  testWidgets('backlight pauses while the app is in the background', (
    tester,
  ) async {
    final selected = ValueNotifier(0);
    final distance = ValueNotifier(0.0);
    addTearDown(selected.dispose);
    addTearDown(distance.dispose);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await _pumpNav(tester, selected: selected, distance: distance);
    await tester.pump(const Duration(milliseconds: 450));
    final breath = _breath(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final paused = breath.value;
    await tester.pump(const Duration(seconds: 2));
    expect(breath.value, paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(breath.value, isNot(paused));
  });

  testWidgets('a covering route pauses backlight until navigation returns', (
    tester,
  ) async {
    final selected = ValueNotifier(0);
    final distance = ValueNotifier(0.0);
    addTearDown(selected.dispose);
    addTearDown(distance.dispose);
    await _pumpNav(tester, selected: selected, distance: distance);
    final breath = _breath(tester);
    final navigator = Navigator.of(tester.element(find.text('首页')));
    navigator.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('覆盖页面'))),
    );
    await pumpNavigationFrames(tester);
    final covered = breath.value;
    await tester.pump(const Duration(seconds: 1));
    expect(breath.value, covered);
    expect((breath as AnimationController).isAnimating, isFalse);
    navigator.pop();
    await pumpNavigationFrames(tester);
    final returned = breath.value;
    await tester.pump(const Duration(milliseconds: 450));
    expect(breath.value, isNot(returned));
  });

  testWidgets('a modal dialog pauses breathing until it closes', (
    tester,
  ) async {
    final selected = ValueNotifier(0);
    final distance = ValueNotifier(0.0);
    addTearDown(selected.dispose);
    addTearDown(distance.dispose);
    await _pumpNav(tester, selected: selected, distance: distance);
    final breath = _breath(tester) as AnimationController;
    final context = tester.element(find.text('首页'));
    showDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(content: Text('确认操作')),
    );
    await pumpNavigationFrames(tester);
    expect(breath.isAnimating, isFalse);
    final paused = breath.value;
    await tester.pump(const Duration(seconds: 1));
    expect(breath.value, paused);
    Navigator.of(context).pop();
    await pumpNavigationFrames(tester);
    expect(breath.isAnimating, isTrue);
  });

  testWidgets('rebuilds and tapping the active tab preserve the reflection', (
    tester,
  ) async {
    final selected = ValueNotifier(0);
    final distance = ValueNotifier(0.0);
    addTearDown(selected.dispose);
    addTearDown(distance.dispose);
    await _pumpNav(tester, selected: selected, distance: distance);
    final initial = _colors(tester);
    await _pumpNav(
      tester,
      selected: selected,
      distance: distance,
      showUpdateDot: true,
    );
    expect(find.byKey(const ValueKey('bottom-nav-update-dot')), findsOneWidget);
    expect(_colors(tester), initial);
    await tester.tap(find.text('首页'));
    await pumpNavigationFrames(tester);
    expect(_colors(tester), initial);

    await tester.tap(find.text('我的'));
    await pumpNavigationFrames(tester);
    expect(selected.value, 2);
    expect(_colors(tester), isNot(initial));
    final inProfile = _colors(tester);
    distance.value = 120;
    await tester.pump();
    expect(_colors(tester), inProfile);
  });

  testWidgets(
    'reduced motion keeps scrolling static and switches tabs at once',
    (tester) async {
      final selected = ValueNotifier(0);
      final distance = ValueNotifier(0.0);
      addTearDown(selected.dispose);
      addTearDown(distance.dispose);
      await _pumpNav(
        tester,
        selected: selected,
        distance: distance,
        reducedMotion: true,
      );
      final initial = _colors(tester);
      final breath = _breath(tester);
      expect((breath as AnimationController).isAnimating, isFalse);
      distance.value = 120;
      await tester.pump();
      expect(_colors(tester), initial);
      await tester.tap(find.text('我的'));
      await tester.pump();
      final switched = _colors(tester);
      expect(switched, isNot(initial));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_colors(tester), switched);
      await pumpNavigationFrames(tester);
      expect(_colors(tester), switched);
      expect(breath.value, 0);
    },
  );
}

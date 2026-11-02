import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/shared/app_anchored_menu.dart';

void main() {
  testWidgets(
    'menu moves above when the requested content does not fit below',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: const Alignment(0, .25),
              child: Builder(
                builder: (context) => TextButton(
                  key: const ValueKey('short-bottom-anchor'),
                  onPressed: () => showAppAnchoredMenu<void>(
                    anchorContext: context,
                    width: 140,
                    preferredHeight: 228,
                    builder: (_) => const SizedBox(height: 228),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );
      final anchor = find.byKey(const ValueKey('short-bottom-anchor'));
      await tester.tap(anchor);
      await tester.pumpAndSettle();
      final menu = find.byKey(const ValueKey('app-anchored-menu-surface'));
      expect(tester.getRect(menu).bottom, lessThan(tester.getRect(anchor).top));
      expect(tester.getSize(menu).height, 228);
    },
  );

  testWidgets('menu is rounded, centered on its anchor and slides downward', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 100,
              height: 48,
              child: Builder(
                builder: (anchorContext) => OutlinedButton(
                  key: const ValueKey('anchor'),
                  onPressed: () => showAppAnchoredMenu<void>(
                    anchorContext: anchorContext,
                    width: 220,
                    builder: (_) => const SizedBox(height: 120),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('anchor')));
    await tester.pump();
    final surface = find.byKey(const ValueKey('app-anchored-menu-surface'));
    final startTop = tester.getTopLeft(surface).dy;
    await tester.pump(const Duration(milliseconds: 180));
    final endTop = tester.getTopLeft(surface).dy;

    final material = tester.widget<Material>(surface);
    final shape = material.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(16));
    expect(endTop, greaterThan(startTop));
    expect(
      tester.getCenter(surface).dx,
      closeTo(tester.getCenter(find.byKey(const ValueKey('anchor'))).dx, 0.1),
    );
  });

  testWidgets('menu can follow the anchor width and respect a maximum', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 260,
              height: 48,
              child: Builder(
                builder: (anchorContext) => OutlinedButton(
                  key: const ValueKey('wide-anchor'),
                  onPressed: () => showAppAnchoredMenu<void>(
                    anchorContext: anchorContext,
                    matchAnchorWidth: true,
                    maxWidth: 200,
                    builder: (_) => const SizedBox(height: 120),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('wide-anchor')));
    await tester.pumpAndSettle();

    expect(
      tester
          .getSize(find.byKey(const ValueKey('app-anchored-menu-surface')))
          .width,
      200,
    );
  });
}

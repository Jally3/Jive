import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/shared/episode_grid.dart';

Future<void> _pumpGrid(
  WidgetTester tester, {
  double width = 390,
  double scale = 1,
  List<String>? names,
  ValueChanged<int>? onTap,
}) async {
  final labels =
      names ??
      List.generate(
        13,
        (index) => index.isEven ? '第${index + 1}集' : '第${index + 100}集',
      );
  await tester.pumpWidget(
    MaterialApp(
      theme: buildLightTheme(),
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 844),
          textScaler: TextScaler.linear(scale),
        ),
        child: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: width,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: EpisodeGrid(
                    episodes: [
                      for (var i = 0; i < labels.length; i++)
                        Episode(id: '$i', name: labels[i], url: ''),
                    ],
                    selectedIndex: 2,
                    onEpisodeTap: onTap ?? (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('natural-width pills stay left aligned with fixed spacing', (
    tester,
  ) async {
    await _pumpGrid(tester);
    final chips = find.byType(ChoiceChip);
    final grid = tester.getRect(find.byType(EpisodeGrid));
    expect(grid.width, 358);
    expect(
      tester.getSize(chips.at(1)).width,
      greaterThan(tester.getSize(chips.first).width),
    );
    final rows = <double, List<Rect>>{};
    for (var i = 0; i < chips.evaluate().length; i++) {
      final rect = tester.getRect(chips.at(i));
      rows.putIfAbsent(rect.top, () => []).add(rect);
    }
    expect(rows.length, greaterThan(1));
    double? previousBottom;
    for (final row in rows.values) {
      expect(row.first.left, closeTo(grid.left, .01));
      for (var i = 1; i < row.length; i++) {
        expect(row[i].left - row[i - 1].right, closeTo(8, .01));
      }
      if (previousBottom != null) {
        expect(row.first.top - previousBottom, closeTo(8, .01));
      }
      previousBottom = row.first.bottom;
    }
    expect(tester.takeException(), isNull);
  });

  for (final config in [(320.0, 1.0), (390.0, 2.0), (240.0, 3.0)]) {
    testWidgets('natural flow fits width ${config.$1} at scale ${config.$2}', (
      tester,
    ) async {
      await _pumpGrid(tester, width: config.$1, scale: config.$2);
      final chips = find.byType(ChoiceChip);
      final grid = tester.getRect(find.byType(EpisodeGrid));
      for (var i = 0; i < chips.evaluate().length; i++) {
        final rect = tester.getRect(chips.at(i));
        expect(rect.left, greaterThanOrEqualTo(grid.left - .01));
        expect(rect.right, lessThanOrEqualTo(grid.right + .01));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'one long name does not widen or increase the height of other pills',
    (tester) async {
      const longName = '第100集 大结局特别篇（完整版）';
      await _pumpGrid(tester, names: ['第1集', '第2集', longName, '第4集']);
      final first = tester.getRect(find.widgetWithText(ChoiceChip, '第1集'));
      final last = tester.getRect(find.widgetWithText(ChoiceChip, '第4集'));
      final grid = tester.getRect(find.byType(EpisodeGrid));
      expect(first.width, lessThan(grid.width / 2));
      expect(first.height, lessThanOrEqualTo(48));
      expect(last.height, first.height);
      expect(last.width, first.width);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('selection semantics and original tap index are preserved', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    int? tapped;
    await _pumpGrid(
      tester,
      names: ['第1集', '第2集', '第3集'],
      onTap: (index) => tapped = index,
    );
    final current = find.widgetWithText(ChoiceChip, '第3集');
    expect(tester.widget<ChoiceChip>(current).selected, isTrue);
    expect(tester.widget<ChoiceChip>(current).showCheckmark, isFalse);
    expect(
      tester.getSemantics(current).getSemanticsData().label,
      contains('第3集'),
    );
    await tester.tap(find.widgetWithText(ChoiceChip, '第2集'));
    expect(tapped, 1);
    expect(find.byType(Scrollable), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('empty episodes do not create buttons', (tester) async {
    await _pumpGrid(tester, names: []);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

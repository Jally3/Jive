import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/app/theme.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/features/detail/widgets/detail_episodes_section.dart';
import 'package:jive/shared/episode_grid.dart';

void main() {
  for (final reversed in [false, true]) {
    testWidgets(
      'grouped grid maps ${reversed ? 'descending' : 'ascending'} taps to original episode indices',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final video = Video(
          id: 'series',
          title: '测试剧集',
          episodes: List.generate(
            250,
            (index) => Episode(id: '$index', name: '第${index + 1}集', url: ''),
          ),
        );
        int? tapped;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildLightTheme(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: DetailEpisodesSection(
                    video: video,
                    selected: 119,
                    reversed: reversed,
                    expandedGroups: const {1},
                    onToggleReversed: () {},
                    onToggleGroup: (_) {},
                    onEpisodeTap: (index) => tapped = index,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.byType(ChoiceChip), findsNWidgets(3));
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '第120集'))
              .selected,
          isTrue,
        );
        await tester.tap(find.text('全部'));
        await tester.pump();
        expect(find.byType(EpisodeGrid), findsOneWidget);
        final chips = find.byType(ChoiceChip);
        final first = tester.getRect(chips.first);
        final rowBounds = List.generate(
          chips.evaluate().length,
          (index) => tester.getRect(chips.at(index)),
        ).takeWhile((bounds) => bounds.top == first.top).toList();
        final grid = tester.getRect(find.byType(EpisodeGrid));
        expect(rowBounds.length, inInclusiveRange(1, 5));
        expect(first.left, closeTo(grid.left, .01));
        for (var i = 1; i < rowBounds.length; i++) {
          expect(rowBounds[i].left - rowBounds[i - 1].right, closeTo(8, .01));
        }
        final current = find.widgetWithText(ChoiceChip, '第120集');
        expect(tester.widget<ChoiceChip>(current).selected, isTrue);
        await tester.ensureVisible(current);
        await tester.tap(current);
        expect(tapped, 119);
        expect(find.byType(Scrollable), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

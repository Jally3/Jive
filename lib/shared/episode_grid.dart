import 'package:flutter/material.dart';

import '../app/theme.dart';
import '../domain/video.dart';

/// Natural-width episode pills flowing from the start of each row.
/// Scrolling and display order belong to the caller.
class EpisodeGrid extends StatelessWidget {
  const EpisodeGrid({
    super.key,
    required this.episodes,
    required this.selectedIndex,
    required this.onEpisodeTap,
  });

  final List<Episode> episodes;
  final int selectedIndex;
  final ValueChanged<int> onEpisodeTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.start,
        spacing: 8,
        runSpacing: 8,
        children: [
          for (var index = 0; index < episodes.length; index++)
            ChoiceChip(
              label: Text(episodes[index].name),
              selected: index == selectedIndex,
              selectedColor: colors.accent,
              labelStyle: TextStyle(
                color: index == selectedIndex
                    ? colors.onAccent
                    : colors.secondary,
              ),
              showCheckmark: false,
              onSelected: (_) => onEpisodeTap(index),
            ),
        ],
      ),
    );
  }
}

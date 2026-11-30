import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../../app/theme.dart';
import '../../../shared/episode_grid.dart';
import '../../../domain/video.dart';
import '../../../shared/app_states.dart';

/// 默认预览选中集附近的剧集，展开后支持倒序和每百集分组。
class DetailEpisodesSection extends StatefulWidget {
  const DetailEpisodesSection({
    super.key,
    required this.video,
    required this.selected,
    required this.reversed,
    required this.expandedGroups,
    required this.onToggleReversed,
    required this.onToggleGroup,
    required this.onEpisodeTap,
  });

  /// 剧集超过该数量时按每组 100 集折叠展示。
  static const int groupSize = 100;

  final Video video;
  final int selected;
  final bool reversed;
  final Set<int> expandedGroups;
  final VoidCallback onToggleReversed;
  final void Function(int group) onToggleGroup;
  final void Function(int index) onEpisodeTap;

  @override
  State<DetailEpisodesSection> createState() => _DetailEpisodesSectionState();
}

class _DetailEpisodesSectionState extends State<DetailEpisodesSection> {
  bool _showAll = false;
  Video get video => widget.video;
  int get selected => widget.selected;
  bool get reversed => widget.reversed;

  @override
  Widget build(BuildContext context) {
    final longList = video.episodes.length > 4;
    final displayIndex = reversed
        ? video.episodes.length - 1 - selected
        : selected;
    final start = longList
        ? (displayIndex - 1).clamp(0, video.episodes.length - 3)
        : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '剧集',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            Text(
              '${video.episodes.length} 集',
              style: TextStyle(color: context.appColors.secondary),
            ),
            if (longList)
              TextButton(
                onPressed: () => setState(() => _showAll = !_showAll),
                child: Text(_showAll ? '收起' : '全部'),
              ),
            if (video.episodes.length > 1 && (!longList || _showAll))
              TextButton.icon(
                onPressed: widget.onToggleReversed,
                style: TextButton.styleFrom(
                  foregroundColor: context.appColors.secondary,
                ),
                icon: Icon(Icons.swap_vert, size: 18),
                label: Text(reversed ? '正序' : '倒序'),
              ),
          ],
        ),
        SizedBox(height: 12),
        if (video.episodes.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 32),
            child: AppEmptyView(message: '暂时没有可用剧集'),
          )
        else if (longList && !_showAll)
          _episodeGrid(video, start, start + 3)
        else if (video.episodes.length <= DetailEpisodesSection.groupSize)
          _episodeGrid(video, 0, video.episodes.length)
        else
          _epsGroups(context, video),
      ],
    );
  }

  /// 超过 100 集时按 100 集一组折叠展示，默认只展开选中集所在分组。
  Widget _epsGroups(BuildContext context, Video video) {
    final total = video.episodes.length;
    final groupCount =
        (total + DetailEpisodesSection.groupSize - 1) ~/
        DetailEpisodesSection.groupSize;
    return Column(
      children: [
        for (var g = 0; g < groupCount; g++) ...[
          _epsGroupHeader(context, total, g),
          if (widget.expandedGroups.contains(g))
            Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: _episodeGrid(
                video,
                g * DetailEpisodesSection.groupSize,
                math.min((g + 1) * DetailEpisodesSection.groupSize, total),
              ),
            ),
        ],
      ],
    );
  }

  Widget _epsGroupHeader(BuildContext context, int total, int group) {
    final start = group * DetailEpisodesSection.groupSize;
    final end = math.min(start + DetailEpisodesSection.groupSize, total);
    // 显示顺序对应的实际集号范围（倒序时组内集号从大到小）。
    final first = reversed ? total - start : start + 1;
    final last = reversed ? total - end + 1 : end;
    final lo = math.min(first, last);
    final hi = math.max(first, last);
    final isExpanded = widget.expandedGroups.contains(group);
    return InkWell(
      onTap: () => widget.onToggleGroup(group),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '第 $lo–$hi 集',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: context.appColors.secondary,
                ),
              ),
            ),
            Icon(
              isExpanded ? Icons.expand_less : Icons.expand_more,
              size: 20,
              color: context.appColors.secondary,
            ),
          ],
        ),
      ),
    );
  }

  /// 渲染显示顺序区间 [start, end)，点击时映射回原始剧集索引。
  Widget _episodeGrid(Video video, int start, int end) {
    int originalIndex(int index) =>
        reversed ? video.episodes.length - 1 - (start + index) : start + index;
    final displaySelected = reversed
        ? video.episodes.length - 1 - selected
        : selected;
    return EpisodeGrid(
      episodes: [
        for (var i = 0; i < end - start; i++) video.episodes[originalIndex(i)],
      ],
      selectedIndex: displaySelected - start,
      onEpisodeTap: (index) => widget.onEpisodeTap(originalIndex(index)),
    );
  }
}

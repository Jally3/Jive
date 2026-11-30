import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app/theme.dart';
import '../../../domain/playback_selection.dart';
import '../../../domain/video.dart';
import '../../../shared/skip_settings.dart';
import '../../../shared/episode_grid.dart';
import '../../../data/playback/skip_policy.dart';

/// 竖屏（非全屏）状态下播放器下方的信息面板：整部简介 + 选集列表。
class PlayerInfoPanel extends StatefulWidget {
  const PlayerInfoPanel({
    super.key,
    required this.video,
    required this.current,
    required this.onEpisodeTap,
    this.duration,
    this.onMarkCurrentPosition,
    this.onSkipSaved,
  });

  final Video video;
  final Episode current;
  final ValueChanged<Episode> onEpisodeTap;
  final Duration? duration;
  final ValueChanged<SkipPolicyEdit>? onSkipSaved;
  final Future<void> Function(bool)? onMarkCurrentPosition;

  @override
  State<PlayerInfoPanel> createState() => _PlayerInfoPanelState();
}

class _PlayerInfoPanelState extends State<PlayerInfoPanel> {
  /// 剧集超过该数量时按每组 100 集折叠展示，与详情页一致。
  static const int _epsGroupSize = 100;

  bool expanded = false;
  bool _reversed = false;
  late Set<int> _expandedEpsGroups;

  int get _currentIndex =>
      indexOfEpisode(widget.video.episodes, widget.current) ?? 0;

  @override
  void initState() {
    super.initState();
    _expandedEpsGroups = {_currentGroup};
  }

  @override
  void didUpdateWidget(PlayerInfoPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.current.identity != widget.current.identity ||
        oldWidget.current.id != widget.current.id ||
        oldWidget.current.name != widget.current.name ||
        oldWidget.video.episodes.length != widget.video.episodes.length) {
      _expandedEpsGroups.add(_currentGroup);
    }
  }

  int _reverseIndexIfNeeded(int index) =>
      _reversed ? widget.video.episodes.length - 1 - index : index;

  int get _currentGroup =>
      math.max(0, _reverseIndexIfNeeded(_currentIndex)) ~/ _epsGroupSize;

  void _toggleOrder() {
    setState(() {
      _reversed = !_reversed;
      _expandedEpsGroups = {_currentGroup};
    });
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.video;
    final colors = context.appColors;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        if (video.episodes.length > 1) ...[
          ..._episodes(video, colors),
          const SizedBox(height: 16),
        ],
        Text(
          '简介',
          style: TextStyle(
            color: colors.text,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          video.description.isEmpty ? '暂无简介' : video.description,
          maxLines: expanded ? null : 4,
          overflow: expanded ? null : TextOverflow.ellipsis,
          style: TextStyle(color: colors.secondary, fontSize: 14, height: 1.55),
        ),
        if (video.description.length > 100)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => expanded = !expanded),
              child: Text(expanded ? '收起' : '展开'),
            ),
          ),
        const SizedBox(height: 16),
        SkipSettingsBlock(
          videoGlobalId: video.globalId,
          duration: widget.duration,
          onMarkCurrentPosition: widget.onMarkCurrentPosition,
          onSaved: widget.onSkipSaved,
        ),
      ],
    );
  }

  List<Widget> _episodes(Video video, AppPalette colors) => [
    Row(
      children: [
        Expanded(
          child: Text(
            '选集（${video.episodes.length}）',
            style: TextStyle(
              color: colors.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (video.episodes.length > 1)
          TextButton.icon(
            onPressed: _toggleOrder,
            style: TextButton.styleFrom(foregroundColor: colors.secondary),
            icon: const Icon(Icons.swap_vert, size: 18),
            label: Text(_reversed ? '正序' : '倒序'),
          ),
      ],
    ),
    if (widget.current.name.isNotEmpty)
      Text(
        '正在播放 · ${widget.current.name}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: colors.secondary),
      ),
    const SizedBox(height: 12),
    if (video.episodes.length <= _epsGroupSize)
      _episodeGrid(video.episodes, 0, video.episodes.length)
    else
      _epsGroups(video.episodes),
  ];

  Widget _epsGroups(List<Episode> episodes) {
    final total = episodes.length;
    final groupCount = (total + _epsGroupSize - 1) ~/ _epsGroupSize;
    return Column(
      children: [
        for (var g = 0; g < groupCount; g++) ...[
          _epsGroupHeader(total, g),
          if (_expandedEpsGroups.contains(g))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _episodeGrid(
                episodes,
                g * _epsGroupSize,
                math.min((g + 1) * _epsGroupSize, total),
              ),
            ),
        ],
      ],
    );
  }

  Widget _epsGroupHeader(int total, int group) {
    final colors = context.appColors;
    final start = group * _epsGroupSize;
    final end = math.min(start + _epsGroupSize, total);
    final first = _reverseIndexIfNeeded(start) + 1;
    final last = _reverseIndexIfNeeded(end - 1) + 1;
    final isExpanded = _expandedEpsGroups.contains(group);
    return InkWell(
      onTap: () => setState(() {
        if (isExpanded) {
          _expandedEpsGroups.remove(group);
        } else {
          _expandedEpsGroups.add(group);
        }
      }),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '第 $first–$last 集',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: colors.secondary,
                ),
              ),
            ),
            Icon(
              isExpanded ? Icons.expand_less : Icons.expand_more,
              size: 20,
              color: colors.secondary,
            ),
          ],
        ),
      ),
    );
  }

  Widget _episodeGrid(List<Episode> episodes, int start, int end) {
    final displayed = [
      for (var index = start; index < end; index++)
        episodes[_reverseIndexIfNeeded(index)],
    ];
    return EpisodeGrid(
      episodes: displayed,
      selectedIndex: _reverseIndexIfNeeded(_currentIndex) - start,
      onEpisodeTap: (index) => widget.onEpisodeTap(displayed[index]),
    );
  }
}

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../domain/video.dart';
import 'video_card.dart';

class VideoGrid extends StatelessWidget {
  const VideoGrid({
    super.key,
    required this.videos,
    required this.onTap,
    this.topPadding = 8,
    this.bottomPadding = 24,
    this.controller,
    this.footer,
    this.headerSlivers = const [],
    this.physics,
    this.overlayBuilder,
    this.gridKey,
    this.sidebarWidth = 0,
    this.contentSlivers = const [],
  });
  final List<Video> videos;
  final ValueChanged<Video> onTap;
  final double topPadding;
  final double bottomPadding;
  final ScrollController? controller;
  final Widget? footer;
  final List<Widget> headerSlivers;
  final ScrollPhysics? physics;
  final VideoCardOverlay? Function(Video video)? overlayBuilder;
  final Key? gridKey;
  final double sidebarWidth;
  final List<Widget> contentSlivers;
  @override
  Widget build(BuildContext context) => CustomScrollView(
    controller: controller,
    physics: physics,
    slivers: [
      ...headerSlivers,
      withVideoGridSidebar(sidebarWidth, [
        ...contentSlivers,
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            16,
            topPadding,
            16,
            footer == null ? bottomPadding : 0,
          ),
          sliver: SliverGrid(
            key: gridKey,
            delegate: SliverChildBuilderDelegate(
              (context, index) => VideoCard(
                video: videos[index],
                onTap: () => onTap(videos[index]),
                overlay: overlayBuilder?.call(videos[index]),
              ),
              childCount: videos.length,
            ),
            gridDelegate: VideoCardGridDelegate(
              MediaQuery.textScalerOf(context),
            ),
          ),
        ),
        if (footer != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomPadding),
              child: footer,
            ),
          ),
      ]),
    ],
  );
}

/// 保持页头全宽，只在影片和列表底部区域为侧栏留出空间。
Widget withVideoGridSidebar(double sidebarWidth, List<Widget> content) =>
    SliverPadding(
      padding: EdgeInsets.only(left: sidebarWidth),
      sliver: SliverMainAxisGroup(slivers: content),
    );

/// 用网格实际宽度决定列数与卡片高度，保持海报 4:5。
class VideoCardGridDelegate extends SliverGridDelegate {
  const VideoCardGridDelegate(this.textScaler);

  final TextScaler textScaler;

  @override
  SliverGridRegularTileLayout getLayout(SliverConstraints constraints) {
    final width = constraints.crossAxisExtent;
    final minCardWidth = math.max(100.0, textScaler.scale(64));
    final columns = switch (width) {
      >= 668 when width >= 4 * minCardWidth + 36 => 4,
      _ when width >= 2 * minCardWidth + 12 => 2,
      _ => 1,
    };
    final infoHeight = 14 + 1.5 * (textScaler.scale(16) + textScaler.scale(12));
    final cardWidth = (width - 12 * (columns - 1)) / columns;
    final cardHeight = cardWidth * 5 / 4 + infoHeight;
    return SliverGridRegularTileLayout(
      crossAxisCount: columns,
      mainAxisStride: cardHeight + 24,
      crossAxisStride: cardWidth + 12,
      childMainAxisExtent: cardHeight,
      childCrossAxisExtent: cardWidth,
      reverseCrossAxis: axisDirectionIsReversed(constraints.crossAxisDirection),
    );
  }

  @override
  bool shouldRelayout(VideoCardGridDelegate oldDelegate) =>
      textScaler != oldDelegate.textScaler;
}

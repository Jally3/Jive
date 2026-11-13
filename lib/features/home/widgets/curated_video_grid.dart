import 'package:flutter/material.dart';

import '../../../shared/video_grid.dart';
import '../controllers/curated_feed_controller.dart';
import 'curated_video_card.dart';

class CuratedVideoGrid extends StatelessWidget {
  const CuratedVideoGrid({
    super.key,
    required this.slots,
    required this.onTap,
    this.topPadding = 8,
    this.bottomPadding = 24,
    this.controller,
    this.footer,
    this.headerSlivers = const [],
    this.physics,
    this.gridKey,
    this.sidebarWidth = 0,
  });

  final List<CuratedSearchSlot> slots;
  final ValueChanged<CuratedSearchSlot> onTap;
  final double topPadding;
  final double bottomPadding;
  final ScrollController? controller;
  final Widget? footer;
  final List<Widget> headerSlivers;
  final ScrollPhysics? physics;
  final Key? gridKey;
  final double sidebarWidth;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      key: const ValueKey('curated-video-grid'),
      controller: controller,
      physics: physics,
      slivers: [
        ...headerSlivers,
        withVideoGridSidebar(sidebarWidth, [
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
                (context, index) => CuratedVideoCard(
                  slot: slots[index],
                  onTap: () => onTap(slots[index]),
                ),
                childCount: slots.length,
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
}

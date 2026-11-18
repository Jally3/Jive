import 'package:flutter/material.dart';
import '../../../domain/home_discovery.dart';
import '../../../shared/video_grid.dart';
import 'discovery_video_card.dart';
import '../controllers/discovery_feed_controller.dart';

class HomeDiscoveryBody extends StatelessWidget {
  const HomeDiscoveryBody({
    super.key,
    required this.controller,
    required this.headerSlivers,
    required this.scrollController,
    required this.onTap,
    this.gridKey,
    this.sidebarWidth = 0,
  });
  final DiscoveryFeedController controller;
  final List<Widget> headerSlivers;
  final ScrollController scrollController;
  final ValueChanged<HomeDiscoveryItem> onTap;
  final Key? gridKey;
  final double sidebarWidth;
  @override
  Widget build(BuildContext context) {
    final items = controller.visibleItems;
    return RefreshIndicator(
      onRefresh: () => controller.load(forceRefresh: true),
      child: CustomScrollView(
        controller: scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          ...headerSlivers,
          withVideoGridSidebar(sidebarWidth, [
            if (controller.loading && items.isEmpty)
              const SliverToBoxAdapter(
                child: Center(child: CircularProgressIndicator()),
              ),
            if (!controller.loading && items.isEmpty)
              SliverToBoxAdapter(
                child: Center(
                  child: TextButton(
                    onPressed: () => controller.load(forceRefresh: true),
                    child: const Text('暂无可用名单，点击重试'),
                  ),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              sliver: SliverGrid(
                key: gridKey,
                delegate: SliverChildBuilderDelegate((context, index) {
                  final item = items[index];
                  return DiscoveryVideoCard(
                    item: item,
                    onTap: () => onTap(item),
                  );
                }, childCount: items.length),
                gridDelegate: VideoCardGridDelegate(
                  MediaQuery.textScalerOf(context),
                ),
              ),
            ),
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  '图片来源：TMDB / 人工确认图片\n简介来源：TMDB\nThis product uses the TMDB API but is not endorsed or certified by TMDB.',
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: MediaQuery.paddingOf(context).bottom + 32,
              ),
            ),
          ]),
        ],
      ),
    );
  }
}

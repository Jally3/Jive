import '../../../domain/home_discovery.dart';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../../app/theme.dart';
import '../../../domain/tmdb_catalog.dart';
import '../../../domain/video.dart';
import '../../../domain/video_feed.dart';
import '../category_channels_page.dart';

/// 首页固定分类栏。筛选和频道管理固定在两端，当前筛选项可横向滚动。
class HomeCategoryHeader extends StatelessWidget {
  const HomeCategoryHeader({
    super.key,
    this.opaque = false,
    required this.sourceId,
    required this.selectedFeed,
    required this.catalogScope,
    this.discoveryScope = DiscoveryScope.all,
    this.onSelectDiscoveryScope,
    required this.selectedRootId,
    required this.selectedCategoryId,
    required this.visibleRoots,
    required this.children,
    required this.expandedChildren,
    required this.leafTabKeys,
    required this.categoryError,
    required this.headerKey,
    required this.sidebarLink,
    required this.filterSidebarOpen,
    required this.onToggleFilterSidebar,
    required this.onSelectCatalogScope,
    required this.onSelectRoot,
    required this.onSelectRootLeaf,
    required this.onLoadCategories,
    required this.onOpenChannelsPage,
  });

  final bool opaque;
  final String sourceId;
  final VideoFeed selectedFeed;
  final TmdbCatalogScope catalogScope;
  final DiscoveryScope discoveryScope;
  final ValueChanged<DiscoveryScope>? onSelectDiscoveryScope;
  final int? selectedRootId;
  final int? selectedCategoryId;
  final List<VideoCategory>? visibleRoots;
  final Map<int, List<VideoCategory>> children;
  final List<VideoCategory> expandedChildren;
  final Map<int, GlobalKey> leafTabKeys;
  final String? categoryError;
  final Key headerKey;
  final LayerLink sidebarLink;
  final bool filterSidebarOpen;
  final VoidCallback onToggleFilterSidebar;
  final ValueChanged<TmdbCatalogScope> onSelectCatalogScope;
  final ValueChanged<int?> onSelectRoot;
  final void Function(int rootId, int leafId) onSelectRootLeaf;
  final VoidCallback onLoadCategories;
  final VoidCallback onOpenChannelsPage;

  static const double _rootFontSize = 16;
  static const double _leafFontSize = 14;

  static double rowHeight(BuildContext context) =>
      math.max(48, MediaQuery.textScalerOf(context).scale(_rootFontSize) + 24);

  static double childRowHeight(BuildContext context) =>
      math.max(44, MediaQuery.textScalerOf(context).scale(_leafFontSize) + 20);

  @override
  Widget build(BuildContext context) {
    final rowHeight = HomeCategoryHeader.rowHeight(context);
    final isLibrary = selectedFeed == VideoFeed.updated;
    return ClipRect(
      key: const ValueKey('home-category-header'),
      child: CompositedTransformTarget(
        key: headerKey,
        link: sidebarLink,
        child: BackdropFilter(
          enabled: !opaque,
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: ColoredBox(
            color: opaque
                ? context.appColors.background
                : context.appColors.background.withValues(alpha: 0.72),
            child: Theme(
              data: _categoryFilterTheme(context, fontSize: _rootFontSize),
              child: Column(
                children: [
                  SizedBox(
                    height: rowHeight,
                    child: Row(
                      children: [
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 8),
                          child: Tooltip(
                            message: filterSidebarOpen ? '收起栏目筛选' : '展开栏目筛选',
                            child: Semantics(
                              expanded: filterSidebarOpen,
                              child: TextButton(
                                key: const ValueKey('home-filter-button'),
                                onPressed: onToggleFilterSidebar,
                                style: TextButton.styleFrom(
                                  foregroundColor: filterSidebarOpen
                                      ? context.appColors.accentForeground
                                      : context.appColors.text,
                                  minimumSize: const Size(44, 44),
                                  textStyle: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(selectedFeed.label),
                                    const SizedBox(width: 2),
                                    Icon(
                                      filterSidebarOpen
                                          ? Icons.keyboard_arrow_up_rounded
                                          : Icons.keyboard_arrow_down_rounded,
                                      size: 16,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (selectedFeed != VideoFeed.recommended)
                          SizedBox(
                            key: const ValueKey('home-filter-divider'),
                            width: 1,
                            height: 14,
                            child: ColoredBox(
                              color: context.appColors.divider.withValues(
                                alpha: 0.6,
                              ),
                            ),
                          ),
                        Expanded(
                          child: switch (selectedFeed) {
                            VideoFeed.updated => _rootTabs(),
                            VideoFeed.recommended => const SizedBox.shrink(),
                            VideoFeed.doubanPopular =>
                              _tabs('home-discovery-scopes', [
                                for (final scope in DiscoveryScope.values)
                                  _chip(
                                    scope.label,
                                    scope == discoveryScope,
                                    () => onSelectDiscoveryScope?.call(scope),
                                  ),
                              ]),
                            _ => _catalogTabs(),
                          },
                        ),
                        if (isLibrary && (visibleRoots?.isNotEmpty ?? false))
                          _channelsShortcut(context),
                      ],
                    ),
                  ),
                  if (expandedChildren.isNotEmpty)
                    SizedBox(
                      height: childRowHeight(context),
                      child: Theme(
                        data: _categoryFilterTheme(
                          context,
                          fontSize: _leafFontSize,
                        ),
                        child: _leafTabs(),
                      ),
                    ),
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: context.appColors.divider.withValues(alpha: 0.6),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabs(
    String storageKey,
    List<Widget> tabs, {
    double startPadding = 4,
    double verticalPadding = 2,
  }) => ListView(
    key: PageStorageKey<String>(storageKey),
    padding: EdgeInsetsDirectional.fromSTEB(
      startPadding,
      verticalPadding,
      8,
      verticalPadding,
    ),
    scrollDirection: Axis.horizontal,
    children: tabs,
  );

  Widget _rootTabs() => _tabs('home-root-category-tabs-$sourceId', [
    _chip('全部', selectedRootId == null, () => onSelectRoot(null)),
    for (final root in visibleRoots ?? const <VideoCategory>[]) _rootChip(root),
    if (categoryError != null)
      ActionChip(label: const Text('重试'), onPressed: onLoadCategories),
  ]);

  Widget _rootChip(VideoCategory root) {
    final selected = selectedRootId == root.id;
    final leaves = children[root.id];
    final expanded = selected && expandedChildren.isNotEmpty;
    final leaf = selected
        ? leaves?.where((leaf) => leaf.id == selectedCategoryId).firstOrNull
        : null;
    return _chip(
      !expanded && leaf != null ? '${root.name}-${leaf.name}' : root.name,
      selected,
      () => onSelectRoot(root.id),
      expandable: leaves?.isNotEmpty ?? false,
      expanded: expanded,
    );
  }

  Widget _catalogTabs() => _tabs('home-tmdb-scope-tabs-$sourceId', [
    for (final scope in TmdbCatalogScope.values)
      _chip(
        scope.label,
        catalogScope == scope,
        () => onSelectCatalogScope(scope),
      ),
  ]);

  Widget _leafTabs() => _tabs(
    'home-child-category-tabs-$sourceId-$selectedRootId',
    [
      for (final leaf in expandedChildren)
        KeyedSubtree(
          key: leafTabKeys.putIfAbsent(leaf.id, GlobalKey.new),
          child: _chip(
            leaf.name,
            selectedCategoryId == leaf.id,
            () => onSelectRootLeaf(selectedRootId!, leaf.id),
          ),
        ),
    ],
    startPadding: 8,
    verticalPadding: 0,
  );

  Widget _chip(
    String label,
    bool selected,
    VoidCallback onPressed, {
    bool expandable = false,
    bool expanded = false,
  }) => Padding(
    padding: const EdgeInsetsDirectional.only(end: 4),
    child: ChoiceChip(
      label: expandable
          ? Semantics(expanded: expanded, child: Text(label))
          : Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) => onPressed(),
    ),
  );

  Widget _channelsShortcut(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(end: 8),
    child: SizedBox.square(
      dimension: 44,
      child: IconButton(
        key: const ValueKey('home-category-expand-button'),
        tooltip: '全部频道',
        onPressed: onOpenChannelsPage,
        icon: const Icon(Icons.grid_view_rounded),
        iconSize: 20,
        color: context.appColors.secondary,
      ),
    ),
  );

  ThemeData _categoryFilterTheme(
    BuildContext context, {
    required double fontSize,
  }) {
    final colors = context.appColors;
    return Theme.of(context).copyWith(
      canvasColor: Colors.transparent,
      chipTheme: categoryChipTheme(context).copyWith(
        backgroundColor: Colors.transparent,
        side: BorderSide.none,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(6)),
        ),
        labelStyle: TextStyle(color: colors.secondary, fontSize: fontSize),
        secondaryLabelStyle: TextStyle(
          color: colors.accentForeground,
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
        ),
        labelPadding: EdgeInsets.zero,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        color: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colors.accentForeground.withValues(alpha: 0.14);
          }
          return Colors.transparent;
        }),
      ),
    );
  }
}

/// 将分类栏固定在首页列表顶部。
class HomePinnedHeaderDelegate extends SliverPersistentHeaderDelegate {
  HomePinnedHeaderDelegate({required this.height, required this.child});

  final double height;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => child;

  @override
  bool shouldRebuild(HomePinnedHeaderDelegate oldDelegate) =>
      height != oldDelegate.height || child != oldDelegate.child;
}

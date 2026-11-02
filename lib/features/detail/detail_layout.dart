import 'dart:math' as math;

/// 详情页宽屏布局：平板加大封面并限制内容与主按钮宽度。
class DetailPageLayout {
  const DetailPageLayout({
    required this.isTablet,
    required this.contentWidth,
    required this.pagePadding,
    required this.posterWidth,
    required this.titleSize,
    required this.appBarTitleSize,
    required this.descMaxLines,
    required this.actionRowMaxWidth,
  });

  static const double tabletBreakpoint = 600;
  static const double maxContentWidth = 960;
  static const double tabletActionRowMaxWidth = 560;
  static const double tabletPosterWidth = 168;
  static const double phonePosterWidth = 120;

  final bool isTablet;
  final double contentWidth;
  final double pagePadding;
  final double posterWidth;
  final double titleSize;
  final double appBarTitleSize;
  final int descMaxLines;
  final double actionRowMaxWidth;
  factory DetailPageLayout.resolve({
    required double viewportWidth,
    required double shortestSide,
  }) {
    final isTablet = shortestSide >= tabletBreakpoint;
    final contentWidth = isTablet
        ? math.min(viewportWidth, maxContentWidth)
        : viewportWidth;
    final padding = isTablet ? 24.0 : 16.0;
    return DetailPageLayout(
      isTablet: isTablet,
      contentWidth: contentWidth,
      pagePadding: padding,
      posterWidth: isTablet ? tabletPosterWidth : phonePosterWidth,
      titleSize: isTablet ? 28 : 22,
      appBarTitleSize: isTablet ? 22 : 17,
      descMaxLines: isTablet ? 8 : 4,
      actionRowMaxWidth: isTablet ? tabletActionRowMaxWidth : double.infinity,
    );
  }
}

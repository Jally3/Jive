import 'package:flutter/material.dart';

import '../../../app/theme.dart';
import '../../../data/vod_source/vod_source_health_service.dart';
import '../../../shared/video_grid.dart';
import '../../download/download_management_page.dart';

/// 首页各 Feed 的空/加载/错误状态容器：与正常网格共享同一组
/// header slivers 和滚动控制器，保证分类栏与滚动位置行为一致。
CustomScrollView homeStateScrollView({
  required List<Widget> headerSlivers,
  required ScrollController controller,
  required Widget state,
  double sidebarWidth = 0,
}) => CustomScrollView(
  controller: controller,
  physics: AlwaysScrollableScrollPhysics(),
  slivers: [
    ...headerSlivers,
    withVideoGridSidebar(sidebarWidth, [
      SliverFillRemaining(hasScrollBody: false, child: state),
    ]),
  ],
);

class HomeBrowseUnavailable extends StatelessWidget {
  const HomeBrowseUnavailable({
    super.key,
    required this.health,
    required this.error,
    required this.note,
    required this.onRetry,
    required this.onFind,
    required this.onViewAll,
    required this.onSelectSource,
  });

  final SourceHealthService health;
  final String? error;
  final String? note;
  final VoidCallback onRetry;
  final VoidCallback? onFind;
  final VoidCallback onViewAll;
  final VoidCallback onSelectSource;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: health,
    builder: (context, _) => Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              error == null
                  ? Icons.video_library_outlined
                  : Icons.wifi_off_rounded,
              size: 48,
              color: context.appColors.tertiary,
            ),
            const SizedBox(height: 12),
            Text(
              health.isOffline ? '当前网络不可用' : error ?? '暂时没有内容',
              textAlign: TextAlign.center,
            ),
            if (!health.isOffline && note != null)
              Text(note!, textAlign: TextAlign.center),
            Wrap(
              alignment: WrapAlignment.center,
              children: [
                TextButton(onPressed: onRetry, child: const Text('重试')),
                if (health.isOffline)
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const DownloadManagementPage(),
                      ),
                    ),
                    child: const Text('查看离线下载'),
                  )
                else if (onFind != null)
                  TextButton(onPressed: onFind, child: const Text('自动找源'))
                else
                  TextButton(onPressed: onViewAll, child: const Text('查看全部')),
                TextButton(
                  onPressed: onSelectSource,
                  child: const Text('切换来源'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

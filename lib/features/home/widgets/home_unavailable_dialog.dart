import 'package:flutter/material.dart';

import '../../../data/content/cross_source_search_service.dart';
import '../../../domain/home_discovery.dart';
import '../../../domain/video.dart';
import '../../../domain/video_search_target.dart';
import '../../../domain/vod_source.dart';

/// 不可用条目的处理动作：回到当前来源搜索，或继续找备用源。
enum HomeUnavailableAction { reviewCurrentSource, searchBackups }

/// 策展/推荐条目在当前来源不可用时的统一确认对话框，
/// 「取消 / 继续查找 3 个备用源 / 前往搜索页（或查看搜索结果）」。
Future<HomeUnavailableAction?> showHomeUnavailableDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
}) => showDialog<HomeUnavailableAction>(
  context: context,
  builder: (dialogContext) => AlertDialog(
    title: Text(title),
    content: Text(message),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(dialogContext),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () =>
            Navigator.pop(dialogContext, HomeUnavailableAction.searchBackups),
        child: const Text('继续查找 3 个备用源'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(
          dialogContext,
          HomeUnavailableAction.reviewCurrentSource,
        ),
        child: Text(confirmLabel),
      ),
    ],
  ),
);

/// Return the action so the caller can recheck the active source after dismissal.
Future<VoidCallback?> showDiscoveryCandidateSheet(
  BuildContext context, {
  required HomeDiscoveryItem item,
  required CrossSourceSearchResult result,
  required List<VodSource> alternatives,
  required ValueChanged<Video> onOpen,
  required ValueChanged<VodSource> onSearch,
  required VoidCallback onSearchAll,
  required VoidCallback onRetry,
}) {
  final source = result.source;
  final candidates = result.candidates;
  final requestFailed = result.status == CrossSourceSearchStatus.requestFailed;
  final String message;
  if (!source.search) {
    message = '${source.name}不支持搜索';
  } else if (requestFailed) {
    message = '${source.name}查找未完成，可重试';
  } else if (candidates.isEmpty) {
    message = '${source.name}未找到相关影片';
  } else if (result.status == CrossSourceSearchStatus.ambiguous &&
      item.seasonNumber != null &&
      candidates.every((v) => parseVideoSeasonNumber(v.title) == null)) {
    message = '${source.name}未标注季号，请确认作品';
  } else {
    message = '请从${source.name}的搜索结果中确认作品';
  }
  return showModalBottomSheet<VoidCallback>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(title: Text(item.label), subtitle: Text(message)),
          for (final video in candidates)
            ListTile(
              title: Text(video.title),
              subtitle: Text(
                [
                  video.year,
                  video.category,
                  video.remarks,
                ].where((part) => part.isNotEmpty).join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () =>
                  Navigator.pop<VoidCallback>(context, () => onOpen(video)),
            ),
          ListTile(
            leading: const Icon(Icons.search),
            title: const Text('前往搜索页'),
            subtitle: Text('在多个来源搜索《${item.title}》'),
            onTap: () => Navigator.pop(context, onSearchAll),
          ),
          if (result.hasMoreCandidates)
            ListTile(
              title: const Text('查看当前来源的全部结果'),
              onTap: () =>
                  Navigator.pop<VoidCallback>(context, () => onSearch(source)),
            ),
          if (requestFailed)
            ListTile(
              title: const Text('重试'),
              onTap: () => Navigator.pop(context, onRetry),
            ),
          if (alternatives.isNotEmpty)
            ExpansionTile(
              title: const Text('换个来源'),
              children: [
                for (final other in alternatives)
                  ListTile(
                    title: Text(other.name),
                    onTap: () => Navigator.pop<VoidCallback>(
                      context,
                      () => onSearch(other),
                    ),
                  ),
              ],
            ),
          ListTile(
            title: const Text('关闭'),
            onTap: () => Navigator.pop(context),
          ),
        ],
      ),
    ),
  );
}

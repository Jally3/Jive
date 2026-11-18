import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme.dart';
import '../../../data/history_repository.dart';
import '../../../domain/watch_record.dart';
import '../../watch_history/resume_watch.dart';

/// 本进程内隐藏首页续播条：点关闭或打开其他影片后不再出现，直到 App 重启。
class ContinueWatchingSessionHidden extends Notifier<bool> {
  @override
  bool build() => false;

  void hide() => state = true;
}

final continueWatchingSessionHiddenProvider =
    NotifierProvider<ContinueWatchingSessionHidden, bool>(
      ContinueWatchingSessionHidden.new,
    );

class ContinueWatchingSection extends ConsumerWidget {
  const ContinueWatchingSection({super.key, this.topPadding = 0});

  final double topPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hidden = ref.watch(continueWatchingSessionHiddenProvider);
    final record = hidden
        ? null
        : homeContinueWatchingRecord(
            ref.watch(watchHistoryProvider).value ?? [],
          );
    return AnimatedSize(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: record == null
          ? SizedBox(width: double.infinity)
          : Padding(
              padding: EdgeInsets.fromLTRB(16, topPadding, 16, 8),
              child: _ContinueWatchingBar(record: record),
            ),
    );
  }
}

class _ContinueWatchingBar extends ConsumerWidget {
  const _ContinueWatchingBar({required this.record});

  final WatchRecord record;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void resume() =>
        resumeWatchRecord(context: context, ref: ref, record: record);

    return Material(
      color: context.appColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: context.appColors.divider.withValues(alpha: 0.8),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              label: '继续观看 ${record.video.title}',
              child: InkWell(
                key: const ValueKey('continue-watching-bar'),
                borderRadius: BorderRadius.circular(12),
                onTap: resume,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 60),
                  child: Row(
                    children: [
                      const SizedBox(width: 4),
                      Stack(
                        alignment: Alignment.center,
                        children: [
                          _Poster(url: record.video.posterUrl),
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              shape: BoxShape.circle,
                            ),
                            child: Padding(
                              padding: EdgeInsets.all(3),
                              child: Icon(
                                Icons.play_arrow,
                                size: 18,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                record.video.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  height: 1.3,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                record.resumeLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: context.appColors.secondary,
                                  fontSize: 12,
                                  height: 1.3,
                                ),
                              ),
                              SizedBox(height: 4),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(1),
                                child: LinearProgressIndicator(
                                  value: record.progress.clamp(0.0, 1.0),
                                  minHeight: 3,
                                  backgroundColor: context.appColors.divider,
                                  color: context.appColors.accent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('continue-watching-dismiss'),
            tooltip: '隐藏继续观看',
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            onPressed: () =>
                ref.read(continueWatchingSessionHiddenProvider.notifier).hide(),
            icon: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 36,
        height: 48,
        child: ColoredBox(
          color: context.appColors.elevated,
          child: url.isEmpty
              ? Icon(
                  Icons.movie_outlined,
                  size: 22,
                  color: context.appColors.tertiary,
                )
              : CachedNetworkImage(
                  imageUrl: url,
                  fit: BoxFit.cover,
                  placeholder: (_, _) =>
                      ColoredBox(color: context.appColors.surface),
                  errorWidget: (_, _, _) => Icon(
                    Icons.movie_outlined,
                    size: 22,
                    color: context.appColors.tertiary,
                  ),
                ),
        ),
      ),
    );
  }
}

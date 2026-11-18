import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../app/theme.dart';
import '../../../domain/home_discovery.dart';

/// A discovery card keeps its poster space even before artwork is available.
/// Its metadata remains separate from VOD playback identities and ratings.
class DiscoveryVideoCard extends StatefulWidget {
  const DiscoveryVideoCard({
    super.key,
    required this.item,
    required this.onTap,
  });

  final HomeDiscoveryItem item;
  final VoidCallback onTap;

  @override
  State<DiscoveryVideoCard> createState() => _DiscoveryVideoCardState();
}

class _DiscoveryVideoCardState extends State<DiscoveryVideoCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final category = DiscoveryScope.values
        .firstWhere((scope) => scope.key == item.contentType)
        .label;
    final rating = '豆瓣 ${item.doubanRating?.toStringAsFixed(1) ?? '暂无评分'}';
    return FocusableActionDetector(
      onShowFocusHighlight: (value) => setState(() => _focused = value),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: Semantics(
        button: true,
        label: '查看 ${item.label}，$category，$rating',
        child: Container(
          foregroundDecoration: _focused
              ? BoxDecoration(
                  border: Border.all(
                    color: context.appColors.accentForeground,
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(12),
                )
              : null,
          child: InkWell(
            key: ValueKey('discovery-${item.id}'),
            canRequestFocus: false,
            borderRadius: BorderRadius.circular(12),
            onTap: widget.onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: 4 / 5,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: item.posterUrl == null
                        ? _posterFallback(context)
                        : CachedNetworkImage(
                            imageUrl: item.posterUrl!,
                            fit: BoxFit.cover,
                            placeholder: (_, _) =>
                                ColoredBox(color: context.appColors.elevated),
                            errorWidget: (_, _, _) => _posterFallback(context),
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '$category · $rating',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.3,
                    color: context.appColors.secondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _posterFallback(BuildContext context) => ColoredBox(
    key: ValueKey('discovery-poster-placeholder-${widget.item.id}'),
    color: context.appColors.elevated,
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.movie_outlined,
            size: 40,
            color: context.appColors.tertiary,
          ),
          const SizedBox(height: 8),
          Text(
            '暂无海报',
            style: TextStyle(fontSize: 12, color: context.appColors.secondary),
          ),
        ],
      ),
    ),
  );
}

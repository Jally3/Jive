import 'package:flutter/material.dart';

import '../../app/theme.dart';

/// A single-line summary while browsing results, with all source actions kept.
class SearchCompactBar extends StatelessWidget {
  static const height = 44.0;

  const SearchCompactBar({
    super.key,
    required this.title,
    required this.summary,
    required this.loading,
    required this.onExpand,
    required this.onSources,
    this.problemButton,
    this.horizontalInset = 4,
  });

  final String title;
  final String summary;
  final bool loading;
  final VoidCallback onExpand;
  final VoidCallback onSources;
  final Widget? problemButton;
  final double horizontalInset;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final showCounts =
          constraints.maxWidth >= 328 &&
          MediaQuery.textScalerOf(context).scale(14) <= 18;
      return Container(
        height: height,
        margin: EdgeInsets.symmetric(horizontal: horizontalInset),
        decoration: BoxDecoration(
          color: context.appColors.background,
          border: Border(
            bottom: BorderSide(
              color: context.appColors.divider.withValues(alpha: .45),
              width: .5,
            ),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Tooltip(
                      message: '展开搜索工具栏',
                      child: InkWell(
                        onTap: onExpand,
                        child: Semantics(
                          button: true,
                          child: SizedBox(
                            height: height,
                            child: Center(
                              widthFactor: 1,
                              child: Text(
                                showCounts ? summary : title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 14),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (problemButton != null) problemButton!,
                  IconButton(
                    onPressed: onExpand,
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    icon: const Icon(
                      Icons.expand_more,
                      size: 18,
                      semanticLabel: '展开搜索工具栏',
                    ),
                  ),
                  if (loading)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6),
                      child: SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          semanticsLabel: '正在搜索',
                        ),
                      ),
                    ),
                ],
              ),
            ),
            TextButton.icon(
              onPressed: onSources,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                foregroundColor: context.appColors.accentForeground,
              ),
              icon: const Icon(Icons.expand_more, size: 18),
              iconAlignment: IconAlignment.end,
              label: const Text('来源'),
            ),
          ],
        ),
      );
    },
  );
}

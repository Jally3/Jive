import 'package:flutter/material.dart';

import '../../../app/theme.dart';

/// 播放失败视图：在线手动换源与当前源重试，离线只提供重试。
class PlayerErrorView extends StatelessWidget {
  const PlayerErrorView({
    super.key,
    required this.message,
    required this.onRetry,
    this.onSwitchSource,
    this.details,
    this.onEnableCompatibility,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback? onSwitchSource;
  final String? details;
  final VoidCallback? onEnableCompatibility;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.all(onEnableCompatibility == null ? 24 : 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onEnableCompatibility == null) ...[
              const Icon(Icons.error_outline, color: AppColors.error, size: 48),
              const SizedBox(height: 12),
            ],
            Text(
              onEnableCompatibility != null
                  ? '视频初始化失败，可尝试兼容模式。'
                  : onSwitchSource == null
                  ? (details ?? message)
                  : message,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (onEnableCompatibility != null)
                  OutlinedButton.icon(
                    onPressed: onEnableCompatibility,
                    icon: const Icon(Icons.video_settings_outlined),
                    label: const Text('尝试兼容模式'),
                  ),
                if (onSwitchSource != null)
                  FilledButton.icon(
                    onPressed: onSwitchSource,
                    icon: const Icon(Icons.swap_horiz),
                    label: const Text('切换来源'),
                  ),
                OutlinedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('重新获取并重试'),
                ),
              ],
            ),
            if (onSwitchSource != null && details != null)
              TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (dialogContext) => AlertDialog(
                    title: const Text('播放失败详情'),
                    content: Text('$details\n$message'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        child: const Text('关闭'),
                      ),
                    ],
                  ),
                ),
                child: const Text('查看原因'),
              ),
          ],
        ),
      ),
    );
  }
}

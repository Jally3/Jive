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
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback? onSwitchSource;
  final String? details;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, color: AppColors.error, size: 48),
            const SizedBox(height: 12),
            Text(
              onSwitchSource == null ? (details ?? message) : message,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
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
          ],
        ),
      ),
    );
  }
}

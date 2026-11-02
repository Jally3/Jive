import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/download/download_providers.dart';
import '../../data/playback/playback_compatibility.dart';
import '../../shared/app_toast.dart';

String _modeLabel(PlaybackCompatibilityMode mode) => switch (mode) {
  PlaybackCompatibilityMode.automatic => '自动选择',
  PlaybackCompatibilityMode.compatible => '兼容模式',
  PlaybackCompatibilityMode.standard => '标准模式',
};

Future<void> confirmPlaybackCompatibilityRestart({
  required BuildContext context,
  required WidgetRef ref,
  required PlaybackCompatibilityMode mode,
  PlaybackCompatibilityResume? resume,
}) async {
  final accepted = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('切换为${_modeLabel(mode)}并重启？'),
      content: Text(
        resume == null
            ? '设置将在应用重启后生效。正在下载的任务会暂停，重启后可继续。'
            : '将尝试另一种视频显示方式。应用会保存当前剧集和进度，重启后继续播放。正在下载的任务会暂停，重启后可继续。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('保存并重启'),
        ),
      ],
    ),
  );
  if (accepted != true || !context.mounted) return;
  final overlay = Overlay.of(context);
  final service = ref.read(playbackCompatibilityServiceProvider);
  try {
    await ref.read(downloadManagerProvider).value?.pauseForBackground();
    if (!context.mounted) return;
    await service.applyAndRestart(mode, resume: resume);
  } catch (_) {
    if (context.mounted) showAppToastVia(overlay, '兼容模式切换未完成，请重试');
  }
}

class PlaybackCompatibilityTile extends ConsumerWidget {
  const PlaybackCompatibilityTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(playbackCompatibilityStateProvider).value;
    if (state == null || !state.supported) return const SizedBox.shrink();
    return ListTile(
      leading: const Icon(Icons.video_settings_outlined),
      title: const Text('视频播放模式'),
      subtitle: Text(
        '${_modeLabel(state.mode)} · 当前${state.active ? '兼容' : '标准'}模式',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        final selected = await showModalBottomSheet<PlaybackCompatibilityMode>(
          context: context,
          builder: (sheetContext) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final mode in PlaybackCompatibilityMode.values)
                  ListTile(
                    title: Text(_modeLabel(mode)),
                    selected: mode == state.mode,
                    onTap: () => Navigator.pop(sheetContext, mode),
                  ),
              ],
            ),
          ),
        );
        if (selected == null || selected == state.mode || !context.mounted) {
          return;
        }
        await confirmPlaybackCompatibilityRestart(
          context: context,
          ref: ref,
          mode: selected,
        );
      },
    );
  }
}

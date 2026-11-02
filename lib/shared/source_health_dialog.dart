import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../app/theme.dart';
import '../data/video_repository.dart';
import '../data/vod_source/source_diagnostic.dart';
import '../data/vod_source/vod_source_health_service.dart';
import '../domain/vod_source.dart';
import 'source_personalization.dart';

Future<void> showSourceHealthDialog(
  BuildContext context, {
  required VodSource source,
  bool autoStart = false,
}) => showDialog<void>(
  context: context,
  builder: (_) => SourceHealthDialog(source: source, autoStart: autoStart),
);

class SourceHealthDialog extends ConsumerStatefulWidget {
  const SourceHealthDialog({
    super.key,
    required this.source,
    this.autoStart = false,
  });
  final VodSource source;
  final bool autoStart;
  @override
  ConsumerState<SourceHealthDialog> createState() => _SourceHealthDialogState();
}

class _SourceHealthDialogState extends ConsumerState<SourceHealthDialog> {
  late SourceDiagnosticController controller;
  SourceHealthService get health => ref.read(sourceHealthServiceProvider);
  SourceDiagnosticController _create() => SourceDiagnosticController(
    source: widget.source,
    repository: ref.read(videoRepositoryProvider),
    health: health,
    mediaProbe: ref.read(sourceMediaProbeProvider),
  );
  @override
  void initState() {
    super.initState();
    controller = _create();
    if (widget.autoStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(controller.run());
      });
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除健康记录？'),
        content: const Text('仅清除此来源健康记录，保留个人设置、收藏、历史与下载。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    health.clearRecords(widget.source);
    setState(() {
      controller.dispose();
      controller = _create();
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, health]),
    builder: (context, _) => AlertDialog(
      title: Row(
        children: [
          const Expanded(child: Text('来源健康记录')),
          PopupMenuButton<String>(
            tooltip: '更多操作',
            enabled: !controller.running,
            onSelected: (_) => _clear(),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'clear', child: Text('清除健康记录')),
            ],
            icon: const Icon(Icons.more_horiz),
            constraints: const BoxConstraints(minWidth: 160),
          ),
        ],
      ),
      titlePadding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      actionsPadding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      content: SizedBox(
        width: 400,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .55,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SourceNameText(
                  source: widget.source,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  controller.sampleTitle == null
                      ? '自动选取一部影片，依次检查搜索、详情和媒体入口。'
                      : '测试影片：${controller.sampleTitle}',
                  style: TextStyle(
                    fontSize: 12,
                    color: context.appColors.secondary,
                  ),
                ),
                const SizedBox(height: 16),
                for (final step in DiagnosticStep.values) _step(step),
                const SizedBox(height: 4),
                Text(
                  '媒体可访问不代表已起播，也不保证其他影片可播。',
                  style: TextStyle(
                    fontSize: 12,
                    color: context.appColors.secondary,
                  ),
                ),
                if (health.unsaved) const Text('本次结果未保存'),
                Theme(
                  data: Theme.of(
                    context,
                  ).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: EdgeInsets.zero,
                    title: const Text('历史记录', style: TextStyle(fontSize: 13)),
                    children: [
                      for (final capability in SourceCapability.values)
                        _history(capability),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: () {
                  controller.cancel();
                  Navigator.pop(context);
                },
                style: TextButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                child: const Text('关闭'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: FilledButton(
                onPressed: controller.running
                    ? controller.cancel
                    : () => unawaited(controller.run()),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                child: Text(controller.running ? '取消检测' : '重新检测'),
              ),
            ),
          ],
        ),
      ],
    ),
  );
  Widget _step(DiagnosticStep step) {
    final result = controller.results[step]!;
    final color = switch (result.status) {
      DiagnosticStatus.success => context.appColors.success,
      DiagnosticStatus.failure => context.appColors.error,
      _ => context.appColors.secondary,
    };
    return Semantics(
      liveRegion: result.status == DiagnosticStatus.running,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: result.status == DiagnosticStatus.running
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      switch (result.status) {
                        DiagnosticStatus.success => Icons.check_circle_outline,
                        DiagnosticStatus.failure => Icons.error_outline,
                        _ => Icons.remove_circle_outline,
                      },
                      size: 18,
                      color: color,
                    ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(switch (step) {
                    DiagnosticStep.search => '搜索',
                    DiagnosticStep.detail => '详情',
                    DiagnosticStep.playback => '播放地址与媒体',
                  }, style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text(
                    '${result.message}${result.elapsedMs == null ? '' : ' · ${result.elapsedMs} ms'}',
                    style: TextStyle(fontSize: 13, color: color),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _history(SourceCapability capability) {
    final sample = health
        .stateFor(widget.source, capability)
        .samples
        .lastOrNull;
    final label = switch (capability) {
      SourceCapability.list => '列表接口',
      SourceCapability.search => '搜索接口',
      SourceCapability.detail => '详情接口',
      SourceCapability.resolve => '播放解析',
      SourceCapability.playback => '近期实播',
    };
    final time = sample?.finishedAt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final outcome = sample == null
        ? '尚未验证'
        : switch (sample.outcome) {
            SourceHealthOutcome.success => '成功',
            SourceHealthOutcome.failure => '失败',
            SourceHealthOutcome.neutral => '未计入健康判断',
          };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          '$label：${sample?.legacy == true ? '历史列表记录 · ' : ''}$outcome${time == null ? '' : ' · ${time.month}-${time.day} ${two(time.hour)}:${two(time.minute)}'}${sample == null || capability == SourceCapability.playback ? '' : ' · ${sample.latencyMs} ms'}',
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../data/vod_source/vod_source_customization_provider.dart';
import '../../../data/vod_source/vod_source_presentation.dart';
import '../../../domain/vod_source_customization.dart';
import '../../../app/theme.dart';
import '../../../shared/source_personalization.dart';
import '../detail_source_controller.dart';

/// 详情页「播放来源」区块：来源芯片横滑栏 + 备用源入口。
/// 批量检测结果留在弹窗，顶部只保留稳定的手动入口。
class DetailSourceSection extends ConsumerWidget {
  const DetailSourceSection({
    super.key,
    required this.controller,
    required this.onChipTap,
    required this.onMoreSources,
  });

  final DetailSourceController controller;
  final void Function(DetailSourceState state) onChipTap;
  final VoidCallback onMoreSources;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings =
        ref.watch(vodSourceCustomizationsProvider).value ??
        VodSourceCustomizations();
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '播放来源',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          SizedBox(height: 8),
          _sourceBar(context, settings),
        ],
      ),
    );
  }

  Widget _sourceBar(BuildContext context, VodSourceCustomizations settings) {
    final byId = {
      for (final state in controller.shortcutStates)
        if (controller.registry.findById(state.source.id)?.enabled == true)
          state.source.id: state,
    };
    // Pinned entries are manual shortcuts; displaying them performs no probe.
    for (final source in controller.switchSources) {
      if (settings.isPinned(source.id)) {
        byId.putIfAbsent(
          source.id,
          () =>
              controller.stateFor(source.id) ??
              DetailSourceState(source: source),
        );
      }
    }
    final ordered = presentVodSources(
      byId.values.map((s) => s.source),
      settings,
    );
    final states = [
      if (byId[controller.activeSourceId] case final active?) active,
      for (final item in ordered)
        if (item.source.id != controller.activeSourceId) byId[item.source.id]!,
    ];
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final state in states)
                  _chip(
                    context,
                    state,
                    pinned: settings.isPinned(state.source.id),
                  ),
              ],
            ),
          ),
        ),
        TextButton(
          onPressed: onMoreSources,
          child: Text(states.length <= 1 ? '查找其他来源' : '更多 ▾'),
        ),
      ],
    );
  }

  Widget _chip(
    BuildContext context,
    DetailSourceState s, {
    required bool pinned,
  }) {
    final active = s.source.id == controller.activeSourceId;
    final switching = s.source.id == controller.switchingSourceId;
    String labelFor(String name) {
      if (switching) return '$name 切换中…';
      switch (s.status) {
        case DetailSourceStatus.loaded:
          final c = s.episodeCount;
          return c != null && c > 0
              ? (c == 1 ? '$name 正片' : '$name $c集')
              : '$name 有资源';
        case DetailSourceStatus.hasResource:
          return '$name 有资源';
        case DetailSourceStatus.ambiguous:
          return '$name 待确认';
        case DetailSourceStatus.missingEpisode:
          return '$name 缺集';
        case DetailSourceStatus.noResult:
          return '$name 0';
        case DetailSourceStatus.detecting:
          return '$name …';
        case DetailSourceStatus.failed:
          return '$name !';
        case DetailSourceStatus.notDetected:
          return '$name —';
      }
    }

    return Padding(
      padding: EdgeInsets.only(right: 6),
      child: FilterChip(
        showCheckmark: false,
        avatarBoxConstraints: pinned
            ? const BoxConstraints.tightFor(width: 14, height: 14)
            : null,
        labelPadding: pinned
            ? const EdgeInsetsDirectional.only(start: 4, end: 8)
            : null,
        avatar: switching
            ? const SizedBox.square(
                dimension: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : pinned
            ? Icon(
                Icons.push_pin,
                size: 14,
                color: active
                    ? context.appColors.onAccent
                    : context.appColors.accentForeground,
                semanticLabel: '已置顶',
              )
            : null,
        label: SourceNameText(
          source: s.source,
          format: labelFor,
          style: TextStyle(
            fontSize: 12,
            color: active
                ? context.appColors.onAccent
                : context.appColors.secondary,
          ),
        ),
        selected: active,
        onSelected: (_) {
          if (active && !controller.switching) return;
          onChipTap(s);
        },
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

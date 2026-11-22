import 'package:flutter/material.dart';

import '../data/vod_source/vod_source_access.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/theme.dart';
import '../data/vod_source/vod_source_customization_provider.dart';
import '../data/vod_source/vod_source_presentation.dart';
import '../data/vod_source/vod_source_health_provider.dart';
import '../domain/vod_source.dart';
import '../data/vod_source/local_vod_sources.dart';
import '../features/settings/source_edit_sheet.dart';
import 'app_anchored_menu.dart';
import 'app_toast.dart';

/// Resolves aliases at the view boundary, without replacing source identity.
class SourceNameText extends ConsumerWidget {
  const SourceNameText({
    super.key,
    required this.source,
    this.maxCharacters,
    this.format,
    this.style,
    this.maxLines,
    this.overflow,
  });
  final VodSource source;
  final int? maxCharacters;
  final String Function(String name)? format;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(vodSourceCustomizationsProvider).value;
    final alias = settings?.forSource(source.id).displayName ?? '';
    final name = alias.isEmpty ? source.name : alias;
    final label = format?.call(name) ?? name;
    final limit = maxCharacters;
    final shortName = limit == null
        ? name
        : name.characters.take(limit).toString();
    final displayLabel = shortName == name
        ? label
        : format?.call(shortName) ?? shortName;
    return Text(
      displayLabel,
      semanticsLabel: displayLabel == label ? null : label,
      style: style,
      maxLines: maxLines,
      overflow: overflow,
    );
  }
}

class PersonalizedSourceTile extends StatelessWidget {
  const PersonalizedSourceTile({
    super.key,
    required this.item,
    required this.selected,
    required this.onSelect,
    this.status,
    this.onCheck,
    this.managing = false,
    this.quickActions = false,
    this.onAccessChanged,
    this.settingsPage = false,
    this.imported = false,
  });
  final VodSourcePresentation item;
  final bool selected;
  final VoidCallback? onSelect;
  final Widget? status;
  final VoidCallback? onCheck;
  final bool managing;
  final bool quickActions;
  final bool settingsPage;
  final bool imported;
  final ValueChanged<bool>? onAccessChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final selectedBackground = selected
        ? Color.alphaBlend(
            colors.accentForeground.withValues(alpha: .14),
            colors.surface,
          )
        : Colors.transparent;
    if (settingsPage) return _settingsRow(context, selectedBackground);
    if (quickActions) {
      final radius = selected ? BorderRadius.circular(14) : BorderRadius.zero;
      final note = item.customization.note;
      final description = [
        if (imported) '本地导入',
        if (item.source.accessNote.isNotEmpty) item.source.accessNote,
        if (note.isNotEmpty)
          note
        else if (item.source.accessNote.isEmpty &&
            item.source.notification.isNotEmpty)
          item.source.notification,
      ].join(' · ');
      return Semantics(
        selected: selected,
        child: Material(
          color: selectedBackground,
          borderRadius: radius,
          child: InkWell(
            onTap: onSelect,
            borderRadius: radius,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: description.isEmpty && status == null ? 52 : 64,
              ),
              child: Padding(
                padding: selected
                    ? const EdgeInsets.fromLTRB(8, 4, 0, 4)
                    : const EdgeInsets.fromLTRB(20, 4, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 16,
                              height: 1.35,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: colors.text,
                            ),
                          ),
                          if (description.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Text(
                                description,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colors.secondary,
                                ),
                              ),
                            ),
                          if (status != null) status!,
                        ],
                      ),
                    ),
                    if (item.pinned)
                      Icon(
                        Icons.push_pin,
                        size: 14,
                        color: colors.accentForeground,
                        semanticLabel: '已置顶',
                      ),
                    if (selected)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: const _CurrentSourceBadge(),
                      ),
                    SourceCustomizationMenu(item: item, quick: true),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final subtitle = Text(
      imported ? '本地导入 · ${item.subtitle}' : item.subtitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 12, height: 16 / 12, color: colors.secondary),
    );
    return Semantics(
      selected: selected,
      child: Material(
        color: selected
            ? colors.accent.withValues(alpha: .08)
            : Colors.transparent,
        child: InkWell(
          onTap: onSelect,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              item.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                height: 22 / 15,
                                fontWeight: FontWeight.w600,
                                color: colors.text,
                              ),
                            ),
                          ),
                          if (item.pinned) ...[
                            const SizedBox(width: 8),
                            Icon(
                              Icons.push_pin,
                              size: 14,
                              color: colors.accentForeground,
                              semanticLabel: '已置顶',
                            ),
                          ],
                          if (selected) ...[
                            const SizedBox(width: 8),
                            Text(
                              '当前',
                              style: TextStyle(
                                fontSize: 12,
                                height: 16 / 12,
                                fontWeight: FontWeight.w500,
                                color: colors.accentForeground,
                              ),
                            ),
                          ],
                          if (item.demoted) ...[
                            const SizedBox(width: 8),
                            Icon(
                              Icons.vertical_align_bottom,
                              size: 14,
                              color: colors.secondary,
                              semanticLabel: '已置底',
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          if (status == null) return subtitle;
                          if (MediaQuery.textScalerOf(context).scale(12) > 18) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                subtitle,
                                const SizedBox(height: 4),
                                status!,
                              ],
                            );
                          }
                          return Row(
                            children: [
                              Expanded(child: subtitle),
                              const SizedBox(width: 12),
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: constraints.maxWidth * .4,
                                ),
                                child: status!,
                              ),
                            ],
                          );
                        },
                      ),
                      if (item.customization.tags.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              for (final tag in item.customization.tags)
                                Text(
                                  tag.label,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 16 / 12,
                                    color: colors.secondary,
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (managing) ...[
                  const SizedBox(width: 4),
                  SourcePinButton(item: item),
                  SourceCustomizationMenu(
                    item: item,
                    onCheck: onCheck,
                    imported: imported,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _settingsRow(BuildContext context, Color selectedBackground) {
    final colors = context.appColors;
    final tags = item.customization.tags;
    final metadataStyle = TextStyle(
      color: colors.secondary,
      fontSize: 12,
      height: 1.35,
    );
    return Semantics(
      selected: selected,
      child: Material(
        color: selectedBackground,
        child: InkWell(
          onTap: onSelect,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 9, 8, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 3,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                item.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16,
                                  height: 1.35,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: colors.text,
                                ),
                              ),
                              if (selected) const _CurrentSourceBadge(),
                              if (item.pinned && !managing)
                                Icon(
                                  Icons.push_pin,
                                  size: 14,
                                  color: colors.accentForeground,
                                  semanticLabel: '已置顶',
                                ),
                              if (item.demoted)
                                Icon(
                                  Icons.vertical_align_bottom,
                                  size: 14,
                                  color: colors.secondary,
                                  semanticLabel: '已置底',
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            [
                              if (imported) '本地导入',
                              if (item.source.accessNote.isNotEmpty)
                                item.source.accessNote,
                              if (item.source.accessNote.isEmpty ||
                                  item.customization.note.isNotEmpty)
                                item.subtitle,
                            ].join(' · '),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: metadataStyle.copyWith(fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                    if (managing) ...[
                      const SizedBox(width: 4),
                      Semantics(
                        label: '启用${item.name}',
                        child: Switch.adaptive(
                          key: ValueKey('source-access-${item.source.id}'),
                          value: item.source.enabled,
                          onChanged: onAccessChanged,
                        ),
                      ),
                      SourcePinButton(item: item),
                      SourceCustomizationMenu(
                        item: item,
                        onCheck: onCheck,
                        imported: imported,
                      ),
                    ],
                  ],
                ),
                if (status != null || tags.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (status != null)
                          DefaultTextStyle.merge(
                            style: metadataStyle,
                            child: status!,
                          ),
                        for (final tag in tags)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.secondary.withValues(alpha: .1),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              child: Text(tag.label, style: metadataStyle),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CurrentSourceBadge extends StatelessWidget {
  const _CurrentSourceBadge();

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: colors.accentForeground,
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_rounded, size: 14, color: colors.surface),
            const SizedBox(width: 3),
            Text(
              '当前',
              semanticsLabel: '当前来源',
              style: TextStyle(
                fontSize: 12,
                height: 1.3,
                fontWeight: FontWeight.w600,
                color: colors.surface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SourcePinButton extends ConsumerWidget {
  const SourcePinButton({super.key, required this.item});
  final VodSourcePresentation item;

  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
    key: ValueKey('source-pin-${item.source.id}'),
    tooltip: '${item.pinned ? '取消置顶' : '置顶'}${item.name}',
    constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
    padding: const EdgeInsets.all(12),
    icon: Icon(
      item.pinned ? Icons.push_pin : Icons.push_pin_outlined,
      size: 20,
      color: item.pinned
          ? context.appColors.accentForeground
          : context.appColors.secondary,
    ),
    onPressed: () async {
      try {
        await ref
            .read(vodSourceCustomizationsProvider.notifier)
            .togglePinned(item.source.id);
      } catch (_) {
        if (context.mounted) showAppToast(context, '保存失败，请重试');
      }
    },
  );
}

class SourceCustomizationMenu extends ConsumerWidget {
  const SourceCustomizationMenu({
    super.key,
    required this.item,
    this.onCheck,
    this.quick = false,
    this.imported = false,
  });
  final bool imported;
  final bool quick;
  final VodSourcePresentation item;
  final VoidCallback? onCheck;

  Future<void> _act(BuildContext context, WidgetRef ref, String action) async {
    if (action == 'remove') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('移除「${item.name}」？'),
          content: const Text('仅移除本地来源，保留观看记录、备注和下载。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('移除'),
            ),
          ],
        ),
      );
      if (confirmed == true && context.mounted) {
        try {
          await ref
              .read(localVodSourcesProvider.notifier)
              .remove(item.source.id);
        } catch (_) {
          if (context.mounted) showAppToast(context, '移除失败，请重试');
        }
      }
      return;
    }
    if (action == 'check') {
      onCheck?.call();
      return;
    }
    if (action == 'edit') {
      await SourceEditSheet.show(
        context,
        item.source,
        item.customization,
        includeDisplayName: !quick,
      );
      return;
    }
    if (action == 'reset') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('恢复此源设置？'),
          content: const Text('清除显示名、标签、备注、置顶和置底，观看记录将保留。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('恢复'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    try {
      final notifier = ref.read(vodSourceCustomizationsProvider.notifier);
      if (action == 'pin') {
        await notifier.togglePinned(item.source.id);
      } else if (action == 'bottom') {
        await notifier.toggleDemoted(item.source.id);
        if (context.mounted) {
          showAppToast(context, item.demoted ? '已取消置底' : '已置底');
        }
      } else {
        await notifier.reset(item.source.id);
      }
    } catch (_) {
      if (context.mounted) showAppToast(context, '保存失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => Builder(
    builder: (anchorContext) => IconButton(
      key: ValueKey(
        quick
            ? 'source-quick-menu-${item.source.id}'
            : 'source-menu-${item.source.id}',
      ),
      tooltip: '${item.name}更多操作',
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      padding: const EdgeInsets.all(12),
      icon: Icon(
        Icons.more_horiz,
        size: 20,
        color: context.appColors.secondary,
      ),
      onPressed: () async {
        final action = await showAppAnchoredMenu<String>(
          anchorContext: anchorContext,
          width: 220,
          builder: (menuContext) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final entry
                    in quick
                        ? [
                            (
                              'pin',
                              item.pinned ? '取消置顶' : '置顶',
                              Icons.push_pin_outlined,
                            ),
                            ('edit', '编辑备注', Icons.edit_outlined),
                          ]
                        : [
                            (
                              'bottom',
                              item.demoted ? '取消置底' : '置底',
                              Icons.vertical_align_bottom,
                            ),
                            ('edit', '编辑', Icons.edit_outlined),
                            if (onCheck != null)
                              ('check', '检测来源', Icons.network_check),
                            ('reset', '恢复此源设置', Icons.restore),
                            if (imported)
                              ('remove', '移除本地来源', Icons.delete_outline),
                          ])
                  ListTile(
                    minTileHeight: 44,
                    visualDensity: VisualDensity.standard,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                    minLeadingWidth: 20,
                    horizontalTitleGap: 12,
                    leading: Icon(entry.$3, size: 20),
                    title: Text(entry.$2, style: const TextStyle(fontSize: 13)),
                    onTap: () => Navigator.pop(menuContext, entry.$1),
                  ),
              ],
            ),
          ),
        );
        if (action != null && context.mounted) {
          await _act(context, ref, action);
        }
      },
    ),
  );
}

class SourceHealthIndicator extends StatelessWidget {
  const SourceHealthIndicator({super.key, this.health, this.checking = false});
  final SourceHealth? health;
  final bool checking;

  @override
  Widget build(BuildContext context) {
    final result = health;
    final time = result?.checkedAt;
    String two(int value) => value.toString().padLeft(2, '0');
    final timestamp = time == null
        ? ''
        : '${time.month}-${time.day} ${two(time.hour)}:${two(time.minute)}';
    final description = checking
        ? '正在检测列表接口'
        : result == null
        ? '尚未检测'
        : result.ok
        ? '上次检测：成功 · ${result.latencyMs}ms · $timestamp'
        : '上次检测：失败 · ${result.message ?? '未知错误'} · $timestamp';
    return Tooltip(
      message: description,
      excludeFromSemantics: true,
      child: Semantics(
        label: description,
        excludeSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (checking) ...[
              const SizedBox.square(
                dimension: 12,
                child: CircularProgressIndicator(strokeWidth: 1.5),
              ),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                checking
                    ? '列表检测中'
                    : result == null
                    ? '尚未检测'
                    : result.ok
                    ? '列表可用 · ${result.latencyMs} ms'
                    : '列表检测失败',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  height: 16 / 12,
                  color: checking || result == null
                      ? context.appColors.secondary
                      : result.ok
                      ? context.appColors.success
                      : context.appColors.error,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

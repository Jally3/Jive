import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/theme.dart';
import '../data/video_repository.dart';
import '../data/vod_source/source_quick_probe.dart';
import '../data/vod_source/vod_source_access.dart';
import '../data/vod_source/vod_source_customization_provider.dart';
import '../data/vod_source/vod_source_preferences.dart';
import '../data/vod_source/vod_source_registry.dart';
import '../data/vod_source/vod_source_presentation.dart';
import '../data/vod_source/vod_source_health_provider.dart';
import '../data/vod_source/vod_source_health_service.dart';
import '../domain/vod_source.dart';
import '../features/settings/local_source_import.dart';
import '../features/settings/source_management_page.dart';
import '../domain/vod_source_customization.dart';
import 'app_states.dart';
import 'app_toast.dart';
import 'source_personalization.dart';
import 'source_health_dialog.dart';

class SourceSelectorSheet extends ConsumerWidget {
  const SourceSelectorSheet({
    super.key,
    this.selectedId,
    this.temporaryHome = false,
  });

  final String? selectedId;
  final bool temporaryHome;

  static Future<void> show(
    BuildContext context, {
    String? selectedId,
    bool temporaryHome = false,
  }) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0xAD000000),
    constraints: const BoxConstraints(maxWidth: 600),
    builder: (_) => SourceSelectorSheet(
      selectedId: selectedId,
      temporaryHome: temporaryHome,
    ),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = temporaryHome
        ? ref.watch(vodSourceRegistryProvider).value?.findById(selectedId ?? '')
        : null;
    final saved = temporaryHome
        ? ref.watch(selectedVodSourceProvider).value
        : null;
    final settings = temporaryHome
        ? ref.watch(vodSourceCustomizationsProvider).value
        : null;
    final height =
        MediaQuery.sizeOf(context).height *
        (MediaQuery.textScalerOf(context).scale(14) >= 21 ? .94 : .76);
    final theme = buildSourceTheme(Theme.of(context));
    final palette = theme.extension<AppPalette>()!;
    return Theme(
      data: theme,
      child: Material(
        color: palette.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: height,
            child: Column(
              children: [
                Container(
                  width: 32,
                  height: 4,
                  margin: const EdgeInsets.only(top: 10, bottom: 6),
                  decoration: BoxDecoration(
                    color: palette.secondary.withValues(alpha: .38),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                if (current != null && saved != null && current != saved)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: height * .38),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                      child: Column(
                        children: [
                          Text(
                            '首页临时来源：${vodSourceDisplayName(current, settings)}',
                          ),
                          Text('默认来源：${vodSourceDisplayName(saved, settings)}'),
                          Wrap(
                            alignment: WrapAlignment.center,
                            children: [
                              TextButton(
                                onPressed: () =>
                                    _selectSource(context, ref, saved),
                                child: Text(
                                  '切回${vodSourceDisplayName(saved, settings)}',
                                ),
                              ),
                              TextButton(
                                onPressed: () =>
                                    _selectSource(context, ref, current),
                                child: Text(
                                  '将${vodSourceDisplayName(current, settings)}设为默认',
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(child: SourcePanel(selectedId: selectedId)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _selectSource(
  BuildContext context,
  WidgetRef ref,
  VodSource source, {
  bool isPage = false,
}) async {
  final route = ModalRoute.of(context);
  try {
    await ref.read(selectedVodSourceProvider.notifier).select(source);
    if (!context.mounted || route?.isCurrent != true) return;
    if (isPage) {
      showAppToast(context, '当前来源已切换');
    } else {
      Navigator.pop(context);
    }
  } catch (_) {
    if (context.mounted) showAppToast(context, '来源切换失败，请重试');
  }
}

/// Both entry points use the same mode, filters, source actions and health state.
class SourcePanel extends ConsumerStatefulWidget {
  const SourcePanel({
    super.key,
    this.selectedId,
    this.isPage = false,
    this.openRestricted = false,
  });
  final String? selectedId;
  final bool isPage;
  final bool openRestricted;

  @override
  ConsumerState<SourcePanel> createState() => _SourcePanelState();
}

class _SourcePanelState extends ConsumerState<SourcePanel> {
  final _probe = SourceQuickProbe();
  final _listScroll = ScrollController();
  final _expanded = {SourceAccessGroup.mainland, SourceAccessGroup.other};
  final _restrictedHeading = GlobalKey();
  final _saving = <String>{};
  final _rowKeys = <String, GlobalKey>{};
  bool _revealRestrictedOnLoad = false;
  late bool _managing;
  VodContentTag? _tag;

  void _revealTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_listScroll.hasClients) _listScroll.jumpTo(0);
    });
  }

  @override
  void initState() {
    super.initState();
    _probe.addListener(_onProbeChanged);
    _managing = widget.isPage;
    if (widget.openRestricted) {
      _expanded.add(SourceAccessGroup.restricted);
      _revealRestrictedOnLoad = true;
    }
  }

  @override
  void dispose() {
    _probe.dispose();
    _listScroll.dispose();
    super.dispose();
  }

  void _onProbeChanged() => setState(() {});

  void _toggleMode() {
    // Management rows may include health details and have a different height.
    // Keep the source nearest the centre of the visible list in the same place.
    GlobalKey? anchor;
    var bestDistance = double.infinity;
    var alignment = .5;
    final panel = context.findRenderObject() as RenderBox;
    final panelCenter = panel.localToGlobal(panel.size.center(Offset.zero));
    for (final key in _rowKeys.values) {
      final rowContext = key.currentContext;
      if (rowContext == null) continue;
      final row = rowContext.findRenderObject() as RenderBox;
      final scrollable = Scrollable.of(rowContext);
      if (scrollable.position.pixels <= scrollable.position.minScrollExtent) {
        continue;
      }
      final viewport = scrollable.context.findRenderObject() as RenderBox;
      final centre = row.localToGlobal(row.size.center(Offset.zero));
      final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
      if (!bounds.contains(Offset(panelCenter.dx, centre.dy))) continue;
      final distance = (centre.dy - bounds.center.dy).abs();
      if (distance < bestDistance) {
        anchor = key;
        bestDistance = distance;
        final travel = bounds.height - row.size.height;
        alignment = travel <= 0
            ? .5
            : ((centre.dy - row.size.height / 2 - bounds.top) / travel).clamp(
                0.0,
                1.0,
              );
      }
    }
    setState(() => _managing = !_managing);
    if (anchor == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final rowContext = anchor?.currentContext;
      if (!mounted || rowContext == null) return;
      Scrollable.of(rowContext).position.ensureVisible(
        rowContext.findRenderObject()!,
        alignment: alignment,
      );
    });
  }

  void _filter(VodContentTag? tag) {
    setState(() => _tag = tag);
    _revealTop();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(vodSourceRegistryProvider, (previous, next) {
      final old = previous?.value;
      final current = next.asData?.value;
      if (old == null || current == null) return;
      final disabled = old.enabledSources.any(
        (source) => current.findById(source.id)?.enabled != true,
      );
      if (disabled) {
        if (_probe.running) _probe.cancel();
      }
    });
    ref.listen(vodSourceCustomizationsProvider, (previous, next) {
      final oldPins = previous?.value?.pinnedSourceIds;
      final pins = next.value?.pinnedSourceIds;
      if (oldPins != null && pins != null && !listEquals(oldPins, pins)) {
        _revealTop();
      }
    });
    final registry = ref.watch(vodSourceRegistryProvider);
    final settings = ref.watch(vodSourceCustomizationsProvider);
    final globalSourceId = ref.watch(selectedVodSourceProvider).value?.id;
    return Column(
      children: [
        _header(),
        if (widget.isPage && _managing)
          _pageActions(registry.value?.enabledSources ?? const []),
        Expanded(
          child: registry.when(
            loading: () => const AppLoadingView(label: '正在加载来源…'),
            error: (_, _) => AppErrorView(
              message: '来源加载失败',
              onRetry: () => ref.invalidate(vodSourceRegistryProvider),
            ),
            data: (registry) => settings.when(
              loading: () => const AppLoadingView(label: '正在加载来源设置…'),
              error: (_, _) => AppErrorView(
                message: '来源设置加载失败',
                onRetry: () => ref.invalidate(vodSourceCustomizationsProvider),
              ),
              data: (settings) {
                final sources = _managing
                    ? registry.allSources
                    : registry.enabledSources;
                final hasTags = sources.any(
                  (s) => settings.forSource(s.id).tags.isNotEmpty,
                );
                if (!hasTags) _tag = null;
                final items = presentVodSources(sources, settings, tag: _tag);
                final initial = registry.findById(widget.selectedId ?? '');
                final currentId = initial?.enabled == true
                    ? initial!.id
                    : globalSourceId;
                final canProbe =
                    !_managing && !widget.isPage && items.isNotEmpty;
                return Column(
                  children: [
                    if (_managing && !widget.isPage)
                      _managementToolbar(registry.enabledSources),
                    if (hasTags || canProbe)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          children: [
                            if (hasTags) _tagFilter(_tag),
                            const Spacer(),
                            if (canProbe)
                              _quickProbeButton(registry.enabledSources),
                          ],
                        ),
                      ),
                    Expanded(
                      child: _sourceList(
                        items: items,
                        currentId: currentId,
                        settings: settings,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _header() {
    final title = Semantics(
      header: true,
      child: Text(
        _managing || widget.isPage ? '来源管理' : '选择来源',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: widget.isPage ? 23 : 20,
          fontWeight: widget.isPage ? FontWeight.w700 : FontWeight.w600,
          color: context.appColors.text,
        ),
      ),
    );
    final actions = <Widget>[
      if (_managing && !widget.isPage) const LocalSourceImportButton(),
      TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          foregroundColor: widget.isPage
              ? context.appColors.accentForeground
              : context.appColors.secondary,
          backgroundColor: widget.isPage
              ? context.appColors.accentForeground.withValues(alpha: .10)
              : null,
        ),
        onPressed: _toggleMode,
        child: Text(_managing ? '完成' : '管理来源'),
      ),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(widget.isPage ? 4 : 20, 4, 8, 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stackActions =
              !widget.isPage &&
              constraints.maxWidth <
                  MediaQuery.textScalerOf(context).scale(14) * 17;
          final heading = Row(
            children: [
              if (widget.isPage) const BackButton(),
              Expanded(child: title),
              if (!stackActions) ...actions,
            ],
          );
          if (!stackActions) return heading;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              heading,
              Wrap(alignment: WrapAlignment.end, children: actions),
            ],
          );
        },
      ),
    );
  }

  Widget _tagFilter(VodContentTag? selected) {
    final colors = context.appColors;
    final active = selected != null;
    final foreground = active ? colors.accentForeground : colors.secondary;
    final accentFill = colors.accentForeground.withValues(alpha: .12);
    final radius = BorderRadius.circular(24);
    final selectedValue = selected?.name ?? 'all';
    return PopupMenuButton<String>(
      key: const ValueKey('source-tag-filter'),
      tooltip: '按我的标签筛选',
      position: PopupMenuPosition.under,
      offset: const Offset(0, 4),
      borderRadius: radius,
      constraints: const BoxConstraints(minWidth: 144, maxWidth: 200),
      color: colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shadowColor: Colors.black.withValues(alpha: .22),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.divider),
      ),
      clipBehavior: Clip.antiAlias,
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
      onSelected: (name) =>
          _filter(name == 'all' ? null : VodContentTag.values.byName(name)),
      itemBuilder: (_) => [
        for (final (value, label) in [
          ('all', '全部'),
          for (final tag in VodContentTag.values) (tag.name, tag.label),
        ])
          PopupMenuItem(
            key: ValueKey('source-tag-$value'),
            value: value,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Semantics(
              selected: value == selectedValue,
              child: Ink(
                decoration: BoxDecoration(
                  color: value == selectedValue ? accentFill : null,
                  borderRadius: BorderRadius.circular(10),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: value == selectedValue
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: value == selectedValue
                              ? colors.accentForeground
                              : colors.text,
                        ),
                      ),
                    ),
                    if (value == selectedValue)
                      Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: colors.accentForeground,
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Ink(
          decoration: BoxDecoration(
            color: active ? accentFill : colors.surface,
            border: Border.all(
              color: active
                  ? colors.accentForeground.withValues(alpha: .24)
                  : colors.divider,
            ),
            borderRadius: radius,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.tune_rounded, size: 16, color: foreground),
              const SizedBox(width: 6),
              Text(
                selected?.label ?? '筛选',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: foreground,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 16,
                color: foreground,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sourceList({
    required List<VodSourcePresentation> items,
    required String? currentId,
    required VodSourceCustomizations settings,
  }) {
    const key = ValueKey('source-list');
    final tag = _tag;
    final showMissing = _managing && tag == null;
    if (items.isEmpty &&
        showMissing &&
        _missingSourceIds(settings).isNotEmpty) {
      return SingleChildScrollView(
        key: key,
        controller: _listScroll,
        child: Column(
          children: [
            const SizedBox(
              height: 180,
              child: AppEmptyView(message: '暂时没有可用的来源'),
            ),
            _missingSettings(settings),
          ],
        ),
      );
    }
    if (items.isEmpty) {
      return Column(
        children: [
          Expanded(
            child: AppEmptyView(
              message: tag == null ? '暂时没有可用的来源' : '这里还没有标记为${tag.label}的来源',
            ),
          ),
          if (!_managing && tag == null)
            TextButton(onPressed: _manageMore, child: const Text('选择要开启的来源')),
          if (tag != null)
            TextButton(
              onPressed: () => _filter(null),
              child: const Text('显示全部'),
            ),
        ],
      );
    }
    // A source directory is small. Eager layout allows precise positioning with
    // variable-height notes/tags and text scaling, without guessing row heights.
    final importedIds = ref.watch(vodSourceRegistryProvider).value?.importedIds;
    final checking = ref.watch(vodSourceHealthProvider).value?.checking;
    Widget tile(VodSourcePresentation item) => KeyedSubtree(
      key: _rowKeys.putIfAbsent(item.source.id, GlobalKey.new),
      child: PersonalizedSourceTile(
        imported: importedIds?.contains(item.source.id) ?? false,
        key: widget.isPage
            ? ValueKey('managed-source-${item.source.id}')
            : ValueKey('source-row-${item.source.id}'),
        item: item,
        selected: item.source.id == currentId,
        managing: _managing,
        settingsPage: widget.isPage || _managing,
        onAccessChanged: !_managing || _saving.contains(item.source.id)
            ? null
            : (enabled) => _setEnabled(item.source, enabled),
        quickActions: !widget.isPage && !_managing,
        status: _managing
            ? _HealthSummary(source: item.source)
            : _probeStatus(item.source),
        onProbe: _managing && checking?.contains(item.source.id) != true
            ? () => _probeSource(item.source)
            : null,
        onCheck: _managing && checking?.contains(item.source.id) != true
            ? () => _check(item.source)
            : null,
        onSelect: _managing
            ? null
            : () => _selectSource(
                context,
                ref,
                item.source,
                isPage: widget.isPage,
              ),
      ),
    );
    final picker = !_managing && !widget.isPage;
    VodSourcePresentation? current;
    final groups = <SourceAccessGroup, List<VodSourcePresentation>>{};
    for (final item in items) {
      if (picker && item.source.id == currentId) {
        current = item;
        continue;
      }
      (groups[item.source.accessGroup] ??= []).add(item);
    }
    if (_revealRestrictedOnLoad &&
        groups.containsKey(SourceAccessGroup.restricted)) {
      _revealRestrictedOnLoad = false;
      _revealRestricted();
    }
    final groupOrder = picker
        ? const [
            SourceAccessGroup.mainland,
            SourceAccessGroup.partial,
            SourceAccessGroup.restricted,
            SourceAccessGroup.other,
          ]
        : SourceAccessGroup.values;
    return CustomScrollView(
      key: key,
      controller: _listScroll,
      slivers: [
        if (current != null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
            sliver: SliverToBoxAdapter(child: tile(current)),
          ),
        for (final group in groupOrder)
          if (groups.containsKey(group))
            SliverMainAxisGroup(
              slivers: [
                PinnedHeaderSliver(
                  child: _groupHeader(
                    group,
                    groups[group]!,
                    picker: picker,
                    checking: checking,
                  ),
                ),
                if (!_managing || _expanded.contains(group))
                  SliverToBoxAdapter(
                    child: Column(
                      children: [for (final item in groups[group]!) tile(item)],
                    ),
                  ),
              ],
            ),
        if (showMissing) SliverToBoxAdapter(child: _missingSettings(settings)),
      ],
    );
  }

  Widget _groupHeader(
    SourceAccessGroup group,
    List<VodSourcePresentation> items, {
    required bool picker,
    required Set<String>? checking,
  }) {
    final colors = context.appColors;
    final label = _groupLabel(group, picker: picker);
    final expanded = _expanded.contains(group);
    final busy = items.any(
      (item) => checking?.contains(item.source.id) == true,
    );
    final heading = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 10, 16, 10),
      child: Text(
        '$label · ${items.length}',
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: colors.secondary,
        ),
      ),
    );

    void toggle() => setState(() {
      if (!_expanded.remove(group)) _expanded.add(group);
    });

    return Material(
      key: group == SourceAccessGroup.restricted ? _restrictedHeading : null,
      color: colors.surface,
      child: !_managing
          ? heading
          : Padding(
              padding: const EdgeInsetsDirectional.only(end: 6),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: toggle,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: heading,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: busy
                        ? '正在检测$label'
                        : '检测$label（${items.length} 个来源）',
                    color: colors.accentForeground,
                    onPressed: busy
                        ? null
                        : () => _checkSources(
                            items.map((item) => item.source),
                            includeDisabled: true,
                          ),
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.network_check, size: 20),
                  ),
                  IconButton(
                    tooltip: '${expanded ? '收起' : '展开'}$label',
                    onPressed: toggle,
                    icon: Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _quickProbeButton(List<VodSource> sources) => TextButton(
    style: TextButton.styleFrom(
      foregroundColor: context.appColors.secondary,
      minimumSize: const Size(44, 44),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    onPressed: _probe.running
        ? null
        : () => _probe.run(ref.read(videoRepositoryProvider), sources),
    child: Text(
      _probe.running ? '检测 ${_probe.completed}/${_probe.total}' : '快速检测',
      style: const TextStyle(fontSize: 13),
    ),
  );

  String _groupLabel(SourceAccessGroup group, {required bool picker}) =>
      switch (group) {
        SourceAccessGroup.mainland => picker ? '可用' : '内地可用',
        SourceAccessGroup.restricted => '网络受限',
        SourceAccessGroup.partial => '部分可用',
        SourceAccessGroup.other => picker ? '其他已开启' : '其他来源',
      };

  void _manageMore() {
    if (!widget.isPage) {
      SourceManagementPage.show(context, openRestricted: true);
      return;
    }
    setState(() {
      _managing = true;
      _tag = null;
      _expanded.add(SourceAccessGroup.restricted);
    });
    _revealRestricted();
  }

  void _revealRestricted() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _restrictedHeading.currentContext;
      if (mounted && target != null) Scrollable.ensureVisible(target);
    });
  }

  Future<void> _setEnabled(VodSource source, bool enabled) async {
    setState(() => _saving.add(source.id));
    final selected = ref.read(selectedVodSourceProvider).value?.id;
    try {
      await ref
          .read(sourceAccessOverridesProvider.notifier)
          .setEnabled(source.id, enabled);
      if (!mounted || enabled || selected != source.id) return;
      await ref.read(vodSourceRegistryProvider.future);
      if (!mounted) return;
      final next = ref.read(selectedVodSourceProvider).value;
      final name = next == null
          ? null
          : vodSourceDisplayName(
              next,
              ref.read(vodSourceCustomizationsProvider).value,
            );
      showAppToast(context, name == null ? '已关闭全部来源' : '已切换到$name');
    } catch (_) {
      if (mounted) showAppToast(context, '来源开关保存失败，请重试');
    } finally {
      if (mounted) setState(() => _saving.remove(source.id));
    }
  }

  Widget? _probeStatus(VodSource source) {
    final status = _probe.status(source.id);
    if (status == null) {
      final list = ref
          .read(sourceHealthServiceProvider)
          .stateFor(source, SourceCapability.list);
      if (list.status != SourceHealthStatus.healthy ||
          list.lastResult == null) {
        return null;
      }
      return Text(
        '最近列表响应 ${list.lastResult!.latencyMs} ms',
        style: TextStyle(fontSize: 12, color: context.appColors.secondary),
      );
    }
    final label = switch (status) {
      QuickProbeStatus.waiting => '待检测',
      QuickProbeStatus.checking => '检测中',
      QuickProbeStatus.available => '有样本',
      QuickProbeStatus.empty => '样本无内容',
      QuickProbeStatus.timeout => '超时',
      QuickProbeStatus.failed => '检测失败',
    };
    return Text(
      label,
      style: TextStyle(
        fontSize: 12,
        color: status == QuickProbeStatus.available
            ? context.appColors.success
            : context.appColors.secondary,
      ),
    );
  }

  Widget _pageActions(List<VodSource> sources) {
    final health = ref.watch(vodSourceHealthProvider).value;
    final pending = health?.checking.length ?? 0;
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: TextButtonTheme(
        data: TextButtonThemeData(
          style: TextButton.styleFrom(
            backgroundColor: colors.surface,
            foregroundColor: colors.text,
            iconColor: colors.accentForeground,
            minimumSize: const Size(44, 46),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colors.divider),
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(child: LocalSourceImportButton()),
                const SizedBox(width: 8),
                Expanded(
                  child: TextButton.icon(
                    icon: Icon(
                      pending > 0
                          ? Icons.stop_circle_outlined
                          : Icons.network_check,
                      size: 18,
                    ),
                    label: Text(
                      pending > 0 ? '取消排队' : '检测已开启来源',
                      textAlign: TextAlign.center,
                    ),
                    onPressed: pending > 0
                        ? ref
                              .read(vodSourceHealthProvider.notifier)
                              .cancelPendingChecks
                        : sources.isEmpty
                        ? null
                        : () => _checkSources(sources),
                  ),
                ),
              ],
            ),
            if (pending > 0 || health?.unsaved == true)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  [
                    if (pending > 0) '检测列表中 · 剩余 $pending 个',
                    if (health?.unsaved == true) '本次结果未保存',
                  ].join(' · '),
                  style: TextStyle(fontSize: 12, color: colors.secondary),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _managementToolbar(List<VodSource> sources) {
    final health = ref.watch(vodSourceHealthProvider).value;
    final checking = health?.checking.isNotEmpty ?? false;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: health?.unsaved == true
                ? Text(
                    '本次结果未保存',
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appColors.secondary,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          if (checking)
            TextButton(
              onPressed: () => ref
                  .read(vodSourceHealthProvider.notifier)
                  .cancelPendingChecks(),
              child: const Text('取消排队'),
            ),
          TextButton.icon(
            style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
            onPressed: checking || sources.isEmpty
                ? null
                : () => _checkSources(sources),
            icon: const Icon(Icons.network_check, size: 18),
            label: Text(
              checking ? '检测列表中…' : '检测已开启来源',
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _check(VodSource source) =>
      showSourceHealthDialog(context, source: source, autoStart: true);

  Future<void> _probeSource(VodSource source) async {
    try {
      await ref.read(vodSourceHealthProvider.notifier).check(source);
    } catch (_) {
      if (mounted) showAppToast(context, '来源探测未完成，请重试');
    }
  }

  Future<void> _checkSources(
    Iterable<VodSource> sources, {
    bool includeDisabled = false,
  }) async {
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      await ref
          .read(vodSourceHealthProvider.notifier)
          .checkAll(
            sources,
            includeDisabled: includeDisabled,
            canStart: (source) {
              final current = container
                  .read(vodSourceRegistryProvider)
                  .value
                  ?.findById(source.id);
              return current != null && (includeDisabled || current.enabled);
            },
          );
    } catch (_) {
      if (mounted) showAppToast(context, '列表检测未完成，请重试');
    }
  }

  List<String> _missingSourceIds(VodSourceCustomizations settings) {
    final registry = ref.read(vodSourceRegistryProvider).value!;
    return {
      ...settings.sources.keys,
      ...settings.pinnedSourceIds,
      ...settings.demotedSourceIds,
    }.where((id) => registry.findById(id) == null).toList();
  }

  Widget _missingSettings(VodSourceCustomizations settings) {
    final missing = _missingSourceIds(settings);
    if (missing.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      title: Text(
        '已不可用的个性化来源（${missing.length}）',
        style: const TextStyle(fontSize: 13),
      ),
      children: [
        for (final id in missing)
          ListTile(
            title: Text(
              settings.forSource(id).displayName.isEmpty
                  ? id
                  : settings.forSource(id).displayName,
            ),
            subtitle: const Text('来源目录中已不存在，个人设置仍保留'),
            trailing: TextButton(
              onPressed: () => _clearMissing(id),
              child: const Text('清除'),
            ),
          ),
      ],
    );
  }

  Future<void> _clearMissing(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除个人设置？'),
        content: const Text('仅清除此不可用来源的显示名、标签、备注、置顶和置底。'),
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
    try {
      await ref.read(vodSourceCustomizationsProvider.notifier).reset(id);
    } catch (_) {
      if (mounted) showAppToast(context, '保存失败，请重试');
    }
  }
}

class SourceIndicatorButton extends ConsumerWidget {
  const SourceIndicatorButton({
    super.key,
    this.overrideSelectedId,
    this.temporaryHome = false,
    this.style,
    this.compact = false,
  });
  final String? overrideSelectedId;
  final bool temporaryHome;
  final ButtonStyle? style;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sourceId =
        overrideSelectedId ?? ref.watch(selectedVodSourceProvider).value?.id;
    final registry = ref.watch(vodSourceRegistryProvider).value;
    final source = registry?.findById(sourceId ?? '');
    final isiOS = Theme.of(context).platform == TargetPlatform.iOS;
    final labelStyle = TextStyle(
      fontSize: compact ? 12 : 13,
      fontWeight: FontWeight.w500,
    );
    final label = Semantics(
      hint: '切换来源',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: source == null
                ? Text(
                    sourceId ?? '加载中',
                    style: compact ? labelStyle : null,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                : SourceNameText(
                    source: source,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: labelStyle,
                  ),
          ),
          if (temporaryHome) ...[
            const SizedBox(width: 4),
            Text('临时', style: labelStyle),
          ],
          const SizedBox(width: 4),
          ExcludeSemantics(
            child: Text('▾', style: TextStyle(fontSize: compact ? 10 : 13)),
          ),
        ],
      ),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: (MediaQuery.sizeOf(context).width * .45).clamp(80.0, 240.0),
      ),
      child: TextButton(
        key: const ValueKey('source-indicator-button'),
        onPressed: () => SourceSelectorSheet.show(
          context,
          selectedId: overrideSelectedId,
          temporaryHome: temporaryHome,
        ),
        style: (style ?? const ButtonStyle()).merge(
          TextButton.styleFrom(
            foregroundColor: context.appColors.secondary,
            padding: compact
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: 12),
            minimumSize: compact ? const Size(44, 48) : null,
            tapTargetSize: compact ? MaterialTapTargetSize.padded : null,
            visualDensity: compact && isiOS
                ? const VisualDensity(vertical: -1)
                : null,
            alignment: compact ? Alignment.topCenter : null,
          ),
        ),
        child: compact
            ? Padding(
                padding: EdgeInsets.only(top: isiOS ? 2 : 4),
                child: Ink(
                  key: const ValueKey('source-indicator-capsule'),
                  decoration: const ShapeDecoration(
                    color: Color(0x94000000),
                    shape: StadiumBorder(),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 28),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Align(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: label,
                      ),
                    ),
                  ),
                ),
              )
            : label,
      ),
    );
  }
}

class _HealthSummary extends ConsumerWidget {
  const _HealthSummary({required this.source});
  final VodSource source;
  String _label(SourceCapabilityHealth state) => switch (state.status) {
    SourceHealthStatus.healthy => '搜索正常',
    SourceHealthStatus.degraded => '搜索近期失败',
    SourceHealthStatus.cooling => '搜索暂缓至 ${_time(state.cooldownUntil!)}',
    SourceHealthStatus.trial => '搜索待尝试',
    SourceHealthStatus.unknown => '搜索尚未验证',
  };
  static String _time(DateTime value) =>
      '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.watch(sourceHealthServiceProvider);
    final checks = ref.watch(vodSourceHealthProvider).value;
    final checking = checks?.checking.contains(source.id) ?? false;
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final listHealth = service.stateFor(source, SourceCapability.list);
        final sample = listHealth.lastResult;
        // Clearing shared evidence must also hide the compatibility projection.
        final manualResult = listHealth.samples.isEmpty
            ? null
            : checks?.results[source.id];
        // Shared records survive restarts; an older legacy check must not hide
        // newer list evidence collected by the repository or another screen.
        final result =
            sample == null ||
                (manualResult != null &&
                    !manualResult.checkedAt.isBefore(sample.finishedAt))
            ? manualResult
            : SourceHealth(
                ok: sample.outcome == SourceHealthOutcome.success,
                latencyMs: sample.latencyMs,
                checkedAt: sample.finishedAt,
                message: sample.reason?.name,
                legacy: sample.legacy,
              );
        return InkWell(
          onTap: () => _details(context, ref, service),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (checking || result != null) ...[
                SourceHealthIndicator(health: result, checking: checking),
                const SizedBox(height: 2),
              ],
              if (source.search)
                Text(
                  _label(service.stateFor(source, SourceCapability.search)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, height: 16 / 12),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _details(
    BuildContext context,
    WidgetRef ref,
    SourceHealthService service,
  ) => showSourceHealthDialog(context, source: source);
}

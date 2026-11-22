import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../settings/source_management_page.dart';
import '../../data/vod_source/vod_source_customization_provider.dart';
import '../../data/vod_source/vod_source_presentation.dart';
import '../../domain/vod_source.dart';
import '../../domain/vod_source_customization.dart';
import '../../shared/source_personalization.dart';
import 'multi_source_search_controller.dart';

enum SearchSourcesFilter { all, unsearched, queried, problems }

class SearchSourcesSheet extends ConsumerStatefulWidget {
  const SearchSourcesSheet({
    super.key,
    required this.sources,
    required this.states,
    required this.deferred,
    required this.activeSourceId,
    required this.onSearchSelected,
    required this.onViewResults,
    this.onRetry,
    this.initialFilter = SearchSourcesFilter.all,
  });

  final List<VodSource> sources;
  final Map<String, SourceSearchState> states;
  final Set<String> deferred;
  final String activeSourceId;
  final Future<bool> Function(Set<String>) onSearchSelected;
  final ValueChanged<String> onViewResults;
  final ValueChanged<String>? onRetry;
  final SearchSourcesFilter initialFilter;

  @override
  ConsumerState<SearchSourcesSheet> createState() => _SearchSourcesSheetState();
}

class _SearchSourcesSheetState extends ConsumerState<SearchSourcesSheet> {
  late SearchSourcesFilter _filter = widget.initialFilter;
  final Set<String> _selected = {};
  bool _submitting = false;

  bool _canSelect(String id) =>
      id != widget.activeSourceId &&
      canSupplementSearchSource(
        widget.states[id],
        deferred: widget.deferred.contains(id),
      );

  @override
  void didUpdateWidget(covariant SearchSourcesSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    final known = widget.sources.map((source) => source.id).toSet();
    _selected.removeWhere((id) => !known.contains(id) || !_canSelect(id));
  }

  void _toggle(String id) {
    if (_submitting || !_canSelect(id)) return;
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  Future<void> _submit() async {
    if (_submitting || _selected.isEmpty) return;
    setState(() => _submitting = true);
    try {
      final accepted = await widget.onSearchSelected(Set.of(_selected));
      if (accepted && mounted) _selected.clear();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  bool _isDeferred(String id) =>
      widget.deferred.contains(id) &&
      widget.states[id]?.pending != true &&
      widget.states[id]?.error == null;

  @override
  Widget build(BuildContext context) {
    final settings =
        ref.watch(vodSourceCustomizationsProvider).value ??
        VodSourceCustomizations();
    final ordered = presentVodSources(widget.sources, settings).where((item) {
      final state = widget.states[item.source.id];
      return switch (_filter) {
        SearchSourcesFilter.all => true,
        SearchSourcesFilter.unsearched =>
          state?.queried != true && state?.pending != true,
        SearchSourcesFilter.queried =>
          state?.queried == true && state?.loading != true,
        SearchSourcesFilter.problems =>
          state?.error != null || _isDeferred(item.source.id),
      };
    }).toList();
    final visibleSelectable = ordered
        .map((item) => item.source.id)
        .where(_canSelect)
        .toSet();
    final selectedVisibleCount = visibleSelectable
        .where(_selected.contains)
        .length;
    final bool? selectAllValue = selectedVisibleCount == 0
        ? false
        : selectedVisibleCount == visibleSelectable.length
        ? true
        : null;
    return ListTileTheme(
      data: ListTileTheme.of(
        context,
      ).copyWith(horizontalTitleGap: 8, minLeadingWidth: 32),
      child: CheckboxTheme(
        data: CheckboxTheme.of(context).copyWith(
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
        ),
        child: SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .85,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 12, 0),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '搜索来源',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => SourceManagementPage.show(
                          context,
                          closeSheet: true,
                          openRestricted: true,
                        ),
                        child: const Text('管理来源'),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    '勾选后统一搜索，已有结果会保留',
                    style: TextStyle(
                      color: context.appColors.secondary,
                      fontSize: 13,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 8,
                  ),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final filter in SearchSourcesFilter.values)
                        ChoiceChip(
                          label: Text(switch (filter) {
                            SearchSourcesFilter.all => '全部',
                            SearchSourcesFilter.unsearched => '未搜索',
                            SearchSourcesFilter.queried => '本次已查',
                            SearchSourcesFilter.problems => '失败与暂缓',
                          }),
                          selected: _filter == filter,
                          onSelected: _submitting
                              ? null
                              : (_) => setState(() => _filter = filter),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: 104,
                        child: CheckboxListTile(
                          key: const ValueKey('select-all-search-sources'),
                          value: selectAllValue,
                          tristate: true,
                          onChanged: _submitting || visibleSelectable.isEmpty
                              ? null
                              : (_) => setState(() {
                                  if (selectAllValue == true) {
                                    _selected.removeAll(visibleSelectable);
                                  } else {
                                    _selected.addAll(visibleSelectable);
                                  }
                                }),
                          controlAffinity: ListTileControlAffinity.leading,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                          ),
                          visualDensity: VisualDensity.compact,
                          dense: true,
                          title: Text(
                            '全选',
                            style: TextStyle(
                              fontSize: 14,
                              color: context.appColors.text,
                            ),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _submitting || _selected.isEmpty
                            ? null
                            : () => setState(_selected.clear),
                        child: const Text('清空选择'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: ordered.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(switch (_filter) {
                            SearchSourcesFilter.problems => '没有失败或暂缓的来源',
                            SearchSourcesFilter.queried => '暂无已查来源',
                            SearchSourcesFilter.unsearched => '暂无未搜索来源',
                            SearchSourcesFilter.all => '暂无可搜索的来源',
                          }),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: ordered.length,
                          itemBuilder: (_, index) {
                            final item = ordered[index];
                            return _sourceTile(
                              item.source,
                              displayName: item.name,
                              pinned: item.pinned,
                            );
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: OutlinedButton.icon(
                    onPressed: _selected.isNotEmpty && !_submitting
                        ? _submit
                        : null,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: context.appColors.text,
                    ),
                    icon: const Icon(Icons.search),
                    label: Text(
                      _selected.isEmpty
                          ? '请选择来源'
                          : '搜索所选来源（${_selected.length}）',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sourceTile(
    VodSource source, {
    required String displayName,
    required bool pinned,
  }) {
    final state = widget.states[source.id];
    final active = source.id == widget.activeSourceId;
    final loading = state?.loading == true;
    final failed = state?.error != null;
    final deferred = _isDeferred(source.id);
    final queried = state?.queried == true;
    final completed =
        queried && state?.pending == false && !failed && !deferred;
    final hasResults = state?.items.isNotEmpty == true;
    final String status;
    final String? action;
    if (state?.queued == true) {
      status = '排队中';
      action = null;
    } else if (loading) {
      status = '查询中';
      action = null;
    } else if (failed) {
      status = '搜索失败';
      action = null;
    } else if (deferred) {
      status = '已暂缓自动搜索\n本次未自动查询，可手动尝试';
      action = null;
    } else if (queried) {
      final count = state!.items.length;
      status = !hasResults
          ? '已查 · 未找到结果'
          : state.limitedSearch
          ? formatSourceCount(state)
          : '已查 · 找到 ${state.total ?? '$count${state.hasMore ? '+' : ''}'} 条';
      action = hasResults ? '查看结果' : null;
    } else {
      status = '未搜索';
      action = null;
    }
    final color = failed
        ? context.appColors.error
        : context.appColors.secondary;
    final selected = _selected.contains(source.id);
    final selectable = _canSelect(source.id) && !_submitting;
    final VoidCallback? onView = action == null || _submitting
        ? null
        : () => widget.onViewResults(source.id);
    final inlineAction =
        MediaQuery.sizeOf(context).width >= 360 &&
        MediaQuery.textScalerOf(context).scale(14) <= 18;
    final retry = failed && !loading ? widget.onRetry : null;
    final actionButton = retry != null
        ? TextButton(
            key: ValueKey('retry-search-source-${source.id}'),
            onPressed: () => retry(source.id),
            child: const Text('重试'),
          )
        : onView == null
        ? null
        : TextButton(
            key: ValueKey('view-search-source-${source.id}'),
            onPressed: onView,
            child: Text(action!),
          );
    return ListTile(
      key: ValueKey('search-source-${source.id}'),
      selected: selected,
      selectedColor: context.appColors.text,
      selectedTileColor: context.appColors.accent.withValues(alpha: .12),
      leading: Checkbox(
        key: ValueKey('select-search-source-${source.id}'),
        semanticLabel: displayName,
        value: active || completed || selected,
        onChanged: selectable ? (_) => _toggle(source.id) : null,
      ),
      title: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: [
          SourceNameText(
            source: source,
            style: TextStyle(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            ),
          ),
          if (pinned)
            const Icon(Icons.push_pin, size: 16, semanticLabel: '已置顶'),
          if (active)
            Text(
              '当前查看',
              style: TextStyle(
                fontSize: 12,
                color: context.appColors.accentForeground,
              ),
            ),
        ],
      ),
      // Move actions below the status on narrow screens or with large text.
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (loading)
            const SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          Text(status, style: TextStyle(fontSize: 13, color: color)),
          if (failed && widget.onRetry != null)
            Text(state!.error!, style: TextStyle(fontSize: 12, color: color)),
          if (!inlineAction && actionButton != null) actionButton,
        ],
      ),
      trailing: inlineAction ? actionButton : null,
      onTap: selectable ? () => _toggle(source.id) : null,
    );
  }
}

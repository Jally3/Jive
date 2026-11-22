import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/vod_source/vod_source_customization_provider.dart';
import '../../data/vod_source/vod_source_presentation.dart';
import '../../data/vod_source/vod_source_registry.dart';
import '../../domain/vod_source_customization.dart';
import '../../app/theme.dart';
import '../settings/source_management_page.dart';
import '../../domain/vod_source.dart';
import '../../shared/source_personalization.dart';
import './detail_source_controller.dart';
import './detail_source_order.dart';

class DetailMoreSourcesSheet extends ConsumerStatefulWidget {
  const DetailMoreSourcesSheet({
    super.key,
    this.sources,
    required this.controller,
    required this.onSourceTap,
    required this.onDetectAll,
    this.hint,
  });

  final List<VodSource>? sources;
  final DetailSourceController controller;
  final ValueChanged<String> onSourceTap;
  final VoidCallback onDetectAll;
  final String? hint;

  @override
  ConsumerState<DetailMoreSourcesSheet> createState() =>
      _DetailMoreSourcesSheetState();
}

class _DetailMoreSourcesSheetState
    extends ConsumerState<DetailMoreSourcesSheet> {
  final _scrollController = ScrollController();
  final _pointers = <int>{};
  Timer? _orderTimer;
  bool _scrolling = false;
  bool _restoringAnchor = false;
  List<String> _baseIds = const [];
  List<String>? _displayIds;
  List<String> _appliedTail = const [];
  double _rowExtent = 88;
  late String _lastActiveId;
  int _orderRevision = 0;

  @override
  void initState() {
    super.initState();
    _listen(widget.controller);
  }

  void _listen(DetailSourceController controller) {
    _lastActiveId = controller.activeSourceId;
    controller.unavailableSourceIds.addListener(_requestOrder);
    controller.switchTarget.addListener(_requestOrder);
    controller.addListener(_onControllerChanged);
  }

  void _unlisten(DetailSourceController controller) {
    controller.unavailableSourceIds.removeListener(_requestOrder);
    controller.switchTarget.removeListener(_requestOrder);
    controller.removeListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant DetailMoreSourcesSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _unlisten(oldWidget.controller);
      _orderTimer?.cancel();
      _orderRevision++;
      _restoringAnchor = false;
      _displayIds = null;
      _listen(widget.controller);
    }
  }

  void _onControllerChanged() {
    if (_lastActiveId == widget.controller.activeSourceId) return;
    _lastActiveId = widget.controller.activeSourceId;
    _requestOrder();
  }

  List<String> _desiredIds() => orderDetailSourceIds(
    _baseIds,
    activeId: widget.controller.activeSourceId,
    unavailableIds: widget.controller.unavailableSourceIds.value,
  );

  bool get _busy =>
      _pointers.isNotEmpty ||
      _scrolling ||
      _restoringAnchor ||
      widget.controller.switching;

  void _requestOrder() {
    _orderTimer?.cancel();
    _orderTimer = null;
    if (!mounted ||
        _busy ||
        _displayIds == null ||
        listEquals(_displayIds, _desiredIds())) {
      return;
    }
    _orderTimer = Timer(const Duration(milliseconds: 200), _applyOrder);
  }

  void _releasePointer(PointerEvent event) {
    _pointers.remove(event.pointer);
    _requestOrder();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || _restoringAnchor) return false;
    if (notification is ScrollStartNotification) {
      _scrolling = true;
      _requestOrder();
    } else if (notification is ScrollEndNotification) {
      _scrolling = false;
      _requestOrder();
    }
    return false;
  }

  void _applyOrder() {
    _orderTimer = null;
    if (!mounted || _busy) return;
    final next = _desiredIds();
    final previous = _displayIds!;
    if (listEquals(previous, next)) return;
    final newTail = widget.controller.unavailableSourceIds.value;
    var offset = _scrollController.hasClients ? _scrollController.offset : 0.0;
    if (_scrollController.hasClients && offset > .1) {
      final viewport = _scrollController.position.viewportDimension;
      final first = (offset / _rowExtent).floor();
      final end = math.min(
        previous.length,
        ((offset + viewport) / _rowExtent).ceil(),
      );
      // Anchor a visible normal row, rather than keeping a newly empty row
      // on screen by following it to the tail.
      for (var i = first; i < end; i++) {
        final id = previous[i];
        if (_appliedTail.contains(id) ||
            newTail.contains(id) ||
            !next.contains(id)) {
          continue;
        }
        final relativeY = i * _rowExtent - offset;
        offset = next.indexOf(id) * _rowExtent - relativeY;
        break;
      }
    }
    _restoringAnchor = true;
    final revision = ++_orderRevision;
    final sameLength = previous.length == next.length;
    // The regular move has fixed row height and unchanged scroll extents.
    // Adjust before layout so the first reordered frame already keeps its anchor.
    if (sameLength && _scrollController.hasClients) {
      final position = _scrollController.position;
      final target = offset
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((target - position.pixels).abs() > .1) {
        _scrollController.jumpTo(target);
      }
    }
    setState(() {
      _displayIds = next;
      _appliedTail = [...newTail];
    });
    if (sameLength) {
      _restoringAnchor = false;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _orderRevision) return;
      if (_scrollController.hasClients) {
        final position = _scrollController.position;
        final target = offset
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble();
        if ((target - position.pixels).abs() > .1) {
          _scrollController.jumpTo(target);
        }
      }
      _restoringAnchor = false;
      if (!listEquals(_displayIds, _desiredIds())) _requestOrder();
    });
  }

  @override
  void dispose() {
    _orderTimer?.cancel();
    _unlisten(widget.controller);
    _scrollController.dispose();
    widget.controller.stopDetection();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final supplied = widget.sources;
    if (supplied == null) ref.watch(vodSourceRegistryProvider);
    final settings =
        ref.watch(vodSourceCustomizationsProvider).value ??
        VodSourceCustomizations();
    final presented = presentVodSources(
      supplied ?? controller.switchSources,
      settings,
    );
    final byId = {for (final item in presented) item.source.id: item};
    final baseIds = presented.map((item) => item.source.id).toList();
    final changed = !listEquals(_baseIds, baseIds);
    _baseIds = baseIds;
    if (_displayIds == null) {
      _displayIds = _desiredIds();
      _appliedTail = [...controller.unavailableSourceIds.value];
    } else if (changed) {
      _requestOrder();
    }
    final ordered = [
      for (final id in _displayIds!)
        if (byId[id] case final item?) item,
    ];
    final childIndexes = <Key, int>{
      for (var i = 0; i < ordered.length; i++)
        ValueKey('detail-source-${ordered[i].source.id}'): i,
    };
    final scaler = MediaQuery.textScalerOf(context);
    _rowExtent = math.max(
      88,
      (2 * scaler.scale(16) + scaler.scale(13)) * 1.4 + 24,
    );
    return Listener(
      onPointerDown: (event) {
        _pointers.add(event.pointer);
        _requestOrder();
      },
      onPointerUp: _releasePointer,
      onPointerCancel: _releasePointer,
      child: SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '影片来源',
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
                      tooltip: '关闭来源列表',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: ValueListenableBuilder(
                  valueListenable: controller.detectionProgress,
                  builder: (context, progress, _) => Wrap(
                    spacing: 16,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        progress.total == 0
                            ? (widget.hint ?? '点击来源即可切换')
                            : '已检测 ${progress.completed}/${progress.total}',
                      ),
                      ValueListenableBuilder(
                        valueListenable: controller.switchTarget,
                        builder: (context, switching, _) => TextButton.icon(
                          onPressed: progress.running
                              ? controller.stopDetection
                              : switching != null
                              ? null
                              : widget.onDetectAll,
                          icon: Icon(
                            progress.running
                                ? Icons.stop_circle_outlined
                                : Icons.search,
                            size: 18,
                          ),
                          label: Text(progress.running ? '停止检测' : '查找全部来源'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onScroll,
                  child: ListView.builder(
                    controller: _scrollController,
                    padding: EdgeInsets.zero,
                    itemExtent: _rowExtent,
                    findChildIndexCallback: (key) => childIndexes[key],
                    key: const PageStorageKey('detail-all-sources'),
                    itemCount: ordered.length,
                    itemBuilder: (context, index) {
                      final item = ordered[index];
                      final source = item.source;
                      return AnimatedBuilder(
                        key: ValueKey('detail-source-${source.id}'),
                        animation: Listenable.merge([
                          controller.sourceListenable(source.id),
                          controller.switchTarget,
                          controller.switchMessage,
                        ]),
                        builder: (context, _) {
                          final state = controller.stateFor(source.id);
                          final switching =
                              controller.switchingSourceId == source.id;
                          return ListTile(
                            selected: source.id == controller.activeSourceId,
                            selectedTileColor: context.appColors.accent
                                .withValues(alpha: .12),
                            title: Row(
                              children: [
                                Expanded(
                                  child: SourceNameText(
                                    source: source,
                                    style: const TextStyle(
                                      fontSize: 16,
                                      height: 1.4,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (item.pinned)
                                  Icon(
                                    Icons.push_pin,
                                    size: 16,
                                    color: context.appColors.accentForeground,
                                    semanticLabel: '已置顶',
                                  ),
                              ],
                            ),
                            subtitle: Text(
                              switching
                                  ? controller.switchMessage.value
                                  : _statusText(state),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.4,
                                color: state?.error != null
                                    ? context.appColors.error
                                    : context.appColors.secondary,
                              ),
                            ),
                            trailing:
                                switching ||
                                    state?.status ==
                                        DetailSourceStatus.detecting
                                ? const SizedBox.square(
                                    dimension: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : null,
                            onTap: () => widget.onSourceTap(source.id),
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _statusText(DetailSourceState? s) => switch (s?.status) {
    null || DetailSourceStatus.notDetected => '未检测',
    DetailSourceStatus.detecting => '检测中…',
    DetailSourceStatus.hasResource => '找到同片',
    DetailSourceStatus.loaded =>
      (s?.episodeCount ?? 0) > 0 ? '${s!.episodeCount} 集' : '有资源',
    DetailSourceStatus.ambiguous => s?.error ?? '匹配不明确，请尝试其他来源',
    DetailSourceStatus.missingEpisode => s?.error ?? '缺少当前集',
    DetailSourceStatus.noResult => s?.error ?? '未找到同一影片',
    DetailSourceStatus.failed => s?.error ?? '请求失败，点击重试',
  };
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/theme.dart';
import '../data/playback/skip_policy.dart';
import '../data/playback/autoplay_preferences.dart';
import 'app_anchored_menu.dart';
import 'app_toast.dart';

/// Compact, shared intro/outro settings for details and portrait player info.
class SkipSettingsBlock extends ConsumerWidget {
  const SkipSettingsBlock({
    super.key,
    required this.videoGlobalId,
    this.duration,
    this.collapsible = false,
    this.onMarkCurrentPosition,
    this.onSaved,
  });

  final String videoGlobalId;
  final Duration? duration;
  final bool collapsible;
  final Future<void> Function(bool isIntro)? onMarkCurrentPosition;
  final ValueChanged<SkipPolicyEdit>? onSaved;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy =
        ref.watch(skipPolicyProvider(videoGlobalId)).value ??
        const SkipPolicy();
    Widget picker(bool intro) => _SkipStatusButton(
      key: ValueKey(intro ? 'skip-intro-button' : 'skip-outro-button'),
      label: intro ? '片头' : '片尾',
      current: intro ? policy.introSeconds : policy.outroSeconds,
      onPressed: (anchor) => _openPicker(
        context,
        ref,
        anchorContext: anchor,
        isIntro: intro,
        current: intro ? policy.introSeconds : policy.outroSeconds,
      ),
    );
    final toolbar = Material(
      key: const ValueKey('episode-settings-toolbar'),
      color: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: LayoutBuilder(
          builder: (context, constraints) {
            double requiredWidth(String label, int seconds) =>
                _skipTextWidth(context, label, 13) +
                _skipTextWidth(context, seconds <= 0 ? '关闭' : '$seconds秒', 13) +
                44;
            final cellWidth = [
              requiredWidth('片头', policy.introSeconds),
              requiredWidth('片尾', policy.outroSeconds),
              _skipTextWidth(context, '连播', 13) + 68,
            ].reduce(math.max);
            final inline = constraints.maxWidth >= cellWidth * 3 + 16;
            Widget separator() => SizedBox(
              width: 8,
              height: 20,
              child: VerticalDivider(
                width: 8,
                thickness: 1,
                color: context.appColors.divider,
              ),
            );
            final skipButtons = [
              Expanded(child: picker(true)),
              separator(),
              Expanded(child: picker(false)),
            ];
            if (inline) {
              return Row(
                children: [
                  ...skipButtons,
                  separator(),
                  const Expanded(
                    child: AutoPlayNextSwitch(compact: true, inline: true),
                  ),
                ],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: skipButtons),
                Divider(
                  height: 1,
                  indent: 8,
                  endIndent: 8,
                  color: context.appColors.divider,
                ),
                const AutoPlayNextSwitch(compact: true),
              ],
            );
          },
        ),
      ),
    );
    if (!collapsible) return toolbar;
    final intro = policy.introSeconds;
    final outro = policy.outroSeconds;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('播放偏好'),
      subtitle: Text(
        [
          intro > 0 ? '片头 $intro秒' : '片头关闭',
          outro > 0 ? '片尾 $outro秒' : '片尾关闭',
          (ref.watch(autoPlayNextProvider).value ?? true) ? '连播开启' : '连播关闭',
        ].join(' · '),
      ),
      children: [toolbar],
    );
  }

  Future<void> _openPicker(
    BuildContext context,
    WidgetRef ref, {
    required BuildContext anchorContext,
    required bool isIntro,
    required int current,
  }) async {
    SkipPolicyEdit? edit;
    final notifier = ref.read(skipPolicyProvider(videoGlobalId).notifier);
    Future<void> save(int seconds) async {
      edit = isIntro
          ? await notifier.setIntroSeconds(seconds, duration: duration)
          : await notifier.setOutroSeconds(seconds, duration: duration);
    }

    final picker = _SkipPicker(
      isIntro: isIntro,
      current: current,
      onSave: save,
      canMark: onMarkCurrentPosition != null,
    );
    if (!context.mounted) return;
    final anchor = anchorContext.findRenderObject() as RenderBox?;
    final labels = [
      '关闭',
      for (final seconds in skipDurationPresets) '$seconds 秒',
      '自定义',
      if (onMarkCurrentPosition != null) '标记当前位置',
    ];
    final contentWidth = labels
        .map((label) => _skipTextWidth(context, label, 14))
        .reduce(math.max);
    final width = math.max(
      132.0,
      math.max(anchor?.size.width ?? 0, contentWidth + 24),
    );
    var saved = await showAppAnchoredMenu<int>(
      anchorContext: anchorContext,
      width: width,
      alignment: isIntro
          ? AlignmentDirectional.centerStart
          : AlignmentDirectional.centerEnd,
      backgroundColor: context.appColors.surface,
      preferredHeight:
          math.max(44, MediaQuery.textScalerOf(context).scale(14) * 1.4 + 16) *
              (onMarkCurrentPosition == null ? 5 : 6) +
          8,
      builder: (_) => picker,
    );
    if (saved == -2 && context.mounted) {
      saved = await showDialog<int>(
        context: context,
        builder: (_) => Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: SingleChildScrollView(
              child: _SkipPicker(
                isIntro: isIntro,
                current: current,
                onSave: save,
                custom: true,
              ),
            ),
          ),
        ),
      );
    }
    if (saved == -1 && context.mounted) {
      await onMarkCurrentPosition?.call(isIntro);
    }
    if (saved != null && saved >= 0 && context.mounted && edit != null) {
      final savedEdit = edit!;
      if (onSaved != null) {
        onSaved!(savedEdit);
      } else {
        showSkipSettingUndo(context, savedEdit, () => notifier.undo(savedEdit));
      }
    }
  }
}

double _skipTextWidth(BuildContext context, String text, double fontSize) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  try {
    return painter.width;
  } finally {
    painter.dispose();
  }
}

class _SkipStatusButton extends StatelessWidget {
  const _SkipStatusButton({
    super.key,
    required this.label,
    required this.current,
    required this.onPressed,
  });

  final String label;
  final int current;
  final ValueChanged<BuildContext> onPressed;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (anchorContext) => TextButton(
      onPressed: () => onPressed(anchorContext),
      style: TextButton.styleFrom(
        foregroundColor: anchorContext.appColors.text,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        minimumSize: const Size(0, 44),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: const RoundedRectangleBorder(),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
      child: Row(
        children: [
          Text(label),
          const SizedBox(width: 8),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Flexible(
                  child: Text(
                    current <= 0 ? '关闭' : '$current秒',
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      color: current <= 0
                          ? anchorContext.appColors.secondary
                          : anchorContext.appColors.accentForeground,
                      fontWeight: current <= 0
                          ? FontWeight.w400
                          : FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: anchorContext.appColors.secondary,
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _SkipPicker extends StatefulWidget {
  const _SkipPicker({
    required this.isIntro,
    required this.current,
    required this.onSave,
    this.canMark = false,
    this.custom = false,
  });

  final bool isIntro;
  final int current;
  final Future<void> Function(int seconds) onSave;
  final bool canMark;
  final bool custom;

  @override
  State<_SkipPicker> createState() => _SkipPickerState();
}

class _SkipPickerState extends State<_SkipPicker> {
  bool saving = false;
  late final TextEditingController editor = TextEditingController(
    text: widget.current > 0 && !isSkipPreset(widget.current)
        ? '${widget.current}'
        : '',
  );
  String? error;

  @override
  void dispose() {
    editor.dispose();
    super.dispose();
  }

  Future<void> _save(int seconds) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await widget.onSave(seconds);
      if (mounted) Navigator.pop(context, seconds);
    } catch (failure) {
      if (mounted) {
        setState(() {
          saving = false;
          error = failure is ArgumentError ? '${failure.message}' : '保存失败，请重试';
        });
      }
    }
  }

  void _saveCustom() {
    final seconds = int.tryParse(editor.text.trim());
    if (seconds == null ||
        seconds < skipDurationMin ||
        seconds > skipDurationMax) {
      setState(() => error = '请输入 $skipDurationMin–$skipDurationMax 秒');
      return;
    }
    _save(seconds);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: widget.custom
        ? const EdgeInsets.all(16)
        : const EdgeInsets.symmetric(vertical: 4),
    child: widget.custom ? _customEditor() : _presets(),
  );

  Widget _presets() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (widget.canMark)
        Semantics(
          label: widget.isIntro ? '当前位置作为片头结束' : '当前位置作为片尾开始',
          button: true,
          excludeSemantics: true,
          child: _option(
            label: '标记当前位置',
            onPressed: () => Navigator.pop(context, -1),
          ),
        ),
      if (error != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(error!, style: TextStyle(color: context.appColors.error)),
        ),
      if (saving) const LinearProgressIndicator(),
      for (final seconds in [0, ...skipDurationPresets])
        _option(
          key: ValueKey('skip-${widget.isIntro ? 'intro' : 'outro'}-$seconds'),
          label: seconds == 0 ? '关闭' : '$seconds 秒',
          selected: widget.current == seconds,
          onPressed: () => _save(seconds),
        ),
      _option(
        key: ValueKey('skip-${widget.isIntro ? 'intro' : 'outro'}-custom'),
        label: '自定义',
        selected: widget.current > 0 && !isSkipPreset(widget.current),
        onPressed: () => Navigator.pop(context, -2),
      ),
    ],
  );

  Widget _option({
    Key? key,
    required String label,
    required VoidCallback onPressed,
    bool selected = false,
  }) => Semantics(
    selected: selected,
    child: TextButton(
      key: key,
      onPressed: saving ? null : onPressed,
      style: TextButton.styleFrom(
        backgroundColor: selected
            ? context.appColors.accent.withValues(alpha: .12)
            : null,
        foregroundColor: selected
            ? context.appColors.accentForeground
            : context.appColors.text,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        minimumSize: const Size(0, 44),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: const RoundedRectangleBorder(),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                height: 1.4,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _customEditor() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        '自定义${widget.isIntro ? '片头' : '片尾'}时长',
        style: const TextStyle(
          fontSize: 18,
          height: 1.25,
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: editor,
        autofocus: true,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          hintText: '$skipDurationMin–$skipDurationMax',
          suffixText: '秒',
          errorText: error,
        ),
        onSubmitted: (_) => _saveCustom(),
      ),
      const SizedBox(height: 16),
      Row(
        children: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          const Spacer(),
          FilledButton(
            onPressed: saving ? null : _saveCustom,
            child: saving
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('保存'),
          ),
        ],
      ),
    ],
  );
}

/// The global preference is shared by player menus and More Settings.
class AutoPlayNextSwitch extends ConsumerStatefulWidget {
  const AutoPlayNextSwitch({
    super.key,
    this.compact = false,
    this.inline = false,
  });
  final bool compact;
  final bool inline;

  @override
  ConsumerState<AutoPlayNextSwitch> createState() => _AutoPlayNextSwitchState();
}

class _AutoPlayNextSwitchState extends ConsumerState<AutoPlayNextSwitch> {
  bool saving = false;

  Future<void> _setEnabled(bool enabled) async {
    setState(() => saving = true);
    try {
      await ref.read(autoPlayNextProvider.notifier).setEnabled(enabled);
    } catch (_) {
      if (mounted) showAppToast(context, '保存失败，请重试');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preference = ref.watch(autoPlayNextProvider);
    final enabled = preference.value ?? true;
    final ValueChanged<bool>? onChanged = saving || preference.isLoading
        ? null
        : _setEnabled;
    if (widget.compact) {
      return Semantics(
        key: const ValueKey('auto-play-next-switch'),
        container: true,
        label: '自动播放下一集',
        toggled: enabled,
        enabled: onChanged != null,
        excludeSemantics: true,
        onTap: onChanged == null ? null : () => onChanged(!enabled),
        child: InkWell(
          onTap: onChanged == null ? null : () => onChanged(!enabled),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.inline ? '连播' : '自动播放下一集',
                      style: TextStyle(
                        fontSize: 13,
                        color: context.appColors.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 44,
                    child: Transform.scale(
                      scale: .8,
                      alignment: Alignment.centerRight,
                      child: CupertinoSwitch(
                        value: enabled,
                        activeTrackColor: context.appColors.accent,
                        onChanged: onChanged,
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
    return SwitchListTile(
      key: const ValueKey('auto-play-next-switch'),
      title: const Text('自动播放下一集'),
      value: enabled,
      onChanged: onChanged,
    );
  }
}

final _settingUndoEntries = Expando<OverlayEntry>();

/// A separate action surface: ordinary download toasts cannot replace this.
void showSkipSettingUndo(
  BuildContext context,
  SkipPolicyEdit edit,
  Future<bool> Function() undo, {
  Duration duration = const Duration(seconds: 8),
}) {
  final overlay = Overlay.of(context);
  _settingUndoEntries[overlay]?.remove();
  late final OverlayEntry entry;
  void dismiss() {
    if (_settingUndoEntries[overlay] != entry) return;
    _settingUndoEntries[overlay] = null;
    entry.remove();
  }

  entry = OverlayEntry(
    builder: (_) => _SettingUndoNotice(
      edit: edit,
      undo: undo,
      duration: duration,
      onDismiss: dismiss,
    ),
  );
  _settingUndoEntries[overlay] = entry;
  overlay.insert(entry);
}

class _SettingUndoNotice extends StatefulWidget {
  const _SettingUndoNotice({
    required this.edit,
    required this.undo,
    required this.duration,
    required this.onDismiss,
  });
  final SkipPolicyEdit edit;
  final Future<bool> Function() undo;
  final Duration duration;
  final VoidCallback onDismiss;
  @override
  State<_SettingUndoNotice> createState() => _SettingUndoNoticeState();
}

class _SettingUndoNoticeState extends State<_SettingUndoNotice> {
  Timer? timer;
  bool busy = false;
  String? error;
  @override
  void initState() {
    super.initState();
    timer = Timer(widget.duration, widget.onDismiss);
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final part = widget.edit.isIntro ? '片头' : '片尾';
    return Positioned(
      left: 16,
      right: 16,
      bottom: 24,
      child: SafeArea(
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          color: context.appColors.elevated,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(error ?? '$part已设为 ${widget.edit.seconds} 秒'),
                ),
                TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                  onPressed: busy
                      ? null
                      : () async {
                          setState(() => busy = true);
                          try {
                            final restored = await widget.undo();
                            if (context.mounted) {
                              if (!restored) {
                                showAppToast(context, '设置已更新，撤销已失效');
                              }
                              widget.onDismiss();
                            }
                          } catch (_) {
                            if (mounted) {
                              setState(() {
                                busy = false;
                                error = '撤销失败，请重试';
                              });
                            }
                          }
                        },
                  child: Text(error == null ? '撤销' : '重试'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

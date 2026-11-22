import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/vod_source/local_vod_sources.dart';
import '../../data/vod_source/vod_source_config.dart';
import '../../shared/app_toast.dart';

Future<XFile?> _pickJsonFile() => openFile(
  acceptedTypeGroups: const [
    XTypeGroup(
      label: 'JSON',
      extensions: ['json'],
      mimeTypes: ['application/json'],
      uniformTypeIdentifiers: ['public.json'],
    ),
  ],
);

class LocalSourceImportButton extends ConsumerStatefulWidget {
  const LocalSourceImportButton({super.key, this.pickFile = _pickJsonFile});
  final Future<XFile?> Function() pickFile;

  @override
  ConsumerState<LocalSourceImportButton> createState() =>
      _LocalSourceImportButtonState();
}

class _LocalSourceImportButtonState
    extends ConsumerState<LocalSourceImportButton> {
  bool _busy = false;

  Future<void> _pick() async {
    setState(() => _busy = true);
    var fileSelected = false;
    try {
      final file = await widget.pickFile();
      if (file == null || !mounted) return;
      fileSelected = true;
      if (await file.length() > 1024 * 1024) {
        throw const FormatException('文件不能超过 1 MB');
      }
      final raw = await file.readAsString();
      if (!mounted) return;
      final defaults = await ref.read(vodSourceConfigProvider.future);
      if (!mounted) return;
      final local = await ref.read(localVodSourcesProvider.future);
      final preview = LocalImportPreview.parse(
        raw,
        defaults.map((source) => source.id).toSet(),
        local,
      );
      if (!mounted) return;
      final approved = await showDialog<Set<String>>(
        context: context,
        builder: (_) =>
            LocalSourceImportDialog(name: file.name, preview: preview),
      );
      if (approved == null || !mounted) return;
      await ref
          .read(localVodSourcesProvider.notifier)
          .importSources(raw, approved);
      if (mounted) showAppToast(context, '本地来源已保存');
    } on FormatException catch (error) {
      if (mounted) showAppToast(context, '无法导入：${error.message}');
    } catch (_) {
      if (mounted) {
        showAppToast(
          context,
          fileSelected ? '导入失败，请检查文件后重试' : '无法打开系统文件选择器，请重试',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: _busy ? null : _pick,
    icon: const Icon(Icons.file_open_outlined, size: 18),
    label: const Text('导入 JSON'),
  );
}

class LocalSourceImportDialog extends StatefulWidget {
  const LocalSourceImportDialog({
    super.key,
    required this.name,
    required this.preview,
  });
  final String name;
  final LocalImportPreview preview;

  @override
  State<LocalSourceImportDialog> createState() =>
      _LocalSourceImportDialogState();
}

class _LocalSourceImportDialogState extends State<LocalSourceImportDialog> {
  final _approved = <String>{};

  @override
  Widget build(BuildContext context) {
    final plan = widget.preview;
    final count = plan.additions.length;
    final action = [
      if (count > 0) '添加 $count 个',
      if (_approved.isNotEmpty) '更新 ${_approved.length} 个',
    ].join('并');
    return AlertDialog(
      title: const Text('导入来源预览'),
      content: SizedBox(
        width: 420,
        child: ListView(
          shrinkWrap: true,
          children: [
            Text(widget.name),
            Text(
              '新增 $count 个 · 地址冲突 ${plan.conflicts.length} 个 · 跳过 ${plan.skipped.length} 条',
            ),
            for (final conflict in plan.conflicts)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('更新 ${conflict.before.name} 的地址'),
                subtitle: Text(
                  '原：${conflict.before.baseUri}\n新：${conflict.after.baseUri}',
                ),
                value: _approved.contains(conflict.before.id),
                onChanged: (value) => setState(() {
                  if (value == true) {
                    _approved.add(conflict.before.id);
                  } else {
                    _approved.remove(conflict.before.id);
                  }
                }),
              ),
            for (final source in plan.additions)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(source.name),
                subtitle: Text(source.baseUri.toString()),
              ),
            for (final reason in plan.skipped) Text(reason),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: action.isEmpty
              ? null
              : () => Navigator.pop(context, _approved),
          child: Text(action.isEmpty ? '无待保存来源' : action),
        ),
      ],
    );
  }
}

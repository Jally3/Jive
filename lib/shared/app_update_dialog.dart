import 'dart:async';

import 'package:flutter/material.dart';

import '../app/theme.dart';
import '../data/update/app_update_service.dart';
import '../data/update/app_update_download.dart';
import '../domain/app_update_info.dart';
import 'app_toast.dart';
import 'format_utils.dart';

final _openUpdateDialogs = Expando<Future<void>>('app-update-dialog');

Future<void> showAppUpdateDialog(
  BuildContext context, {
  required AppUpdateInfo update,
  required AppUpdateGateway gateway,
  AppUpdateDownload? download,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final existing = _openUpdateDialogs[navigator];
  if (existing != null) return existing;
  final dialog = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) =>
        _AppUpdateDialog(update: update, gateway: gateway, download: download),
  );
  final pending = dialog.whenComplete(
    () => _openUpdateDialogs[navigator] = null,
  );
  _openUpdateDialogs[navigator] = pending;
  return pending;
}

class _AppUpdateDialog extends StatefulWidget {
  const _AppUpdateDialog({
    required this.update,
    required this.gateway,
    this.download,
  });
  final AppUpdateInfo update;
  final AppUpdateGateway gateway;
  final AppUpdateDownload? download;
  @override
  State<_AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<_AppUpdateDialog> {
  late final AppUpdateDownload _download;
  bool _closing = false;
  bool _openingSettings = false;
  bool _openingBrowser = false;

  @override
  void initState() {
    super.initState();
    _download = widget.download ?? AppUpdateDownload(update: widget.update);
  }

  @override
  void dispose() {
    _download.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    if (_closing) return;
    setState(() => _closing = true);
    await _download.cancel();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _settings() async {
    setState(() => _openingSettings = true);
    await _download.openSettings();
    if (mounted) setState(() => _openingSettings = false);
  }

  Future<void> _browser() async {
    setState(() => _openingBrowser = true);
    final overlay = Overlay.of(context);
    final opened = await widget.gateway.openDownload(widget.update);
    if (!mounted) return;
    setState(() => _openingBrowser = false);
    if (!opened) showAppToastVia(overlay, '无法打开下载链接，请稍后重试');
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_close());
    },
    child: AnimatedBuilder(
      animation: _download,
      builder: (context, _) => AlertDialog(
        title: Text('发现新版本 ${widget.update.versionName}'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420, maxHeight: 320),
          child: SingleChildScrollView(child: _content()),
        ),
        actionsPadding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        actions: [
          SizedBox(
            width: double.infinity,
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: _laterButtonStyle(context),
                    onPressed: _closing ? null : _close,
                    child: Text(
                      _download.stage == UpdateDownloadStage.idle
                          ? '稍后'
                          : _download.busy
                          ? '取消'
                          : '关闭',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    autofocus: true,
                    onPressed: _download.busy || _closing
                        ? null
                        : () {
                            if (_download.stage == UpdateDownloadStage.ready ||
                                _download.stage ==
                                    UpdateDownloadStage.permissionRequired) {
                              unawaited(_download.install());
                            } else {
                              unawaited(_download.start());
                            }
                          },
                    child: Text(switch (_download.stage) {
                      UpdateDownloadStage.idle => '立即更新',
                      UpdateDownloadStage.resolving => '获取下载链接',
                      UpdateDownloadStage.downloading => '正在下载',
                      UpdateDownloadStage.validating => '正在校验',
                      UpdateDownloadStage.ready ||
                      UpdateDownloadStage.permissionRequired => '立即安装',
                      UpdateDownloadStage.installing => '准备安装',
                      _ => '重新下载',
                    }),
                  ),
                ),
              ],
            ),
          ),
          if (_download.stage == UpdateDownloadStage.permissionRequired)
            TextButton(
              onPressed: _openingSettings || _closing ? null : _settings,
              child: const Text('去授权'),
            ),
          if (_download.stage == UpdateDownloadStage.failed)
            TextButton(
              onPressed: _openingBrowser || _closing ? null : _browser,
              child: const Text('浏览器下载'),
            ),
        ],
      ),
    ),
  );

  Widget _content() {
    if (_download.stage == UpdateDownloadStage.idle) {
      return widget.update.releaseNotes.isEmpty
          ? const Text('新版本已经发布，是否立即更新？')
          : _ReleaseNotes(notes: widget.update.releaseNotes);
    }
    final downloading = _download.stage == UpdateDownloadStage.downloading;
    final validating = _download.stage == UpdateDownloadStage.validating;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_download.stage == UpdateDownloadStage.resolving)
          Text(widget.update.usesPgyerApi ? '正在获取下载链接…' : '请在蒲公英页面中点击下载，返回可取消'),
        if (downloading ||
            validating ||
            _download.stage == UpdateDownloadStage.installing) ...[
          LinearProgressIndicator(
            value: downloading ? _download.progress : null,
          ),
          const SizedBox(height: 16),
        ],
        if (downloading)
          Text(
            '${formatBytes(_download.receivedBytes)}'
            '${_download.totalBytes == null ? '' : ' / ${formatBytes(_download.totalBytes!)}'}'
            '${_download.progress == null ? '' : '（${(_download.progress! * 100).floor()}%）'}',
            key: const ValueKey('app-update-progress'),
          ),
        if (validating) const Text('正在校验安装包…'),
        if (_download.stage == UpdateDownloadStage.installing)
          const Text('正在准备系统安装器…'),
        if (_download.message != null)
          Text(_download.message!, key: const ValueKey('app-update-status')),
      ],
    );
  }
}

class _ReleaseNotes extends StatelessWidget {
  const _ReleaseNotes({required this.notes});

  final List<String> notes;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = 0; index < notes.length; index++)
          Padding(
            padding: EdgeInsets.only(bottom: index == notes.length - 1 ? 0 : 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${index + 1}、',
                  key: ValueKey('app-update-note-number-$index'),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    _withoutLeadingListMarker(notes[index]),
                    key: ValueKey('app-update-note-content-$index'),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

String _withoutLeadingListMarker(String note) {
  return note
      .replaceFirst(RegExp(r'^\s*[\u2022·▪◦]\s*'), '')
      .replaceFirst(RegExp(r'^\s*\d+\s*(?:[、．]|\.\s+)\s*'), '')
      .trim();
}

ButtonStyle _laterButtonStyle(BuildContext context) =>
    OutlinedButton.styleFrom(
      minimumSize: const Size.fromHeight(48),
      foregroundColor: context.appColors.text,
      backgroundColor: context.appColors.elevated,
      side: BorderSide(color: context.appColors.tertiary),
      textStyle: const TextStyle(fontWeight: FontWeight.w600),
    ).copyWith(
      side: WidgetStateBorderSide.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? BorderSide(color: context.appColors.text, width: 2)
            : BorderSide(color: context.appColors.tertiary),
      ),
    );

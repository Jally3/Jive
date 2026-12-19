import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../app/theme.dart';
import '../../data/download/ios_download.dart';
import '../../data/download/android_download.dart';
import '../../data/cache/cache_controller.dart';
import '../../data/cache/cache_ttl_policy.dart';
import '../../data/download/download_network_policy.dart';
import '../../data/download/download_screen_awake_preferences.dart';
import '../../data/playback/prefetch_policy.dart';
import '../../data/playback/trace/playback_trace_config.dart';
import '../../data/theme_mode_preferences.dart';
import '../../data/update/app_update_service.dart';
import '../../shared/app_update_dialog.dart';
import '../../shared/app_toast.dart';
import '../../shared/skip_settings.dart';
import '../cache/cache_management_page.dart';
import 'playback_trace/playback_trace_viewer_page.dart';
import 'playback_compatibility_tile.dart';

final appVersionProvider = FutureProvider<String>((ref) async {
  final info = await PackageInfo.fromPlatform();
  return '${info.version} (${info.buildNumber})';
});

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final precision = value >= 100 || unit == 0 ? 0 : 1;
  return '${value.toStringAsFixed(precision)} ${units[unit]}';
}

String _ttlLabel(CacheTtlOption option) => switch (option) {
  CacheTtlOption.never => '不自动清理',
  CacheTtlOption.onExit => '退出播放时清理',
  CacheTtlOption.hours1 => '1 小时后',
  CacheTtlOption.hours5 => '5 小时后',
  CacheTtlOption.days1 => '1 天后',
  CacheTtlOption.days3 => '3 天后',
  CacheTtlOption.days7 => '7 天后',
};

String _themeModeLabel(ThemeMode mode) => switch (mode) {
  ThemeMode.system => '跟随系统',
  ThemeMode.light => '日间模式',
  ThemeMode.dark => '夜间模式',
};

Future<void> _selectThemeMode(
  BuildContext context,
  WidgetRef ref,
  ThemeMode current,
) async {
  final selected = await showModalBottomSheet<ThemeMode>(
    context: context,
    constraints: BoxConstraints(maxWidth: 600),
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final mode in ThemeMode.values)
            ListTile(
              leading: Icon(switch (mode) {
                ThemeMode.system => Icons.brightness_auto_outlined,
                ThemeMode.light => Icons.light_mode_outlined,
                ThemeMode.dark => Icons.dark_mode_outlined,
              }),
              title: Text(_themeModeLabel(mode)),
              selected: mode == current,
              selectedTileColor: context.appColors.accent.withValues(
                alpha: .12,
              ),
              onTap: () => Navigator.pop(sheetContext, mode),
            ),
        ],
      ),
    ),
  );
  if (selected != null) {
    await ref.read(themeModeProvider.notifier).setMode(selected);
  }
}

Future<void> _selectTtl(
  BuildContext context,
  WidgetRef ref,
  CacheTtlOption current,
) async {
  final selected = await showModalBottomSheet<CacheTtlOption>(
    context: context,
    // 宽屏（电视/平板横屏）下收敛宽度居中。
    constraints: BoxConstraints(maxWidth: 600),
    builder: (sheetContext) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final option in CacheTtlOption.values)
              ListTile(
                title: Text(_ttlLabel(option)),
                selected: option == current,
                selectedTileColor: context.appColors.accent.withValues(
                  alpha: .12,
                ),
                onTap: () => Navigator.pop(sheetContext, option),
              ),
          ],
        ),
      ),
    ),
  );
  if (selected != null) {
    await ref.read(cacheTtlProvider.notifier).setOption(selected);
  }
}

Future<bool> _confirmCellularDownloads(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('允许蜂窝网络下载？'),
        content: Text('下载视频可能消耗较多移动数据。开启后，其他正在等待 Wi-Fi 的任务也会继续。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('允许'),
          ),
        ],
      ),
    ) ??
    false;

class MoreSettingsPage extends ConsumerStatefulWidget {
  const MoreSettingsPage({super.key});

  @override
  ConsumerState<MoreSettingsPage> createState() => _MoreSettingsPageState();
}

class _MoreSettingsPageState extends ConsumerState<MoreSettingsPage> {
  bool _checkingUpdates = false;
  bool _updateDialogOpen = false;
  bool get _supportsAppUpdates =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> _checkForUpdate() async {
    if (_checkingUpdates || _updateDialogOpen || !_supportsAppUpdates) return;
    setState(() => _checkingUpdates = true);
    final gateway = ref.read(appUpdateGatewayProvider);
    try {
      final update = await gateway.checkForUpdate(reportErrors: true);
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      if (update == null) {
        showAppToast(context, '暂无可用更新');
      } else {
        setState(() {
          _checkingUpdates = false;
          _updateDialogOpen = true;
        });
        await showAppUpdateDialog(context, update: update, gateway: gateway);
      }
    } catch (_) {
      if (mounted && ModalRoute.of(context)?.isCurrent != false) {
        showAppToast(context, '检查更新失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _checkingUpdates = false;
          _updateDialogOpen = false;
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(cacheControllerProvider.notifier).refresh();
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('更多设置')),
    body: ListView(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        const PlaybackCompatibilityTile(),
        _SettingsSection(
          title: '外观',
          children: [
            Consumer(
              builder: (context, ref, _) {
                final mode = ref.watch(themeModeProvider);
                return ListTile(
                  leading: Icon(Icons.palette_outlined),
                  title: Text('主题模式'),
                  subtitle: Text(
                    _themeModeLabel(mode),
                    style: TextStyle(fontSize: 13),
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: context.appColors.tertiary,
                  ),
                  onTap: () => _selectThemeMode(context, ref, mode),
                );
              },
            ),
          ],
        ),
        SizedBox(height: 16),
        _SettingsSection(
          title: '播放',
          children: [
            const AutoPlayNextSwitch(),
            Divider(height: 1, color: context.appColors.divider),
            Consumer(
              builder: (context, ref, _) {
                final mode = ref.watch(prefetchModeProvider).value;
                final enabled = mode != PrefetchMode.off;
                return SwitchListTile(
                  secondary: Icon(Icons.speed_outlined),
                  title: Text('预加载'),
                  subtitle: Text(
                    enabled
                        ? '播放时提前缓存后续内容（Wi-Fi ${prefetchAheadWifi.inMinutes} 分钟 / 蜂窝 ${prefetchAheadCellular.inMinutes} 分钟）'
                        : '已关闭，播放时只缓存当前观看的分片',
                    style: TextStyle(fontSize: 13),
                  ),
                  value: enabled,
                  onChanged: (value) => ref
                      .read(prefetchModeProvider.notifier)
                      .setMode(value ? PrefetchMode.auto : PrefetchMode.off),
                );
              },
            ),
          ],
        ),
        SizedBox(height: 16),
        _SettingsSection(
          title: '下载',
          children: [
            Consumer(
              builder: (context, ref, _) {
                final preference = ref.watch(downloadKeepScreenAwakeProvider);
                return SwitchListTile(
                  secondary: Icon(Icons.light_mode_outlined),
                  title: Text('下载时保持屏幕常亮'),
                  subtitle: Text(
                    AndroidDownload.supported
                        ? '仅在下载管理页生效。系统允许时，锁屏或切后台可继续下载'
                        : IosDownload.enabled
                        ? '仅在下载管理页生效。锁屏后系统可继续传输已提交的分片，蜂窝网络下载需保持前台'
                        : '仅下载管理页在前台且有任务进行时生效；锁屏或切后台仍会暂停下载',
                    style: TextStyle(fontSize: 13),
                  ),
                  value: preference.value ?? false,
                  onChanged: preference.isLoading
                      ? null
                      : (value) => ref
                            .read(downloadKeepScreenAwakeProvider.notifier)
                            .setEnabled(value),
                );
              },
            ),
            Divider(height: 1, color: context.appColors.divider),
            Consumer(
              builder: (context, ref, _) {
                final preference = ref.watch(allowCellularDownloadsProvider);
                final allowed = preference.value ?? false;
                return SwitchListTile(
                  secondary: Icon(Icons.cell_tower_outlined),
                  title: Text('允许蜂窝网络下载'),
                  subtitle: Text(
                    allowed ? '已允许使用移动数据，可能产生流量费用' : '仅在 Wi-Fi 或有线网络下下载',
                    style: TextStyle(fontSize: 13),
                  ),
                  value: allowed,
                  onChanged: preference.isLoading
                      ? null
                      : (value) async {
                          if (value &&
                              !await _confirmCellularDownloads(context)) {
                            return;
                          }
                          await ref
                              .read(allowCellularDownloadsProvider.notifier)
                              .setAllowed(value);
                        },
                );
              },
            ),
          ],
        ),
        SizedBox(height: 16),
        _SettingsSection(
          title: '存储',
          children: [
            Consumer(
              builder: (context, ref, _) {
                final option =
                    ref.watch(cacheTtlProvider).value ?? CacheTtlOption.onExit;
                return ListTile(
                  leading: Icon(Icons.auto_delete_outlined),
                  title: Text('自动清理缓存'),
                  subtitle: Text(
                    _ttlLabel(option),
                    style: TextStyle(fontSize: 13),
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: context.appColors.tertiary,
                  ),
                  onTap: () => _selectTtl(context, ref, option),
                );
              },
            ),
            Divider(height: 1, color: context.appColors.divider),
            Consumer(
              builder: (context, ref, _) {
                final stats = ref.watch(cacheControllerProvider);
                final subtitle = stats.when(
                  data: (value) {
                    final playback = value.playback;
                    return '已用 ${_formatBytes(playback.usedBytes)} / 配额 ${_formatBytes(playback.quotaBytes)} · ${playback.entryCount} 个剧集';
                  },
                  loading: () => '正在统计播放缓存…',
                  error: (_, _) => '播放缓存统计加载失败',
                );
                return ListTile(
                  leading: Icon(Icons.cleaning_services_outlined),
                  title: Text('播放缓存'),
                  subtitle: Text(subtitle, style: TextStyle(fontSize: 13)),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: context.appColors.tertiary,
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => CacheManagementPage()),
                  ),
                );
              },
            ),
          ],
        ),
        if (PlaybackTraceConfig.enabled) ...[
          SizedBox(height: 16),
          _SettingsSection(
            title: '开发诊断',
            children: [
              ListTile(
                leading: Icon(Icons.analytics_outlined),
                title: Text('播放耗时分析'),
                subtitle: Text(
                  '导入 JIVE_PLAYBACK_TRACE 日志查看启动阶段耗时',
                  style: TextStyle(fontSize: 13),
                ),
                trailing: Icon(
                  Icons.chevron_right,
                  color: context.appColors.tertiary,
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => PlaybackTraceViewerPage()),
                ),
              ),
            ],
          ),
        ],
        SizedBox(height: 16),
        _SettingsSection(
          title: '关于',
          children: [
            Consumer(
              builder: (context, ref, _) {
                final version = ref.watch(appVersionProvider);
                return ListTile(
                  leading: Icon(Icons.info_outline),
                  title: Text('版本号'),
                  subtitle: Text(
                    _checkingUpdates
                        ? '正在检查更新…'
                        : version.when(
                            data: (value) => value,
                            loading: () => '获取中…',
                            error: (_, _) => '暂不可用',
                          ),
                    style: TextStyle(fontSize: 13),
                  ),
                  trailing: !_supportsAppUpdates
                      ? null
                      : _checkingUpdates
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          Icons.chevron_right,
                          color: context.appColors.tertiary,
                        ),
                  onTap:
                      _supportsAppUpdates &&
                          !_checkingUpdates &&
                          !_updateDialogOpen
                      ? _checkForUpdate
                      : null,
                );
              },
            ),
          ],
        ),
      ],
    ),
  );
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(
          title,
          style: TextStyle(color: context.appColors.secondary, fontSize: 13),
        ),
      ),
      Card(
        color: context.appColors.surface,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(children: children),
      ),
    ],
  );
}

import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../domain/vod_settings.dart';
import '../../domain/vod_source.dart';
import '../network/diagnostic_http_client.dart';

class VodSourceConfig {
  static const _remoteTimeout = Duration(seconds: 10);
  static const _remoteCacheKey = 'vod_source_config_remote_cache';
  // Earlier versions cached these retired catalog entries. Skip them during
  // startup even if the background refresh cannot reach the server.
  static Set<String> get _retiredCatalogIds => VodSettings.current.retiredIds;

  VodSourceConfig({SharedPreferences? preferences})
    : _preferences = preferences;

  final SharedPreferences? _preferences;

  Future<SharedPreferences> get _prefs async =>
      _preferences ?? await SharedPreferences.getInstance();

  /// 仅接纳合法的 HTTPS 目录项。本地导入只接纳启用项；官方目录保留默认关闭项。
  /// `syncnext_plugin` 还要求 HTTPS 的 `pluginConfigUri`。
  static bool isLoadable(VodSource source, {bool catalog = false}) {
    if (source.id.isEmpty ||
        (!catalog && !source.enabled) ||
        !source.isHttps ||
        source.baseUri.host.isEmpty) {
      return false;
    }
    if (source.adapterType != 'syncnext_plugin') return true;
    final plugin = source.pluginConfigUri;
    return plugin != null && plugin.scheme == 'https' && plugin.host.isNotEmpty;
  }

  /// 缓存命中立即启动，后台更新缓存供下次启动使用；本次会话保持
  /// 来源快照稳定，避免替换 Adapter 时中断正在进行的播放/搜索请求。
  /// 没有有效缓存时才等待远端，失败返回空列表供启动页重试。
  Future<List<VodSource>> load({http.Client? client}) async {
    final cached = await _loadCachedRemote();
    if (cached != null) {
      unawaited(_loadRemote(client));
      return cached;
    }
    return await _loadRemote(client) ?? const [];
  }

  Future<List<VodSource>?> _loadRemote(http.Client? injected) async {
    final catalogUrl = VodSettings.current.catalogUrl;
    if (catalogUrl.isEmpty) return null;
    final client = injected ?? createDiagnosticClient('sourceConfig');
    try {
      final response = await client
          .get(Uri.parse(catalogUrl))
          .timeout(_remoteTimeout);
      if (response.statusCode != 200) return null;
      final raw = utf8.decode(response.bodyBytes);
      final sources = _parse(raw);
      // 远端配置为空视为异常，保留并回退到上次成功缓存。
      if (sources.isEmpty) return null;
      await _cacheRemote(raw);
      return sources;
    } catch (_) {
      return null;
    } finally {
      if (injected == null) client.close();
    }
  }

  Future<void> _cacheRemote(String raw) async {
    try {
      await (await _prefs).setString(_remoteCacheKey, raw);
    } catch (_) {
      // 缓存失败不影响本次已成功获取的远端配置。
    }
  }

  Future<List<VodSource>?> _loadCachedRemote() async {
    try {
      final raw = (await _prefs).getString(_remoteCacheKey);
      if (raw == null) return null;
      final sources = _parse(raw);
      return sources.isEmpty ? null : sources;
    } catch (_) {
      return null;
    }
  }

  List<VodSource> _parse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return [];
      final list = decoded['sources'];
      if (list is! List) return [];
      final sources = <VodSource>[];
      for (final item in list.whereType<Map<String, dynamic>>()) {
        try {
          final source = VodSource.fromJson(item);
          if (!_retiredCatalogIds.contains(source.id) &&
              isLoadable(source, catalog: true)) {
            sources.add(source);
          }
        } catch (_) {
          // 单条格式损坏不影响同一份配置中的有效来源。
        }
      }
      return sources..sort((a, b) {
        final cmp = a.priority.compareTo(b.priority);
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });
    } catch (_) {
      return [];
    }
  }
}

final vodSourceConfigProvider = FutureProvider<List<VodSource>>((ref) async {
  final client = createDiagnosticClient('sourceConfig');
  ref.onDispose(client.close);
  return VodSourceConfig().load(client: client);
});

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/vod_source.dart';

enum SourceAccessGroup { mainland, restricted, partial, other }

/// Profiles based on the evening mainland direct-connect retest on 2026-11-22.
/// Manual diagnostics record evidence without changing opt-in state.
enum _Profile {
  mainland(SourceAccessGroup.mainland, ''),
  intermittent(SourceAccessGroup.mainland, '直连偶有超时'),
  pluginIntermittent(SourceAccessGroup.mainland, '插件加载偶有超时'),
  categoryPlayback(SourceAccessGroup.mainland, '分类和搜索可用，首页列表本轮超时'),
  restricted(SourceAccessGroup.restricted, '本轮直连目录和搜索未通过'),
  restrictedWithoutSearch(
    SourceAccessGroup.restricted,
    '本轮直连未通过，搜索未验证可用',
    search: false,
  ),
  denied(SourceAccessGroup.restricted, '直连接口返回 403'),
  incompleteCatalog(SourceAccessGroup.restricted, '直连未取得完整目录，搜索请求超时'),
  browseIntermittent(
    SourceAccessGroup.partial,
    '可浏览、可播放，直连有波动，搜索未通过',
    search: false,
  ),
  searchDenied(SourceAccessGroup.partial, '可浏览、可播放，搜索返回 403', search: false),
  certificate(SourceAccessGroup.partial, '可浏览和搜索，播放证书已过期', playback: false),
  catalogOnly(
    SourceAccessGroup.partial,
    '可浏览，关键词搜索禁用，样本媒体域名未解析',
    search: false,
    playback: false,
  ),
  pluginCatalog(
    SourceAccessGroup.partial,
    '分类和搜索可用，抽测未找到站内播放线路',
    playback: false,
  ),
  pluginMediaTimeout(
    SourceAccessGroup.partial,
    '分类和搜索可用，样本媒体请求超时',
    playback: false,
  ),
  other(SourceAccessGroup.other, '');

  const _Profile(
    this.group,
    this.note, {
    this.search = true,
    this.playback = true,
  });
  final SourceAccessGroup group;
  final String note;
  final bool search;
  final bool playback;
}

_Profile _catalogProfile(String id) => switch (id) {
  'subo' || 'jinying' || 'bdzy' || 'modu' => _Profile.intermittent,
  'iqiyi' ||
  'hhzy' ||
  'zy360' ||
  'uku' ||
  'ffzy' ||
  'hongniu' ||
  'bayz' ||
  'age' => _Profile.mainland,
  'ddys' => _Profile.pluginIntermittent,
  'dbku' => _Profile.categoryPlayback,
  'dytt' ||
  'ruyi' ||
  'bfzy' ||
  'ikun' ||
  'lzi' ||
  'suoni' ||
  'moduzy' ||
  'thanju' => _Profile.restricted,
  'yhzy' || 'kuaiche' => _Profile.restrictedWithoutSearch,
  'czzy' || 'olevod' => _Profile.denied,
  'zuida' => _Profile.incompleteCatalog,
  'guangsu' || 'tianya' || 'sdzy' => _Profile.browseIntermittent,
  'jszy' || 'wujin' => _Profile.searchDenied,
  'maoyan' => _Profile.certificate,
  'maotai' => _Profile.catalogOnly,
  'libvio' => _Profile.pluginCatalog,
  'youknow' => _Profile.pluginMediaTimeout,
  _ => _Profile.other,
};

extension VodSourceAccess on VodSource {
  _Profile get _profile => isLocalImport ? _Profile.other : _catalogProfile(id);

  SourceAccessGroup get accessGroup => _profile.group;
  String get accessNote => _profile.note;
  bool get supportsAutomaticPlayback => _profile.playback;

  VodSource effectiveAccess(bool? userEnabled) {
    final defaultOn =
        accessGroup == SourceAccessGroup.mainland ||
        accessGroup == SourceAccessGroup.other;
    final active = userEnabled ?? (enabled && defaultOn);
    final searchable = search && _profile.search;
    if (active == enabled && searchable == search) return this;
    return withAccess(enabled: active, search: searchable);
  }
}

final sourceAccessOverridesProvider =
    AsyncNotifierProvider<SourceAccessOverrides, Map<String, bool>>(
      SourceAccessOverrides.new,
    );

class SourceAccessOverrides extends AsyncNotifier<Map<String, bool>> {
  static const _key = 'vod_source_enabled_overrides_v1';
  Future<void> _pending = Future.value();

  @override
  Future<Map<String, bool>> build() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return Map.unmodifiable({
          for (final entry in decoded.entries)
            if (entry.value is bool) entry.key: entry.value as bool,
        });
      }
    } on FormatException {
      // Invalid local preferences restore catalog defaults.
    }
    return const {};
  }

  Future<void> setEnabled(String id, bool enabled) {
    final write = _pending.then((_) async {
      final current = await future;
      if (current[id] == enabled) return;
      final updated = {...current, id: enabled};
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString(_key, jsonEncode(updated))) {
        throw StateError('来源开关保存失败，请重试');
      }
      if (ref.mounted) state = AsyncData(Map.unmodifiable(updated));
    });
    _pending = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }
}

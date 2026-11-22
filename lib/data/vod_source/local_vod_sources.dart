import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/vod_source.dart';
import 'vod_source_config.dart';

typedef LocalConflict = ({VodSource before, VodSource after});

class LocalImportPreview {
  final additions = <VodSource>[];
  final conflicts = <LocalConflict>[];
  final skipped = <String>[];

  LocalImportPreview.parse(
    String raw,
    Set<String> defaults,
    List<VodSource> local,
  ) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map || decoded['sources'] is! List) {
      throw const FormatException('需要包含 sources 数组的 JSON 文件');
    }
    final entries = decoded['sources'] as List;
    if (entries.isEmpty) throw const FormatException('来源列表为空');
    final byId = {for (final source in local) source.id: source};
    final seen = <String>{};
    final duplicates = <String>{};
    for (final entry in entries.whereType<Map>()) {
      final id = entry['id'];
      if (id is String && !seen.add(id)) duplicates.add(id);
    }
    for (final (index, entry) in entries.indexed) {
      final id = entry is Map ? entry['id'] : null;
      if (entry is! Map<String, dynamic> ||
          id is! String ||
          id.trim().isEmpty ||
          id != id.trim()) {
        skipped.add('第 ${index + 1} 条：来源 ID 无效');
        continue;
      }
      if (defaults.contains(id) || duplicates.contains(id)) {
        skipped.add('$id：${defaults.contains(id) ? '默认来源不可覆盖' : '文件内 ID 重复'}');
        continue;
      }
      try {
        final source = VodSource.fromJson(entry);
        if (!VodSourceConfig.isLoadable(source)) {
          skipped.add('$id：来源未启用或 HTTPS 地址无效');
          continue;
        }
        if (!const {
          'mac_cms_v10',
          'age_v2',
          'olevod_v1',
        }.contains(source.adapterType)) {
          skipped.add('$id：本地导入不支持此适配器（包括脚本插件）');
          continue;
        }
        final existing = byId[id];
        if (existing == null) {
          additions.add(source);
        } else if (existing.adapterType != source.adapterType) {
          skipped.add('$id：适配器不同，请为新来源使用独立 ID');
        } else if (existing.baseUri == source.baseUri) {
          skipped.add('$id：已存在');
        } else {
          conflicts.add((
            before: existing,
            after: VodSource.fromJson({
              ...existing.toJson(),
              'baseUri': source.baseUri.toString(),
            }),
          ));
        }
      } on FormatException {
        skipped.add('$id：地址格式有误');
      }
    }
  }

  List<VodSource> apply(List<VodSource> current, Set<String> approved) {
    final updates = {
      for (final conflict in conflicts)
        if (approved.contains(conflict.before.id))
          conflict.before.id: conflict.after,
    };
    return [
      for (final source in current) updates[source.id] ?? source,
      ...additions,
    ];
  }
}

final localVodSourcesProvider =
    AsyncNotifierProvider<LocalVodSources, List<VodSource>>(
      LocalVodSources.new,
    );

class LocalVodSources extends AsyncNotifier<List<VodSource>> {
  static const _key = 'local_vod_sources_v1';
  Future<void> _pending = Future.value();
  @override
  Future<List<VodSource>> build() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return [];
    try {
      return LocalImportPreview.parse(raw, {}, []).additions;
    } on FormatException {
      return [];
    }
  }

  Future<void> importSources(String raw, Set<String> approved) => _enqueue(
    () async {
      final defaults = await ref.read(vodSourceConfigProvider.future);
      final current = await future;
      final preview = LocalImportPreview.parse(
        raw,
        defaults.map((source) => source.id).toSet(),
        current,
      );
      if (preview.additions.isEmpty &&
          !preview.conflicts.any((item) => approved.contains(item.before.id))) {
        return;
      }
      await _save(preview.apply(current, approved));
    },
  );

  Future<void> remove(String id) => _enqueue(() async {
    await _save((await future).where((source) => source.id != id).toList());
  });

  Future<void> _enqueue(Future<void> Function() operation) {
    final result = _pending.then((_) => operation());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> _save(List<VodSource> next) async {
    final prefs = await SharedPreferences.getInstance();
    final ok = next.isEmpty
        ? await prefs.remove(_key)
        : await prefs.setString(_key, jsonEncode({'sources': next}));
    if (!ok) throw StateError('本地来源保存失败');
    state = AsyncData(next);
  }
}

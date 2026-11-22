import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../domain/vod_source.dart';
import './vod_source_registry.dart';

const _selectedSourceKey = 'selected_vod_source_id';

class SelectedVodSourceNotifier extends Notifier<AsyncValue<VodSource>> {
  int _generation = 0;
  SharedPreferences? _prefs;
  String? _currentId;

  @override
  AsyncValue<VodSource> build() {
    final generation = ++_generation;
    final registryState = ref.watch(vodSourceRegistryProvider);
    if (registryState.hasError) {
      return AsyncValue.error(registryState.error!, registryState.stackTrace!);
    }
    final registry = registryState.value;
    if (registry == null) return const AsyncValue.loading();

    if (_prefs != null || _currentId != null) return _resolve(registry);
    _init(registry, generation);
    return const AsyncValue.loading();
  }

  Future<void> _init(VodSourceRegistry registry, int generation) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted || generation != _generation) return;
      _prefs = prefs;
      _currentId = prefs.getString(_selectedSourceKey);
      state = _resolve(registry);
    } catch (error, stack) {
      if (ref.mounted && generation == _generation) {
        state = AsyncValue.error(error, stack);
      }
    }
  }

  AsyncValue<VodSource> _resolve(VodSourceRegistry registry) {
    final id = _currentId;
    final previous = id == null ? null : registry.findById(id);
    final next = previous?.enabled == true ? previous : registry.defaultSource;
    _currentId = next?.id;
    if (id != null &&
        next?.id != id &&
        _prefs?.getString(_selectedSourceKey) == id) {
      final prefs = _prefs!;
      // Persist a fallback so re-enabling the former source on a later launch
      // does not also silently select it. Selection remains valid in memory.
      final write = next == null
          ? prefs.remove(_selectedSourceKey)
          : prefs.setString(_selectedSourceKey, next.id);
      write.ignore();
    }
    return next == null
        ? const AsyncValue.error('没有可用的来源', StackTrace.empty)
        : AsyncData(next);
  }

  Future<void> select(VodSource source) async {
    final registry = ref.read(vodSourceRegistryProvider).value;
    final known = registry?.findById(source.id);
    if (known == null) {
      throw ArgumentError('内容源不在可用来源列表中：${source.id}');
    }
    if (!known.enabled || !known.isHttps) {
      throw ArgumentError('只能选择已启用的 HTTPS 内容源');
    }
    final generation = ++_generation;
    _currentId = known.id;
    state = AsyncValue.data(known);
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted || _currentId != known.id) return;
    _prefs = prefs;
    if (generation != _generation &&
        ref
                .read(vodSourceRegistryProvider)
                .value
                ?.findById(known.id)
                ?.enabled !=
            true) {
      return;
    }
    if (!await prefs.setString(_selectedSourceKey, known.id)) {
      throw StateError('来源选择保存失败，请重试');
    }
  }
}

final selectedVodSourceProvider =
    NotifierProvider<SelectedVodSourceNotifier, AsyncValue<VodSource>>(
      SelectedVodSourceNotifier.new,
    );

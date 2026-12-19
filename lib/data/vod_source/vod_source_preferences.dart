import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../domain/vod_source.dart';
import '../cache/single_flight.dart';
import '../network/diagnostic_http_client.dart';
import './vod_source_registry.dart';

const _selectedSourceKey = 'selected_vod_source_id';

/// Manual intent is meaningful even when the global ID stays the same.
final manualSourceSelectionProvider =
    NotifierProvider<ManualSourceSelection, int>(ManualSourceSelection.new);

class ManualSourceSelection extends Notifier<int> {
  @override
  int build() => 0;

  void _record() => state++;
}

class SelectedVodSourceNotifier extends Notifier<AsyncValue<VodSource>> {
  int _revision = 0;
  final _writes = AsyncMutex();

  @override
  AsyncValue<VodSource> build() {
    final revision = ++_revision;
    final registryState = ref.watch(vodSourceRegistryProvider);
    if (registryState.hasError) {
      return AsyncValue.error(registryState.error!, registryState.stackTrace!);
    }
    final registry = registryState.maybeWhen(
      data: (value) => value,
      orElse: () => null,
    );
    if (registry == null) return const AsyncValue.loading();
    _init(registry, revision);
    return const AsyncValue.loading();
  }

  Future<void> _init(VodSourceRegistry registry, int revision) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedId = prefs.getString(_selectedSourceKey);
      var source = savedId != null ? registry.findById(savedId) : null;
      if (source != null && !source.enabled) source = null;
      source ??= registry.defaultSource;
      if (!ref.mounted || revision != _revision) return;
      if (source != null) {
        state = AsyncValue.data(source);
      } else {
        state = const AsyncValue.error('没有可用的来源', StackTrace.empty);
      }
    } catch (error, stack) {
      if (!ref.mounted || revision != _revision) return;
      state = AsyncValue.error(error, stack);
    }
  }

  Future<void> select(VodSource source) =>
      _writes.synchronize(() => _select(source));

  Future<void> _select(VodSource source) async {
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted) return;
    final registry = ref
        .read(vodSourceRegistryProvider)
        .maybeWhen(data: (r) => r, orElse: () => null);
    final known = registry?.findById(source.id);
    if (known == null) {
      throw ArgumentError('内容源不在内置白名单中：${source.id}');
    }
    if (!known.enabled || !known.isHttps) {
      throw ArgumentError('只能选择已启用的 HTTPS 内容源');
    }
    final revision = _revision;
    try {
      if (!await prefs.setString(_selectedSourceKey, known.id)) {
        throw StateError('来源偏好保存失败');
      }
    } catch (_) {
      // Legacy SharedPreferences mutates its memory cache before the write.
      await prefs.reload();
      rethrow;
    }
    if (!ref.mounted || revision != _revision) return;
    _revision++;
    ref.read(manualSourceSelectionProvider.notifier)._record();
    state = AsyncValue.data(known);
    writeDiagnostic('JIVE_MANUAL_SOURCE', {'sourceId': known.id});
  }
}

final selectedVodSourceProvider =
    NotifierProvider<SelectedVodSourceNotifier, AsyncValue<VodSource>>(
      SelectedVodSourceNotifier.new,
    );

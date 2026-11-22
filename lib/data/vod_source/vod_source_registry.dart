import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../network/diagnostic_http_client.dart';
import '../../domain/vod_source.dart';
import './adapters/age_adapter.dart';
import './adapters/mac_cms_v10_adapter.dart';
import './adapters/olevod_adapter.dart';
import './adapters/syncnext_plugin_adapter.dart';
import './vod_source_adapter.dart';
import './vod_source_config.dart';
import 'local_vod_sources.dart';
import 'vod_source_access.dart';

Map<String, VodSourceAdapter> builtInVodSourceAdapters(http.Client client) => {
  'mac_cms_v10': MacCmsV10Adapter(client),
  AgeAdapter.adapterTypeName: AgeAdapter(client),
  OlevodAdapter.adapterTypeName: OlevodAdapter(client),
  SyncnextPluginAdapter.adapterTypeName: SyncnextPluginAdapter(client),
};

class VodSourceRegistry {
  VodSourceRegistry(
    this._sources,
    this._adapters, {
    this.importedIds = const {},
  });
  final Set<String> importedIds;

  factory VodSourceRegistry.excludingUnregistered(
    List<VodSource> sources,
    Map<String, VodSourceAdapter> adapters,
  ) => VodSourceRegistry(
    List.unmodifiable(
      sources.where((source) => adapters.containsKey(source.adapterType)),
    ),
    adapters,
  );

  final List<VodSource> _sources;
  final Map<String, VodSourceAdapter> _adapters;
  Map<String, VodSourceAdapter> get adapterTable => _adapters;

  List<VodSource> get allSources => List.unmodifiable(_sources);

  List<VodSource> get enabledSources =>
      _sources.where((s) => s.enabled).toList();

  List<VodSource> get searchableSources =>
      _sources.where((s) => s.enabled && s.search).toList();

  VodSource? findById(String id) {
    for (final source in _sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  VodSource? get defaultSource =>
      enabledSources.isNotEmpty ? enabledSources.first : null;

  VodSourceAdapter? adapterFor(VodSource source) =>
      _adapters[source.adapterType];

  VodSourceAdapter? adapterForId(String sourceId) {
    final source = findById(sourceId);
    return source == null ? null : adapterFor(source);
  }
}

final _adaptersProvider = Provider((ref) {
  final client = createDiagnosticClient('vod');
  ref.onDispose(client.close);
  return Map<String, VodSourceAdapter>.unmodifiable(
    builtInVodSourceAdapters(client),
  );
});

final vodSourceRegistryProvider = FutureProvider<VodSourceRegistry>((ref) {
  final adapters = ref.watch(_adaptersProvider);
  final remoteFuture = ref.watch(vodSourceConfigProvider.future);
  final localFuture = ref.watch(localVodSourcesProvider.future);
  final overridesFuture = ref.watch(sourceAccessOverridesProvider.future);
  final overrides = ref.read(sourceAccessOverridesProvider);
  final defaults = ref.read(vodSourceConfigProvider);
  final locals = ref.read(localVodSourcesProvider);
  VodSourceRegistry merge(
    List<VodSource> remote,
    List<VodSource> imported,
    Map<String, bool> overrides,
  ) {
    final reserved = remote.map((source) => source.id).toSet();
    final appended = imported.where((source) => !reserved.contains(source.id));
    final catalog = [
      for (final source in remote)
        if (adapters.containsKey(source.adapterType))
          source.effectiveAccess(overrides[source.id]),
      for (final source in appended)
        source
            .withAccess(
              enabled: source.enabled,
              search: source.search,
              localImport: true,
            )
            .effectiveAccess(overrides[source.id]),
    ];
    return VodSourceRegistry(
      [
        ...catalog.where((s) => s.accessGroup == SourceAccessGroup.mainland),
        ...catalog.where((s) => s.accessGroup != SourceAccessGroup.mainland),
      ],
      adapters,
      importedIds: appended.map((source) => source.id).toSet(),
    );
  }

  if (!defaults.isLoading &&
      !locals.isLoading &&
      defaults is AsyncData<List<VodSource>> &&
      locals is AsyncData<List<VodSource>> &&
      overrides is AsyncData<Map<String, bool>> &&
      !overrides.isLoading) {
    return merge(defaults.value, locals.value, overrides.value);
  }
  return (
    remoteFuture,
    localFuture,
    overridesFuture,
  ).wait.then((data) => merge(data.$1, data.$2, data.$3));
});

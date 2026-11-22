import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/vod_source/vod_source_access.dart';
import 'package:jive/data/vod_source/vod_source_config.dart';
import 'package:jive/data/vod_source/vod_source_preferences.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

VodSource source(String id, {bool enabled = true}) => VodSource(
  id: id,
  name: id,
  adapterType: 'mac_cms_v10',
  baseUri: Uri.https('example.org', '/vod'),
  enabled: enabled,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('groups all 36 published sources using the mainland direct retest', () {
    const expected = {
      SourceAccessGroup.mainland: [
        'subo',
        'iqiyi',
        'hhzy',
        'zy360',
        'jinying',
        'uku',
        'ffzy',
        'hongniu',
        'bdzy',
        'bayz',
        'modu',
        'age',
        'ddys',
        'dbku',
      ],
      SourceAccessGroup.partial: [
        'guangsu',
        'jszy',
        'tianya',
        'sdzy',
        'wujin',
        'maoyan',
        'youknow',
        'libvio',
        'maotai',
      ],
      SourceAccessGroup.restricted: [
        'dytt',
        'ruyi',
        'bfzy',
        'ikun',
        'lzi',
        'yhzy',
        'suoni',
        'zuida',
        'kuaiche',
        'moduzy',
        'olevod',
        'czzy',
        'thanju',
      ],
    };
    for (final entry in expected.entries) {
      for (final id in entry.value) {
        final item = source(id);
        expect(item.accessGroup, entry.key, reason: id);
        expect(
          item.effectiveAccess(null).enabled,
          entry.key == SourceAccessGroup.mainland,
          reason: id,
        );
      }
    }
    for (final id in ['guangsu', 'jszy', 'tianya', 'sdzy', 'wujin']) {
      final item = source(id).effectiveAccess(true);
      expect(item.search, isFalse, reason: id);
      expect(item.supportsAutomaticPlayback, isTrue, reason: id);
    }
    for (final id in ['maoyan', 'youknow', 'libvio', 'maotai']) {
      expect(source(id).supportsAutomaticPlayback, isFalse, reason: id);
    }
    expect(source('dbku').accessNote, contains('首页列表本轮超时'));
  });

  test(
    'regrouping preserves manual overrides while updating capabilities',
    () async {
      SharedPreferences.setMockInitialValues({
        'vod_source_enabled_overrides_v1':
            '{"iqiyi":false,"zuida":true,"jszy":true,"youknow":true}',
      });
      final c = ProviderContainer(
        overrides: [
          vodSourceConfigProvider.overrideWith(
            (_) async => [
              for (final id in [
                'zuida',
                'jszy',
                'youknow',
                'iqiyi',
                'hhzy',
                'ddys',
              ])
                source(id),
            ],
          ),
        ],
      );
      addTearDown(c.dispose);
      final registry = await c.read(vodSourceRegistryProvider.future);
      expect(registry.enabledSources.map((s) => s.id), [
        'hhzy',
        'ddys',
        'zuida',
        'jszy',
        'youknow',
      ]);
      expect(registry.searchableSources.map((s) => s.id), [
        'hhzy',
        'ddys',
        'zuida',
        'youknow',
      ]);
      expect(registry.findById('youknow')!.supportsAutomaticPlayback, isFalse);
    },
  );

  test(
    'catalog, enabled and searchable views honor policy and explicit overrides',
    () async {
      final remote = [
        source('dytt', enabled: false),
        source('maoyan'),
        source('sdzy'),
        source('subo'),
      ];
      ProviderContainer session() => ProviderContainer(
        overrides: [vodSourceConfigProvider.overrideWith((_) async => remote)],
      );
      final c = session();
      addTearDown(c.dispose);
      var registry = await c.read(vodSourceRegistryProvider.future);
      expect(registry.allSources, hasLength(4));
      expect(registry.enabledSources.map((s) => s.id), ['subo']);
      final changes = c.read(sourceAccessOverridesProvider.notifier);
      await Future.wait([
        changes.setEnabled('dytt', true),
        changes.setEnabled('sdzy', true),
      ]);
      registry = await c.read(vodSourceRegistryProvider.future);
      expect(registry.enabledSources.map((s) => s.id), [
        'subo',
        'dytt',
        'sdzy',
      ]);
      expect(registry.searchableSources.map((s) => s.id), ['subo', 'dytt']);
      expect(registry.findById('maoyan')!.supportsAutomaticPlayback, isFalse);
      final restart = session();
      addTearDown(restart.dispose);
      final restored = await restart.read(vodSourceRegistryProvider.future);
      expect(restored.enabledSources.map((s) => s.id), [
        'subo',
        'dytt',
        'sdzy',
      ]);
    },
  );

  test(
    'retired sources in a cached catalog cannot be selected or enabled',
    () async {
      SharedPreferences.setMockInitialValues({
        'vod_source_config_remote_cache': '''
          {"sources":[
            {"id":"subo","baseUri":"https://example.org"},
            {"id":"dbzy","baseUri":"https://example.org","priority":1},
            {"id":"kuaibo","baseUri":"https://example.org","enabled":false}
          ]}
        ''',
        'selected_vod_source_id': 'dbzy',
        'vod_source_enabled_overrides_v1': '{"dbzy":true,"kuaibo":true}',
      });
      final c = ProviderContainer();
      addTearDown(c.dispose);
      c.listen(selectedVodSourceProvider, (_, _) {});
      final registry = await c.read(vodSourceRegistryProvider.future);
      expect(registry.allSources.map((source) => source.id), ['subo']);
      expect(registry.searchableSources.map((source) => source.id), ['subo']);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(selectedVodSourceProvider).value?.id, 'subo');
    },
  );

  test(
    'old selection does not opt in, disabling current falls back, and last off is recoverable',
    () async {
      SharedPreferences.setMockInitialValues({
        'selected_vod_source_id': 'dytt',
      });
      final c = ProviderContainer(
        overrides: [
          vodSourceConfigProvider.overrideWith(
            (_) async => [source('dytt'), source('subo')],
          ),
        ],
      );
      addTearDown(c.dispose);
      c.listen(selectedVodSourceProvider, (_, _) {});
      await c.read(vodSourceRegistryProvider.future);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(selectedVodSourceProvider).value?.id, 'subo');
      final changes = c.read(sourceAccessOverridesProvider.notifier);
      await changes.setEnabled('dytt', true);
      final registry = await c.read(vodSourceRegistryProvider.future);
      await c
          .read(selectedVodSourceProvider.notifier)
          .select(registry.findById('dytt')!);
      await changes.setEnabled('dytt', false);
      expect(c.read(selectedVodSourceProvider).value?.id, 'subo');
      await changes.setEnabled('subo', false);
      expect(c.read(selectedVodSourceProvider).hasError, isTrue);
      await changes.setEnabled('dytt', true);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(selectedVodSourceProvider).value?.id, 'dytt');
    },
  );
}

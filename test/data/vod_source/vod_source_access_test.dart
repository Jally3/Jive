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

  test('groups all 36 example sources by configured access profile', () {
    const expected = {
      SourceAccessGroup.mainland: [
        'demo01',
        'demo12',
        'demo06',
        'demo07',
        'demo02',
        'demo08',
        'demo09',
        'demo10',
        'demo03',
        'demo11',
        'demo04',
        'demo05',
        'demo13',
        'demo14',
      ],
      SourceAccessGroup.partial: [
        'demo28',
        'demo31',
        'demo29',
        'demo30',
        'demo32',
        'demo33',
        'demo36',
        'demo35',
        'demo34',
      ],
      SourceAccessGroup.restricted: [
        'demo15',
        'demo16',
        'demo17',
        'demo18',
        'demo19',
        'demo23',
        'demo20',
        'demo27',
        'demo24',
        'demo21',
        'demo26',
        'demo25',
        'demo22',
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
    for (final id in ['demo28', 'demo31', 'demo29', 'demo30', 'demo32']) {
      final item = source(id).effectiveAccess(true);
      expect(item.search, isFalse, reason: id);
      expect(item.supportsAutomaticPlayback, isTrue, reason: id);
    }
    for (final id in ['demo33', 'demo36', 'demo35', 'demo34']) {
      expect(source(id).supportsAutomaticPlayback, isFalse, reason: id);
    }
    expect(source('demo14').accessNote, contains('首页列表本轮超时'));
  });

  test(
    'regrouping preserves manual overrides while updating capabilities',
    () async {
      SharedPreferences.setMockInitialValues({
        'vod_source_enabled_overrides_v1':
            '{"demo12":false,"demo27":true,"demo31":true,"demo36":true}',
      });
      final c = ProviderContainer(
        overrides: [
          vodSourceConfigProvider.overrideWith(
            (_) async => [
              for (final id in [
                'demo27',
                'demo31',
                'demo36',
                'demo12',
                'demo06',
                'demo13',
              ])
                source(id),
            ],
          ),
        ],
      );
      addTearDown(c.dispose);
      final registry = await c.read(vodSourceRegistryProvider.future);
      expect(registry.enabledSources.map((s) => s.id), [
        'demo06',
        'demo13',
        'demo27',
        'demo31',
        'demo36',
      ]);
      expect(registry.searchableSources.map((s) => s.id), [
        'demo06',
        'demo13',
        'demo27',
        'demo36',
      ]);
      expect(registry.findById('demo36')!.supportsAutomaticPlayback, isFalse);
    },
  );

  test(
    'catalog, enabled and searchable views honor policy and explicit overrides',
    () async {
      final remote = [
        source('demo15', enabled: false),
        source('demo33'),
        source('demo30'),
        source('demo01'),
      ];
      ProviderContainer session() => ProviderContainer(
        overrides: [vodSourceConfigProvider.overrideWith((_) async => remote)],
      );
      final c = session();
      addTearDown(c.dispose);
      var registry = await c.read(vodSourceRegistryProvider.future);
      expect(registry.allSources, hasLength(4));
      expect(registry.enabledSources.map((s) => s.id), ['demo01']);
      final changes = c.read(sourceAccessOverridesProvider.notifier);
      await Future.wait([
        changes.setEnabled('demo15', true),
        changes.setEnabled('demo30', true),
      ]);
      registry = await c.read(vodSourceRegistryProvider.future);
      expect(registry.enabledSources.map((s) => s.id), [
        'demo01',
        'demo15',
        'demo30',
      ]);
      expect(registry.searchableSources.map((s) => s.id), ['demo01', 'demo15']);
      expect(registry.findById('demo33')!.supportsAutomaticPlayback, isFalse);
      final restart = session();
      addTearDown(restart.dispose);
      final restored = await restart.read(vodSourceRegistryProvider.future);
      expect(restored.enabledSources.map((s) => s.id), [
        'demo01',
        'demo15',
        'demo30',
      ]);
    },
  );

  test(
    'retired sources in a cached catalog cannot be selected or enabled',
    () async {
      SharedPreferences.setMockInitialValues({
        'vod_source_config_remote_cache': '''
          {"sources":[
            {"id":"demo01","baseUri":"https://example.org"},
            {"id":"retired1","baseUri":"https://example.org","priority":1},
            {"id":"retired2","baseUri":"https://example.org","enabled":false}
          ]}
        ''',
        'selected_vod_source_id': 'retired1',
        'vod_source_enabled_overrides_v1': '{"retired1":true,"retired2":true}',
      });
      final c = ProviderContainer();
      addTearDown(c.dispose);
      c.listen(selectedVodSourceProvider, (_, _) {});
      final registry = await c.read(vodSourceRegistryProvider.future);
      expect(registry.allSources.map((source) => source.id), ['demo01']);
      expect(registry.searchableSources.map((source) => source.id), ['demo01']);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(selectedVodSourceProvider).value?.id, 'demo01');
    },
  );

  test(
    'old selection does not opt in, disabling current falls back, and last off is recoverable',
    () async {
      SharedPreferences.setMockInitialValues({
        'selected_vod_source_id': 'demo15',
      });
      final c = ProviderContainer(
        overrides: [
          vodSourceConfigProvider.overrideWith(
            (_) async => [source('demo15'), source('demo01')],
          ),
        ],
      );
      addTearDown(c.dispose);
      c.listen(selectedVodSourceProvider, (_, _) {});
      await c.read(vodSourceRegistryProvider.future);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(selectedVodSourceProvider).value?.id, 'demo01');
      final changes = c.read(sourceAccessOverridesProvider.notifier);
      await changes.setEnabled('demo15', true);
      final registry = await c.read(vodSourceRegistryProvider.future);
      await c
          .read(selectedVodSourceProvider.notifier)
          .select(registry.findById('demo15')!);
      await changes.setEnabled('demo15', false);
      expect(c.read(selectedVodSourceProvider).value?.id, 'demo01');
      await changes.setEnabled('demo01', false);
      expect(c.read(selectedVodSourceProvider).hasError, isTrue);
      await changes.setEnabled('demo15', true);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(selectedVodSourceProvider).value?.id, 'demo15');
    },
  );
}

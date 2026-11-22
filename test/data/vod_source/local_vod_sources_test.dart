import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/vod_source/local_vod_sources.dart';
import 'package:jive/data/vod_source/vod_source_config.dart';
import 'package:jive/data/vod_source/vod_source_preferences.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

VodSource source(String id, String host) =>
    VodSource.fromJson({'id': id, 'baseUri': 'https://$host'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('default IDs are protected; only checked local conflicts change', () {
    final old = source('local', 'old.test');
    final updated = source('local', 'new.test');
    final addition = source('extra', 'extra.test');
    final raw = jsonEncode({
      'sources': [
        source('default', 'wrong.test'),
        updated,
        addition,
        {'id': 'bad', 'baseUri': 'http://bad.test'},
      ],
    });
    final plan = LocalImportPreview.parse(raw, {'default'}, [old]);
    expect(plan.skipped, hasLength(2));
    expect(plan.additions.single.id, 'extra');
    expect(plan.conflicts.single.before.baseUri, old.baseUri);
    expect(plan.apply([old], {}).first.baseUri, old.baseUri);
    final saved = plan.apply([old], {'local'});
    expect(saved.first.baseUri, updated.baseUri);
    final repeat = LocalImportPreview.parse(raw, {'default'}, saved);
    expect(repeat.additions, isEmpty);
    expect(repeat.conflicts, isEmpty);
  });

  test(
    'offline locals append across files; a later remote ID wins without deleting local data',
    () async {
      var defaults = <VodSource>[];
      final container = ProviderContainer(
        overrides: [
          vodSourceConfigProvider.overrideWith((_) async => defaults),
        ],
      );
      addTearDown(container.dispose);
      final store = container.read(localVodSourcesProvider.notifier);
      String file(String id, String host) => jsonEncode({
        'sources': [source(id, host)],
      });
      await Future.wait([
        store.importSources(file('one', 'old.test'), {}),
        store.importSources(file('two', 'two.test'), {}),
      ]);
      final offline = await container.read(vodSourceRegistryProvider.future);
      expect(offline.importedIds, {'one', 'two'});
      await container
          .read(selectedVodSourceProvider.notifier)
          .select(offline.findById('one')!);
      await store.importSources(file('one', 'new.test'), {});
      expect(
        container.read(selectedVodSourceProvider).value?.baseUri.host,
        'old.test',
      );
      await store.importSources(file('one', 'new.test'), {'one'});
      expect(
        container.read(selectedVodSourceProvider).value?.baseUri.host,
        'new.test',
      );
      defaults = [source('one', 'default.test')];
      container.invalidate(vodSourceConfigProvider);
      final refreshed = await container.read(vodSourceRegistryProvider.future);
      expect(refreshed.findById('one')?.baseUri.host, 'default.test');
      expect(refreshed.importedIds, {'two'});
      expect(
        (await container.read(
          localVodSourcesProvider.future,
        )).first.baseUri.host,
        'new.test',
      );
    },
  );

  test(
    'local changes survive restart, preserve selection and never refetch defaults',
    () async {
      var requests = 0;
      ProviderContainer session() => ProviderContainer(
        overrides: [
          vodSourceConfigProvider.overrideWith((_) async {
            requests++;
            return [source('default', 'default.test')];
          }),
        ],
      );
      final container = session();
      addTearDown(container.dispose);
      final registry = await container.read(vodSourceRegistryProvider.future);
      await container
          .read(selectedVodSourceProvider.notifier)
          .select(registry.defaultSource!);
      final raw = jsonEncode({
        'sources': [source('new', 'new.test')],
      });
      final local = container.read(localVodSourcesProvider.notifier);
      await local.importSources(raw, {});
      expect(
        (await container.read(
          vodSourceRegistryProvider.future,
        )).findById('new'),
        isNotNull,
      );
      expect(container.read(selectedVodSourceProvider).value?.id, 'default');
      expect(requests, 1);
      final restarted = session();
      addTearDown(restarted.dispose);
      expect(
        (await restarted.read(
          vodSourceRegistryProvider.future,
        )).findById('new'),
        isNotNull,
      );
      await restarted.read(localVodSourcesProvider.notifier).remove('new');
      expect(
        (await restarted.read(
          vodSourceRegistryProvider.future,
        )).findById('new'),
        isNull,
      );
    },
  );
}

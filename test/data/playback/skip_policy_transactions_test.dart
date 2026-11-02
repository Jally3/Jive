import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jive/data/playback/skip_policy.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('parallel updates preserve both fields and other videos', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await Future.wait(
      ['a', 'b'].map((id) => c.read(skipPolicyProvider(id).future)),
    );
    await Future.wait([
      c.read(skipPolicyProvider('a').notifier).setIntroSeconds(30),
      c.read(skipPolicyProvider('a').notifier).setOutroSeconds(60),
      c.read(skipPolicyProvider('b').notifier).setIntroSeconds(90),
    ]);
    expect(
      await SkipPolicyStore.load('a'),
      const SkipPolicy(introSeconds: 30, outroSeconds: 60),
    );
    expect(await SkipPolicyStore.load('b'), const SkipPolicy(introSeconds: 90));
  });

  test('input over the allowed range is rejected instead of clamped', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await c.read(skipPolicyProvider('a').future);
    await expectLater(
      c.read(skipPolicyProvider('a').notifier).setIntroSeconds(601),
      throwsArgumentError,
    );
    expect(await SkipPolicyStore.load('a'), const SkipPolicy());
  });
  test('failed write preserves published and subsequent read state', () async {
    final platform = FailingPreferences();
    SharedPreferencesStorePlatform.instance = platform;
    SharedPreferences.resetStatic();
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [
        skipPreferencesProvider.overrideWithValue(Future.value(prefs)),
      ],
    );
    addTearDown(c.dispose);
    await c.read(skipPolicyProvider('a').future);
    platform.fail = true;
    await expectLater(
      c.read(skipPolicyProvider('a').notifier).setIntroSeconds(30),
      throwsStateError,
    );
    expect(c.read(skipPolicyProvider('a')).value, const SkipPolicy());
    expect(
      await SkipPolicyStore.load('a', preferences: prefs),
      const SkipPolicy(),
    );
    platform.fail = false;
    await c.read(skipPolicyProvider('a').notifier).setOutroSeconds(60);
    expect(await SkipPolicyStore.load('a'), const SkipPolicy(outroSeconds: 60));
  });

  test(
    'undo merges other fields and rejects later same-field writes including ABA',
    () async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      await c.read(skipPolicyProvider('a').future);
      final n = c.read(skipPolicyProvider('a').notifier);
      final edit = await n.setIntroSeconds(30);
      await n.setOutroSeconds(60);
      expect(await n.undo(edit), isTrue);
      expect(
        await SkipPolicyStore.load('a'),
        const SkipPolicy(outroSeconds: 60),
      );
      final stale = await n.setIntroSeconds(30);
      await n.setIntroSeconds(60);
      await n.setIntroSeconds(30);
      expect(await n.undo(stale), isFalse);
    },
  );

  test(
    'duration validation rejects conflicts without changing other field',
    () async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      await c.read(skipPolicyProvider('a').future);
      final n = c.read(skipPolicyProvider('a').notifier);
      await n.setIntroSeconds(60);
      await expectLater(
        n.setOutroSeconds(60, duration: const Duration(seconds: 122)),
        throwsArgumentError,
      );
      expect(
        await SkipPolicyStore.load('a'),
        const SkipPolicy(introSeconds: 60),
      );
      await n.setOutroSeconds(59, duration: const Duration(seconds: 122));
    },
  );

  for (final isIntro in [true, false]) {
    test(
      'short episode permits disabling conflicting settings (intro=$isIntro)',
      () async {
        await SkipPolicyStore.save(
          'short',
          const SkipPolicy(introSeconds: 30, outroSeconds: 30),
        );
        final (policy, _) = await SkipPolicyStore.update(
          'short',
          isIntro,
          0,
          duration: const Duration(seconds: 20),
        );
        expect(
          policy,
          isIntro
              ? const SkipPolicy(outroSeconds: 30)
              : const SkipPolicy(introSeconds: 30),
        );
        await SkipPolicyStore.update(
          'short',
          !isIntro,
          0,
          duration: const Duration(seconds: 20),
        );
        expect(await SkipPolicyStore.load('short'), const SkipPolicy());
      },
    );
  }

  test(
    'v1 keeps legal custom values and concurrent writes enforce 200 limit',
    () async {
      SharedPreferences.setMockInitialValues({
        skipPolicyStoreKey: jsonEncode({
          'old': {'introSeconds': 92, 'outroSeconds': 45},
        }),
      });
      expect(
        await SkipPolicyStore.load('old'),
        const SkipPolicy(introSeconds: 92, outroSeconds: 45),
      );
      await Future.wait(
        List.generate(
          201,
          (i) => SkipPolicyStore.save('$i', const SkipPolicy(introSeconds: 30)),
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      final map = jsonDecode(prefs.getString(skipPolicyStoreKey)!) as Map;
      expect(map.length, 200);
      expect(map.containsKey('old'), isFalse);
      expect(map.containsKey('0'), isFalse);
      expect(map.containsKey('200'), isTrue);
    },
  );

  test(
    'undo failure can retry without losing edits to another field',
    () async {
      final platform = FailingPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [
          skipPreferencesProvider.overrideWithValue(Future.value(prefs)),
        ],
      );
      addTearDown(c.dispose);
      await c.read(skipPolicyProvider('a').future);
      final n = c.read(skipPolicyProvider('a').notifier);
      final token = await n.setIntroSeconds(30);
      await n.setOutroSeconds(60);
      platform.fail = true;
      await expectLater(n.undo(token), throwsStateError);
      expect(
        c.read(skipPolicyProvider('a')).value,
        const SkipPolicy(introSeconds: 30, outroSeconds: 60),
      );
      platform.fail = false;
      expect(await n.undo(token), isTrue);
      expect(
        await SkipPolicyStore.load('a'),
        const SkipPolicy(outroSeconds: 60),
      );
    },
  );

  test(
    'concurrent undo and another-video save preserve both within eviction limit',
    () async {
      final result = await SkipPolicyStore.update('a', true, 30);
      await Future.wait(
        List.generate(
          199,
          (i) =>
              SkipPolicyStore.save('v$i', const SkipPolicy(outroSeconds: 60)),
        ),
      );
      await Future.wait([
        SkipPolicyStore.undo(result.$2),
        SkipPolicyStore.save('new', const SkipPolicy(introSeconds: 90)),
      ]);
      expect(await SkipPolicyStore.load('a'), const SkipPolicy());
      expect(
        await SkipPolicyStore.load('new'),
        const SkipPolicy(introSeconds: 90),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(
        (jsonDecode(prefs.getString(skipPolicyStoreKey)!) as Map).length,
        200,
      );
    },
  );
}

class FailingPreferences extends InMemorySharedPreferencesStore {
  FailingPreferences() : super.empty();
  bool fail = false;
  @override
  Future<bool> setValue(String type, String key, Object value) =>
      fail ? Future.value(false) : super.setValue(type, key, value);
}

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jive/data/playback/autoplay_preferences.dart';
import 'package:jive/data/playback/skip_policy.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'skip_policy_transactions_test.dart' show FailingPreferences;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('defaults on and restores persisted choice after restart', () async {
    SharedPreferences.setMockInitialValues({});
    final c = ProviderContainer();
    addTearDown(c.dispose);
    expect(await c.read(autoPlayNextProvider.future), isTrue);
    await c.read(autoPlayNextProvider.notifier).setEnabled(false);
    expect(c.read(autoPlayNextProvider).value, isFalse);
    final restarted = ProviderContainer();
    addTearDown(restarted.dispose);
    expect(await restarted.read(autoPlayNextProvider.future), isFalse);
  });
  test(
    'failed preference write restores successful value on restart',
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
      await c.read(autoPlayNextProvider.future);
      platform.fail = true;
      await expectLater(
        c.read(autoPlayNextProvider.notifier).setEnabled(false),
        throwsStateError,
      );
      expect(c.read(autoPlayNextProvider).value, isTrue);
      final restarted = ProviderContainer();
      addTearDown(restarted.dispose);
      expect(await restarted.read(autoPlayNextProvider.future), isTrue);
    },
  );
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'skip_policy.dart';

const autoPlayNextKey = 'auto_play_next';
final autoPlayNextProvider = AsyncNotifierProvider<AutoPlayNextNotifier, bool>(
  AutoPlayNextNotifier.new,
);

class AutoPlayNextNotifier extends AsyncNotifier<bool> {
  Future<void> _tail = Future<void>.value();

  @override
  Future<bool> build() async =>
      (await ref.watch(skipPreferencesProvider)).getBool(autoPlayNextKey) ??
      true;

  Future<void> setEnabled(bool enabled) {
    final operation = _tail.then((_) async {
      await future;
      final preferences = await ref.read(skipPreferencesProvider);
      try {
        if (!await preferences.setBool(autoPlayNextKey, enabled)) {
          throw StateError('保存失败，请重试');
        }
      } catch (_) {
        await preferences.reload();
        rethrow;
      }
      if (ref.mounted) state = AsyncData(enabled);
    });
    _tail = operation.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }
}

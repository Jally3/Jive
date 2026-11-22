import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final recentPlaybackSourceProvider =
    AsyncNotifierProvider<RecentPlaybackSource, String?>(
      RecentPlaybackSource.new,
    );

/// Remembers the source of the last user-initiated online playback.
class RecentPlaybackSource extends AsyncNotifier<String?> {
  static const key = 'recent_playback_source_id';
  Future<void> _writes = Future.value();

  @override
  Future<String?> build() async {
    try {
      return (await SharedPreferences.getInstance()).getString(key);
    } catch (_) {
      return null;
    }
  }

  Future<void> remember(String sourceId) async {
    if (sourceId.isEmpty) return;
    if (!state.hasValue) await future;
    if (!ref.mounted || state.value == sourceId) return;
    state = AsyncData(sourceId);
    _writes = _writes.then((_) async {
      try {
        await (await SharedPreferences.getInstance()).setString(key, sourceId);
      } catch (_) {
        // Keep the current session's preference if local storage is unavailable.
      }
    });
    await _writes;
  }
}

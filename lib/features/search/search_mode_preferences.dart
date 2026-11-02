import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum SearchViewMode { aggregated, source }

class SearchModePreferences {
  static const key = 'search_view_mode';
  Future<SearchViewMode> load() async {
    try {
      return (await SharedPreferences.getInstance()).getString(key) == 'source'
          ? SearchViewMode.source
          : SearchViewMode.aggregated;
    } catch (_) {
      return SearchViewMode.aggregated;
    }
  }

  Future<bool> save(SearchViewMode mode) async {
    try {
      return await (await SharedPreferences.getInstance()).setString(
        key,
        mode.name,
      );
    } catch (_) {
      return false;
    }
  }
}

final searchModePreferencesProvider = Provider(
  (ref) => SearchModePreferences(),
);

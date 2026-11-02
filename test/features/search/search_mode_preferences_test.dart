import 'package:flutter_test/flutter_test.dart';
import 'package:jive/features/search/search_mode_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'default aggregate and explicit source preference survives reload',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = SearchModePreferences();
      expect(await store.load(), SearchViewMode.aggregated);
      expect(await store.save(SearchViewMode.source), true);
      expect(await SearchModePreferences().load(), SearchViewMode.source);
      expect(await store.save(SearchViewMode.aggregated), true);
      expect(await SearchModePreferences().load(), SearchViewMode.aggregated);
    },
  );
}

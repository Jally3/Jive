import 'dart:convert';

/// Loaded once at startup, before creating the application or reading history.
class VodSettings {
  static VodSettings current = VodSettings.fromJson('{}');

  VodSettings.fromJson(String raw)
    : this._(jsonDecode(raw) as Map<String, dynamic>);

  VodSettings._(Map<String, dynamic> data)
    : catalogUrl = _https(data['catalogUrl']),
      resolver = _https(data['resolver']),
      imageOrigin = _https(data['imageOrigin']),
      lineOrder = _strings(data['lineOrder']),
      legacyId = data['legacyId'] as String? ?? 'legacy',
      limitedSearchId = data['limitedSearchId'] as String?,
      retiredIds = _strings(data['retiredIds']).toSet(),
      profiles = Map<String, String>.unmodifiable(
        data['profiles'] as Map? ?? const {},
      ),
      pluginUrl = _https(data['pluginUrl']),
      previousOrigins = _strings(data['previousOrigins']).map(_https).toSet(),
      pluginOrigin = _https(data['pluginOrigin']),
      pinnedId = data['pinnedId'] as String?,
      pinnedLabel = data['pinnedLabel'] as String? ?? '';

  final String catalogUrl;
  final String resolver;
  final String imageOrigin;
  final List<String> lineOrder;
  final String legacyId;
  final String? limitedSearchId;
  final Set<String> retiredIds;
  final Map<String, String> profiles;
  final String pluginUrl;
  final Set<String> previousOrigins;
  final String pluginOrigin;
  final String? pinnedId;
  final String pinnedLabel;

  static List<String> _strings(Object? value) =>
      List<String>.unmodifiable(value as List? ?? const []);

  static String _https(Object? value) {
    if (value == null || value == '') return '';
    final url = Uri.tryParse(value as String);
    if (url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty) {
      throw const FormatException('Expected an HTTPS endpoint');
    }
    return value;
  }
}

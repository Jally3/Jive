import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../domain/home_discovery.dart';

final homeDiscoveryRepositoryProvider = Provider<HomeDiscoveryRepository>((
  ref,
) {
  final client = http.Client();
  ref.onDispose(client.close);
  return HomeDiscoveryRepository(client: client);
});

class HomeDiscoveryRepository {
  HomeDiscoveryRepository({
    required this.client,
    SharedPreferences? preferences,
    DateTime Function()? clock,
    Uri? uri,
  }) : _preferences = preferences,
       clock = clock ?? DateTime.now,
       uri = uri ?? Uri.parse('https://hey-rickytse.com/api/home/v1/discovery');
  static const cacheKey = 'home-discovery/schema-1/bundle';
  final http.Client client;
  SharedPreferences? _preferences;
  final DateTime Function() clock;
  final Uri uri;
  HomeDiscoveryBundle? _bundle;
  String? _etag;
  DateTime? _validatedAt;
  Future<void>? _reading;
  Future<HomeDiscoveryBundle?>? _flight;

  Future<void> _read() => _reading ??= () async {
    try {
      final prefs = _preferences ??= await SharedPreferences.getInstance();
      final raw = prefs.getString(cacheKey);
      if (raw == null) return;
      final value = jsonDecode(raw) as Map<String, dynamic>;
      final bundle = HomeDiscoveryBundle.fromJson(
        value['bundle'] as Map<String, dynamic>,
      );
      _bundle = bundle;
      _etag = value['etag'] as String?;
      _validatedAt = DateTime.tryParse('${value['validatedAt']}');
    } catch (_) {
      /* Corrupt or unavailable storage must not block home. */
    }
  }();

  Future<HomeDiscoveryBundle?> fetch({bool forceRefresh = false}) async {
    await _read();
    if (_bundle != null && !forceRefresh) return _bundle;
    return revalidate(ignoreFreshness: forceRefresh);
  }

  Future<HomeDiscoveryBundle?> revalidate({
    bool ignoreFreshness = false,
  }) async {
    await _read();
    if (_flight != null) return _flight;
    if (!ignoreFreshness &&
        _validatedAt != null &&
        clock().difference(_validatedAt!) < const Duration(hours: 24)) {
      return _bundle;
    }
    final work = _request();
    _flight = work;
    try {
      return await work;
    } finally {
      _flight = null;
    }
  }

  Future<HomeDiscoveryBundle?> _request() async {
    try {
      final response = await client
          .get(uri, headers: {if (_etag != null) 'If-None-Match': _etag!})
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final next = HomeDiscoveryBundle.fromJson(
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>,
        );
        _bundle = next;
        _etag = response.headers['etag'];
      } else if (response.statusCode != 304 || _bundle == null) {
        return _bundle;
      }
      _validatedAt = clock();
      await _preferences?.setString(
        cacheKey,
        jsonEncode({
          'bundle': _bundle!.raw,
          'etag': _etag,
          'validatedAt': _validatedAt!.toUtc().toIso8601String(),
        }),
      );
    } catch (_) {
      /* Keep the last atomic snapshot on HTTP/parse/storage failure. */
    }
    return _bundle;
  }
}

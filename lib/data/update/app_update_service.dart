import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../domain/app_update_info.dart';

abstract interface class AppUpdateGateway {
  Future<AppUpdateInfo?> checkForUpdate({bool reportErrors = false});

  Future<bool> openDownload(AppUpdateInfo update);
}

class AppUpdateCheckException implements Exception {
  const AppUpdateCheckException();
}

class AppUpdateService implements AppUpdateGateway {
  AppUpdateService({
    http.Client? client,
    Uri? manifestUri,
    Future<String> Function()? currentVersionName,
    Future<bool> Function(Uri uri)? openExternalUrl,
  }) : _client = client,
       _manifestUri = manifestUri ?? defaultManifestUri,
       _currentVersionName = currentVersionName ?? _readCurrentVersionName,
       _openExternalUrl = openExternalUrl ?? _launchExternalUrl;

  static final Uri defaultManifestUri = Uri.parse(
    'https://hey-rickytse.com/data/version.json',
  );
  static const requestTimeout = Duration(seconds: 8);
  static const maxManifestBytes = 32 * 1024;

  final http.Client? _client;
  final Uri _manifestUri;
  final Future<String> Function() _currentVersionName;
  final Future<bool> Function(Uri uri) _openExternalUrl;

  @override
  Future<AppUpdateInfo?> checkForUpdate({bool reportErrors = false}) async {
    if (_manifestUri.scheme != 'https' || _manifestUri.host.isEmpty) {
      if (reportErrors) throw const AppUpdateCheckException();
      return null;
    }
    final ownedClient = _client == null ? http.Client() : null;
    final client = _client ?? ownedClient!;
    try {
      final currentVersionName = await _currentVersionName();
      final response = await client.get(_manifestUri).timeout(requestTimeout);
      if (response.statusCode != 200 ||
          response.bodyBytes.isEmpty ||
          response.bodyBytes.length > maxManifestBytes) {
        throw const AppUpdateCheckException();
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final update = AppUpdateInfo.tryParse(decoded);
      if (update == null) throw const AppUpdateCheckException();
      final comparison = compareVersionNames(
        update.versionName,
        currentVersionName,
      );
      if (comparison == null) throw const AppUpdateCheckException();
      if (!update.updatePromptEnabled || comparison != 1) {
        return null;
      }
      return update;
    } catch (_) {
      if (reportErrors) throw const AppUpdateCheckException();
      return null;
    } finally {
      ownedClient?.close();
    }
  }

  @override
  Future<bool> openDownload(AppUpdateInfo update) async {
    final uri = update.downloadPageUrl ?? update.apkUrl;
    if (uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      return false;
    }
    try {
      return await _openExternalUrl(uri);
    } catch (_) {
      return false;
    }
  }

  static Future<String> _readCurrentVersionName() async {
    final info = await PackageInfo.fromPlatform();
    return info.version;
  }

  static Future<bool> _launchExternalUrl(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);
}

final appUpdateGatewayProvider = Provider<AppUpdateGateway>((ref) {
  return AppUpdateService();
});

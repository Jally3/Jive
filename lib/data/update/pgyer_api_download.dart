import 'dart:async';

import 'package:http/http.dart' as http;

import '../../domain/app_update_info.dart';
import 'pgyer_public_download.dart';

class PgyerApiDownloadException implements Exception {
  const PgyerApiDownloadException();
  String get message => '获取蒲公英下载链接失败，请检查更新配置或稍后重试';
}

/// Runs on the phone. Only this fixed endpoint receives the manifest API key.
Future<ResolvedApkDownload> resolvePgyerApiDownload({
  required http.Client client,
  required AppUpdateInfo update,
  required Duration timeout,
}) async {
  final key = update.pgyerApiKey;
  final page = update.downloadPageUrl;
  if (key == null || key.isEmpty || page == null || !isPinnedPgyerPage(page)) {
    throw const PgyerApiDownloadException();
  }
  const agent = 'Jive/Android';
  final endpoint = Uri.https('www.pgyer.com', '/apiv2/app/install', {
    '_api_key': key,
    'buildKey': page.pathSegments.last,
  });
  final request = http.Request('GET', endpoint)
    ..followRedirects = false
    ..headers['user-agent'] = agent;
  final response = await client.send(request).timeout(timeout);
  try {
    if (![301, 302, 303, 307, 308].contains(response.statusCode)) {
      throw const PgyerApiDownloadException();
    }
    final location = response.headers['location'];
    final uri = location == null ? null : Uri.tryParse(location);
    if (uri == null ||
        !isPgyerDownloadUrl(uri) ||
        uri.toString().contains(key) ||
        uri.queryParametersAll.values
            .expand((values) => values)
            .any((value) => value.contains(key))) {
      throw const PgyerApiDownloadException();
    }
    return ResolvedApkDownload.fromNative({
      'url': uri.toString(),
      'userAgent': agent,
      'referer': page.toString(),
    });
  } finally {
    await response.stream.listen(null).cancel();
  }
}

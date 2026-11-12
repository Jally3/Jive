import 'package:flutter/services.dart';

import '../../domain/app_update_info.dart';

bool isPgyerDownloadUrl(Uri uri) =>
    uri.scheme == 'https' &&
    uri.userInfo.isEmpty &&
    (!uri.hasPort || uri.port == 443) &&
    !uri.hasFragment &&
    (uri.host.endsWith('.pgyer.com') ||
        uri.host == 'pgyer-apps-cfw.appmeme.com') &&
    !uri.queryParameters.keys.any(
      (key) => RegExp(
        r'^(?:_?api_?key|user_?key|buildpassword)$',
        caseSensitive: false,
      ).hasMatch(key),
    );

/// A short-lived download context. Never persist or log the URL/cookies.
class ResolvedApkDownload {
  ResolvedApkDownload._(this.uri, this.userAgent, this.referer, this.cookie);
  final Uri uri;
  final String userAgent;
  final String? referer, cookie;

  factory ResolvedApkDownload.fromNative(Map<Object?, Object?> value) {
    final raw = value['url'];
    final uri = raw is String ? Uri.tryParse(raw) : null;
    if (uri == null || !isPgyerDownloadUrl(uri)) {
      throw const FormatException('下载地址无效');
    }
    String? header(String name) {
      final field = value[name];
      if (field == null || field == '') return null;
      if (field is! String ||
          field.length > 16384 ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(field)) {
        throw const FormatException('下载请求信息无效');
      }
      return field;
    }

    final ua = header('userAgent') ?? '';
    final referer = header('referer');
    if (referer != null && !isPinnedPgyerPage(Uri.tryParse(referer) ?? Uri())) {
      throw const FormatException('下载页面无效');
    }
    return ResolvedApkDownload._(uri, ua, referer, header('cookie'));
  }

  Map<String, String> headersFor(Uri target) {
    if (!isPgyerDownloadUrl(target)) throw const FormatException('下载跳转地址无效');
    return {
      if (userAgent.isNotEmpty) 'user-agent': userAgent,
      if (referer != null) 'referer': referer!,
      if (cookie != null && target.origin == uri.origin) 'cookie': cookie!,
    };
  }
}

abstract interface class PgyerPublicDownload {
  Future<ResolvedApkDownload?> resolve(Uri page);
  Future<void> cancel();
}

class AndroidPgyerPublicDownload implements PgyerPublicDownload {
  const AndroidPgyerPublicDownload({
    MethodChannel channel = const MethodChannel('jive/pgyer_public_download'),
  }) : _channel = channel;
  final MethodChannel _channel;
  @override
  Future<ResolvedApkDownload?> resolve(Uri page) async {
    if (!isPinnedPgyerPage(page)) throw const FormatException('蒲公英版本页面无效');
    final raw = await _channel.invokeMapMethod<Object?, Object?>('open', {
      'url': page.toString(),
    });
    return raw == null ? null : ResolvedApkDownload.fromNative(raw);
  }

  @override
  Future<void> cancel() => _channel.invokeMethod<void>('cancel');
}

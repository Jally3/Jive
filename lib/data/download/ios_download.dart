import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../domain/playback_source.dart';

/// A native job owns only transfers and staging. Only DownloadTaskManager can
/// publish a resource to the shared cache or mark an episode complete.
class IosDownload {
  IosDownload({this.channel = const MethodChannel('jive/ios_downloads')});

  // Release rollout requires the physical-device checks in the iOS PRD.
  static bool get enabled =>
      Platform.isIOS &&
      const bool.fromEnvironment(
        'JIVE_IOS_BACKGROUND_DOWNLOADS',
        defaultValue: !kReleaseMode,
      );

  final MethodChannel channel;

  Future<Map<String, String>> restore(Map<String, String> revisions) async {
    return await channel.invokeMapMethod<String, String>(
          'restore',
          revisions,
        ) ??
        {};
  }

  Future<String?> submit({
    required String taskId,
    required String revision,
    required Map<String, Uri> resources,
    required Map<String, String> headers,
  }) async {
    if (resources.isEmpty ||
        resources.values.any(
          (uri) =>
              uri.scheme != 'https' ||
              uri.host.isEmpty ||
              uri.userInfo.isNotEmpty,
        ) ||
        headers.keys.any(
          (key) => !sessionHeaderWhitelist.contains(key.toLowerCase()),
        )) {
      return null;
    }
    try {
      return await channel.invokeMethod<String>('submit', {
        'task': taskId,
        'revision': revision,
        'headers': filterSessionHeaders(headers),
        'resources': [
          for (final item in resources.entries)
            {'id': item.key, 'url': item.value.toString()},
        ],
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      if (e.code == 'unavailable' || e.code == 'storage') return null;
      rethrow;
    }
  }

  Future<IosSnapshot> poll(String token) async {
    final data = await channel.invokeMapMethod<String, dynamic>('poll', token);
    if (data == null) throw const HttpException('系统下载已中断');
    return IosSnapshot(
      bytes: data['bytes'] as int,
      done: data['done'] as bool,
      error: data['error'] as int?,
      files: [
        for (final file in data['files'] as List)
          IosFile(
            file['id'] as String,
            file['path'] as String,
            Map<String, String>.from(file['headers'] as Map),
          ),
      ],
    );
  }

  Future<void> cancel(String token) =>
      channel.invokeMethod<void>('cancel', token);

  /// Only for an interrupted restore that did not return the attempt token.
  Future<void> cancelTask(String taskId, String revision) => channel
      .invokeMethod<void>('cancelTask', {'task': taskId, 'revision': revision});

  /// Stop all unfinished requests but keep receipts for an explicit retry.
  Future<void> hold(String token) => channel.invokeMethod<void>('hold', token);
}

class IosSnapshot {
  const IosSnapshot({
    required this.bytes,
    required this.done,
    required this.files,
    this.error,
  });
  final int bytes;
  final bool done;
  final int? error;
  final List<IosFile> files;
}

/// Adapts a staged response to ResourceFetcher. This client never opens a socket.
class IosFile extends http.BaseClient {
  IosFile(this.id, String path, this.headers) : file = File(path);
  final String id;
  final File file;
  final Map<String, String> headers;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final length = await file.length();
    return http.StreamedResponse(
      file.openRead(),
      HttpStatus.ok,
      contentLength: length,
      headers: {'content-length': '$length', ...headers},
    );
  }
}

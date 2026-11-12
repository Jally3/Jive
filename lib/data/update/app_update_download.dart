import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../domain/app_update_info.dart';
import 'app_update_installer.dart';
import 'pgyer_public_download.dart';
import 'pgyer_api_download.dart';

enum UpdateDownloadStage {
  idle,
  resolving,
  downloading,
  validating,
  ready,
  installing,
  permissionRequired,
  failed,
  cancelled,
}

class UpdateDownloadException implements Exception {
  const UpdateDownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

class _Cancelled implements Exception {}

/// A single foreground update, independent of the video download queue.
class AppUpdateDownload extends ChangeNotifier {
  AppUpdateDownload({
    required this.update,
    AppUpdateInstaller installer = const AndroidAppUpdateInstaller(),
    http.Client Function()? clientFactory,
    this.timeout = const Duration(seconds: 30),
    PgyerPublicDownload? publicPage,
  }) : _installer = installer,
       _publicPage = publicPage ?? const AndroidPgyerPublicDownload(),
       _clientFactory = clientFactory ?? http.Client.new;

  static const maxApkBytes = 512 * 1024 * 1024;
  final AppUpdateInfo update;
  final AppUpdateInstaller _installer;
  final PgyerPublicDownload _publicPage;
  final http.Client Function() _clientFactory;
  final Duration timeout;
  UpdateDownloadStage stage = UpdateDownloadStage.idle;
  int receivedBytes = 0;
  int? totalBytes;
  String? apkPath;
  String? message;
  String? _verifiedHash;
  bool _disposed = false;
  http.Client? _client;
  Completer<void>? _cancellation;
  Future<void>? _job;
  int _installGeneration = 0;

  bool get busy =>
      stage == UpdateDownloadStage.resolving ||
      stage == UpdateDownloadStage.downloading ||
      stage == UpdateDownloadStage.validating ||
      stage == UpdateDownloadStage.installing;
  double? get progress => totalBytes == null || totalBytes == 0
      ? null
      : (receivedBytes / totalBytes!).clamp(0, 1).toDouble();

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start() {
    if (_disposed ||
        _job != null ||
        stage == UpdateDownloadStage.ready ||
        stage == UpdateDownloadStage.permissionRequired) {
      return _job ?? Future.value();
    }
    final cancellation = Completer<void>();
    _cancellation = cancellation;
    stage =
        update.downloadMode == AppUpdateDownloadMode.pgyerPage ||
            update.usesPgyerApi
        ? UpdateDownloadStage.resolving
        : UpdateDownloadStage.downloading;
    receivedBytes = 0;
    totalBytes = update.apkSizeBytes;
    apkPath = null;
    message = null;
    _verifiedHash = null;
    // Set the job before emitting: a listener cannot start a duplicate transfer.
    final job = _run(cancellation);
    _job = job;
    _emit();
    return job.whenComplete(() {
      if (identical(_job, job)) _job = null;
    });
  }

  Future<T> _wait<T>(Future<T> work, Completer<void> cancellation) =>
      Future.any<T>([
        work,
        cancellation.future.then<T>((_) => throw _Cancelled()),
      ]);

  void _check(Completer<void> cancellation) {
    if (_disposed || cancellation.isCompleted) throw _Cancelled();
  }

  Future<void> _run(Completer<void> cancellation) async {
    File? part;
    File? complete;
    IOSink? sink;
    StreamIterator<List<int>>? iterator;
    http.Client? client;
    var keepComplete = false;
    try {
      ResolvedApkDownload? resolved;
      if (update.usesPgyerApi) {
        client = _clientFactory();
        _client = client;
        resolved = await _wait(
          resolvePgyerApiDownload(
            client: client,
            update: update,
            timeout: timeout,
          ),
          cancellation,
        );
        _check(cancellation);
        stage = UpdateDownloadStage.downloading;
        _emit();
      } else if (update.downloadMode == AppUpdateDownloadMode.pgyerPage) {
        final page = update.downloadPageUrl;
        if (page == null || !isPinnedPgyerPage(page)) {
          throw const UpdateDownloadException('蒲公英版本页面无效');
        }
        resolved = await _wait(_publicPage.resolve(page), cancellation);
        _check(cancellation);
        if (resolved == null) throw _Cancelled();
        stage = UpdateDownloadStage.downloading;
        _emit();
      }
      if (update.apkSizeBytes != null &&
              (update.apkSizeBytes! <= 0 ||
                  update.apkSizeBytes! > maxApkBytes) ||
          update.apkSha256 != null &&
              !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(update.apkSha256!)) {
        throw const UpdateDownloadException('安装包校验信息无效');
      }
      final directory = Directory(
        await _wait(_installer.prepareDirectory(), cancellation),
      );
      _check(cancellation);
      await directory.create(recursive: true);
      // Only delete the two files owned by this controller, never unrelated files.
      part = File('${directory.path}/jive-update.part');
      complete = File('${directory.path}/jive-update.apk');
      for (final file in [part, complete]) {
        if (await file.exists()) await file.delete();
      }
      _check(cancellation);
      client ??= _clientFactory();
      _client = client;
      var uri = resolved?.uri ?? update.apkUrl;
      http.StreamedResponse? response;
      for (var redirects = 0; redirects <= 5; redirects++) {
        if (uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty) {
          throw const UpdateDownloadException('更新下载地址必须使用 HTTPS');
        }
        final request = http.Request('GET', uri)
          ..followRedirects = false
          ..headers['accept-encoding'] = 'identity';
        if (resolved != null) request.headers.addAll(resolved.headersFor(uri));
        final pending = client.send(request).timeout(timeout);
        // A cancelled client may still produce a response (e.g. a custom client).
        unawaited(
          pending.then<void>((late) {
            if (cancellation.isCompleted) {
              unawaited(late.stream.listen(null).cancel());
            }
          }, onError: (Object _, StackTrace __) {}),
        );
        response = await _wait<http.StreamedResponse>(pending, cancellation);
        _check(cancellation);
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          await response.stream.listen(null).cancel();
          final location = response.headers['location'];
          if (location == null || redirects == 5) {
            throw const UpdateDownloadException('下载地址重定向异常');
          }
          uri = uri.resolve(location);
          response = null;
          continue;
        }
        break;
      }
      if (response == null ||
          response.statusCode != 200 ||
          response.headers.containsKey('content-range')) {
        if (response != null) await response.stream.listen(null).cancel();
        throw const UpdateDownloadException('安装包下载失败，请重试');
      }
      final length = response.contentLength;
      if (length != null &&
          (length <= 0 ||
              length > maxApkBytes ||
              update.apkSizeBytes != null && length != update.apkSizeBytes)) {
        await response.stream.listen(null).cancel();
        throw const UpdateDownloadException('安装包大小校验失败');
      }
      totalBytes = update.apkSizeBytes ?? length;
      sink = part.openWrite();
      // Observe write errors immediately, even while waiting for the next chunk.
      final writeError = Completer<void>();
      unawaited(
        sink.done.then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            if (!writeError.isCompleted) writeError.completeError(error, stack);
          },
        ),
      );
      // Future.any subscribes now so write errors are never unhandled.
      Future<T> withWrite<T>(Future<T> work) => Future.any<T>([
        work,
        writeError.future.then<T>((_) => throw StateError('写入失败')),
      ]);
      iterator = StreamIterator(response.stream.timeout(timeout));
      _emit();
      while (await _wait(withWrite(iterator.moveNext()), cancellation)) {
        _check(cancellation);
        final chunk = iterator.current;
        receivedBytes += chunk.length;
        if (receivedBytes > maxApkBytes ||
            totalBytes != null && receivedBytes > totalBytes!) {
          throw const UpdateDownloadException('安装包大小校验失败');
        }
        sink.add(chunk);
        await _wait(withWrite(sink.flush()), cancellation);
        _emit();
      }
      await _wait(withWrite(sink.close()), cancellation);
      sink = null;
      if (receivedBytes == 0 ||
          length != null && receivedBytes != length ||
          update.apkSizeBytes != null && receivedBytes != update.apkSizeBytes) {
        throw const UpdateDownloadException('安装包不完整，请重新下载');
      }
      stage = UpdateDownloadStage.validating;
      _emit();
      final digest = (await _wait(
        sha256.bind(part.openRead()).first,
        cancellation,
      )).toString();
      if (update.apkSha256 != null &&
          digest != update.apkSha256!.toLowerCase()) {
        throw const UpdateDownloadException('安装包校验失败，请重新下载');
      }
      await _wait(_installer.validate(part.path, update), cancellation);
      _check(cancellation);
      await part.rename(complete.path);
      _check(cancellation);
      _verifiedHash = digest;
      apkPath = complete.path;
      keepComplete = true;
      stage = UpdateDownloadStage.ready;
      message = '下载完成，请确认安装';
    } on _Cancelled {
      stage = UpdateDownloadStage.cancelled;
      message = '已取消，可重新获取下载链接';
    } catch (error) {
      stage = cancellation.isCompleted
          ? UpdateDownloadStage.cancelled
          : UpdateDownloadStage.failed;
      message = _errorMessage(error);
    } finally {
      client?.close();
      if (identical(_client, client)) _client = null;
      try {
        await iterator?.cancel();
      } catch (_) {}
      try {
        await sink?.close();
      } catch (_) {}
      for (final file in [part, if (!keepComplete) complete]) {
        try {
          if (file != null && await file.exists()) await file.delete();
        } catch (_) {}
      }
      _emit();
    }
  }

  Future<void> cancel() async {
    final resolving = stage == UpdateDownloadStage.resolving;
    ++_installGeneration;
    if (stage == UpdateDownloadStage.installing) {
      stage = UpdateDownloadStage.cancelled;
      // Invalidate the native worker's pending launch before closing the UI.
      try {
        await _installer.cancelInstall();
      } catch (_) {}
      _emit();
    }
    if (_cancellation?.isCompleted == false) _cancellation!.complete();
    if (resolving && !update.usesPgyerApi) {
      try {
        await _publicPage.cancel();
      } catch (_) {}
    }
    _client?.close();
    await _job;
  }

  Future<void> install() async {
    if (_disposed ||
        (stage != UpdateDownloadStage.ready &&
            stage != UpdateDownloadStage.permissionRequired) ||
        apkPath == null) {
      return;
    }
    stage = UpdateDownloadStage.installing;
    final generation = ++_installGeneration;
    message = null;
    _emit();
    try {
      final file = File(apkPath!);
      final digest = (await sha256.bind(file.openRead()).first).toString();
      if (digest != _verifiedHash) {
        throw const UpdateDownloadException('安装包已变化，请重新下载');
      }
      if (_disposed || generation != _installGeneration) return;
      final result = await _installer.install(
        file.path,
        AppUpdateInfo(
          versionName: update.versionName,
          apkUrl: update.apkUrl,
          updatePromptEnabled: update.updatePromptEnabled,
          apkSha256: digest,
          apkSizeBytes: receivedBytes,
        ),
      );
      if (_disposed || generation != _installGeneration) return;
      stage = result == UpdateInstallResult.permissionRequired
          ? UpdateDownloadStage.permissionRequired
          : UpdateDownloadStage.ready;
      message = result == UpdateInstallResult.permissionRequired
          ? '请允许 Jive 安装应用，返回后点击立即安装'
          : '已打开系统安装器，取消后可再次安装';
    } catch (error) {
      if (_disposed || generation != _installGeneration) return;
      stage = UpdateDownloadStage.failed;
      message = _errorMessage(error);
      try {
        await File(apkPath!).delete();
      } catch (_) {}
      apkPath = null;
    }
    _emit();
  }

  Future<void> openSettings() async {
    try {
      await _installer.openSettings();
    } catch (error) {
      message = _errorMessage(error);
      _emit();
    }
  }

  String _errorMessage(Object error) => switch (error) {
    PgyerApiDownloadException() => error.message,
    UpdateDownloadException() => error.message,
    PlatformException() => error.message ?? '更新操作失败，请重试',
    TimeoutException() => '下载超时，请检查网络后重试',
    FileSystemException() => '无法读写安装包，请检查可用存储空间',
    _ => '更新失败，请稍后重试',
  };

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(cancel());
    super.dispose();
  }
}

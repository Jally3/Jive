import 'dart:io';

import 'package:flutter/services.dart';

import '../../domain/app_update_info.dart';

enum UpdateInstallResult { opened, permissionRequired }

abstract interface class AppUpdateInstaller {
  Future<String> prepareDirectory();
  Future<void> validate(String path, AppUpdateInfo update);
  Future<UpdateInstallResult> install(String path, AppUpdateInfo update);
  Future<void> openSettings();
  Future<void> cancelInstall();
}

class AndroidAppUpdateInstaller implements AppUpdateInstaller {
  const AndroidAppUpdateInstaller({
    MethodChannel channel = const MethodChannel('jive/app_update'),
  }) : _channel = channel;

  final MethodChannel _channel;

  Map<String, Object?> _arguments(String path, AppUpdateInfo update) => {
    'path': path,
    'versionName': update.versionName,
    'sha256': update.apkSha256,
    'sizeBytes': update.apkSizeBytes,
  };

  @override
  Future<String> prepareDirectory() async {
    if (!Platform.isAndroid) throw StateError('当前平台不支持 APK 更新');
    final path = await _channel.invokeMethod<String>('prepareDirectory');
    if (path == null || path.isEmpty) throw StateError('无法创建更新目录');
    return path;
  }

  @override
  Future<void> validate(String path, AppUpdateInfo update) =>
      _channel.invokeMethod<void>('validate', _arguments(path, update));

  @override
  Future<UpdateInstallResult> install(String path, AppUpdateInfo update) async {
    final result = await _channel.invokeMethod<String>(
      'install',
      _arguments(path, update),
    );
    return switch (result) {
      'opened' => UpdateInstallResult.opened,
      'permissionRequired' => UpdateInstallResult.permissionRequired,
      _ => throw StateError('无法打开系统安装器'),
    };
  }

  @override
  Future<void> openSettings() => _channel.invokeMethod<void>('openSettings');

  @override
  Future<void> cancelInstall() => _channel.invokeMethod<void>('cancelInstall');
}

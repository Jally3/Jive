import 'dart:async';
import 'dart:io';

import 'package:jive/domain/vod_settings.dart';

// Tests must never use a developer's local deployment settings.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  VodSettings.current = VodSettings.fromJson(
    await File('assets/vod/example.json').readAsString(),
  );
  await testMain();
}

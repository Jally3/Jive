import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/app.dart';
import 'domain/vod_settings.dart';
import 'shared/legacy_android_tls.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const path = 'assets/vod/local.json';
  try {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    if (manifest.listAssets().contains(path)) {
      VodSettings.current = VodSettings.fromJson(
        await rootBundle.loadString(path),
      );
    }
  } catch (_) {
    debugPrint('Invalid local VOD settings. Check assets/vod/local.json.');
  }
  await installLegacyAndroidTrustedRoots();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const ProviderScope(child: JiveApp()));
}

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/app.dart';
import 'data/theme_mode_preferences.dart';
import 'domain/vod_settings.dart';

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
  final initialThemeMode = await loadThemeMode();
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(statusBarColor: Colors.transparent),
  );
  runApp(
    ProviderScope(
      overrides: [initialThemeModeProvider.overrideWithValue(initialThemeMode)],
      child: const JiveApp(),
    ),
  );
}

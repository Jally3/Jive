import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/playback/playback_compatibility.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/player/playback_compatibility_restore.dart';

class _PendingRepository extends Fake implements VideoRepository {
  final result = Completer<Video>();
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => result.future;
}

void main() {
  testWidgets(
    'restore removes only its own loader when another dialog appears',
    (tester) async {
      const channel = MethodChannel('jive/playback_compatibility');
      final saved = PlaybackCompatibilityResume(
        sourceId: 's',
        sourceVideoId: 'v',
        title: 'title',
        episodeId: '4',
        episodeName: '第04集',
        positionMs: 5000,
        savedAt: DateTime.now(),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async => call.method == 'takeResume' ? saved.encode() : null,
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final repository = _PendingRepository();
      final navigator = GlobalKey<NavigatorState>();
      final source = VodSource(
        id: 's',
        name: 'source',
        baseUri: Uri.parse('https://example.com'),
        adapterType: 'mac_cms_v10',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playbackCompatibilityServiceProvider.overrideWithValue(
              const PlaybackCompatibilityService(isAndroid: true),
            ),
            videoRepositoryProvider.overrideWithValue(repository),
            vodSourceRegistryProvider.overrideWith(
              (ref) async => VodSourceRegistry([source], {}),
            ),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            home: const PlaybackCompatibilityRestore(child: Text('home')),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump();
      }
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      unawaited(
        showDialog<void>(
          context: navigator.currentContext!,
          builder: (_) => const AlertDialog(title: Text('other dialog')),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      repository.result.complete(
        const Video(id: 'v', sourceId: 's', title: 'title'),
      );
      await tester.pumpAndSettle();
      expect(find.text('other dialog'), findsOneWidget);
      expect(
        find.byType(CircularProgressIndicator, skipOffstage: false),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

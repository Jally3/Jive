import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/playback/playback_compatibility.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('jive/playback_compatibility');
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  test('plugin episode handles never enter persisted resume fields', () {
    final saved = PlaybackCompatibilityResume(
      sourceId: 'plugin',
      sourceVideoId: 'video',
      title: 'title',
      episodeId: 'https://cdn.example/video?token=secret',
      episodeName: '第04集',
      episodeIdentity: 'plugin:episode:https://cdn.example/video?token=secret',
      lineIdentity: 'plugin:line:default',
      positionMs: 456,
      savedAt: DateTime.now(),
    );
    final raw = saved.encode();
    expect(raw, isNot(contains('cdn.example')));
    expect(raw, isNot(contains('secret')));
    final restored = PlaybackCompatibilityResume.decode(raw)!;
    expect(restored.episodeId, isEmpty);
    expect(restored.episodeIdentity, isEmpty);
    expect(restored.episodeName, '第04集');
  });

  test(
    'only targeted initialization or buffer signatures offer compatibility',
    () {
      expect(
        isPlaybackCompatibilityCandidate(
          PlatformException(
            code: 'VideoError',
            message: 'JIVE_SURFACE_COMPAT_CANDIDATE',
          ),
        ),
        isTrue,
      );
      expect(
        isPlaybackCompatibilityCandidate(
          'OMX.hisi.video.decoder.avc native_window_set_buffer_count failed',
        ),
        isTrue,
      );
      for (final error in [
        'MediaCodecVideoRenderer error',
        'HTTP 403',
        'Failed host lookup',
        'UnrecognizedInputFormatException',
        'OMX.hisi.video.decoder.avc format unsupported',
      ]) {
        expect(isPlaybackCompatibilityCandidate(error), isFalse);
      }
    },
  );

  test(
    'resume snapshot preserves identity and position without media URLs',
    () {
      final snapshot = PlaybackCompatibilityResume(
        sourceId: 'demo15',
        sourceVideoId: '84806',
        title: '玉簟秋',
        episodeId: '4',
        episodeName: '第04集',
        episodeIdentity: 'ep4',
        lineIdentity: 'line',
        positionMs: 123456,
        savedAt: DateTime.utc(2026, 10, 30),
      );
      final raw = snapshot.encode();
      final loaded = PlaybackCompatibilityResume.decode(
        raw,
        now: DateTime.utc(2026, 10, 30, 0, 5),
      );
      expect(loaded?.positionMs, 123456);
      expect(loaded?.episodeIdentity, 'ep4');
      expect(loaded?.lineIdentity, 'line');
      expect(loaded?.sourceId, 'demo15');
      expect(loaded?.sourceVideoId, '84806');
      expect(jsonDecode(raw), isNot(contains('url')));
      expect(
        PlaybackCompatibilityResume.decode(
          raw,
          now: DateTime.utc(2026, 10, 31),
        ),
        isNull,
      );
      expect(PlaybackCompatibilityResume.decode('{broken'), isNull);
      expect(PlaybackCompatibilityResume.decode('{"schema":1}'), isNull);
      expect(
        PlaybackCompatibilityResume.decode(
          raw,
          now: DateTime.utc(2026, 10, 29),
        ),
        isNull,
      );
    },
  );

  test(
    'unsupported platforms are a no-op and failed persistence never restarts',
    () async {
      final service = PlaybackCompatibilityService(
        channel: channel,
        isAndroid: true,
      );
      expect((await service.state()).supported, isFalse);
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'applyMode') {
              throw PlatformException(code: 'save_failed');
            }
            return null;
          });
      await expectLater(
        service.applyAndRestart(PlaybackCompatibilityMode.compatible),
        throwsA(isA<PlatformException>()),
      );
      expect(calls, ['applyMode']);
    },
  );

  test(
    'restart follows successful atomic preference and snapshot save',
    () async {
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'applyMode') {
              expect((call.arguments as Map)['mode'], 'compatible');
            }
            return true;
          });
      await PlaybackCompatibilityService(
        channel: channel,
      ).applyAndRestart(PlaybackCompatibilityMode.compatible);
      expect(calls, ['applyMode', 'restart']);
    },
  );
}

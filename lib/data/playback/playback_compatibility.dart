import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum PlaybackCompatibilityMode { automatic, compatible, standard }

bool isPlaybackCompatibilityCandidate(Object error) {
  final text = error is PlatformException ? error.message ?? '' : '$error';
  return text.contains('JIVE_SURFACE_COMPAT_CANDIDATE') ||
      (text.contains('OMX.hisi.video.decoder.') &&
          (text.contains('native_window_set_buffer_count failed') ||
              text.contains('Failed to allocate buffers')));
}

class PlaybackCompatibilityState {
  const PlaybackCompatibilityState({
    this.supported = false,
    this.active = false,
    this.mode = PlaybackCompatibilityMode.automatic,
  });
  final bool supported, active;
  final PlaybackCompatibilityMode mode;
}

/// Stable identities only: never persist signed playback addresses across restart.
class PlaybackCompatibilityResume {
  const PlaybackCompatibilityResume({
    required this.sourceId,
    required this.sourceVideoId,
    required this.title,
    required this.episodeId,
    required this.episodeName,
    this.episodeIdentity = '',
    this.lineIdentity = '',
    this.lineName = '',
    required this.positionMs,
    required this.savedAt,
    this.offlineOnly = false,
    this.offlineTaskId = '',
  });
  final String sourceId,
      sourceVideoId,
      title,
      episodeId,
      episodeName,
      episodeIdentity,
      lineIdentity,
      lineName,
      offlineTaskId;
  final int positionMs;
  final DateTime savedAt;
  final bool offlineOnly;

  String get stableEpisodeIdentity =>
      episodeIdentity.startsWith('plugin:episode:') ||
          episodeIdentity.contains('://')
      ? ''
      : episodeIdentity;
  String get stableEpisodeId =>
      Uri.tryParse(episodeId)?.hasScheme == true ? '' : episodeId;
  String get stableLineIdentity =>
      lineIdentity.contains('://') ? '' : lineIdentity;

  String encode() => jsonEncode({
    'schema': 1,
    'sourceId': sourceId,
    'sourceVideoId': sourceVideoId,
    'title': title,
    'episodeId': stableEpisodeId,
    'episodeName': episodeName,
    'episodeIdentity': stableEpisodeIdentity,
    'lineIdentity': stableLineIdentity,
    'lineName': lineName,
    'positionMs': positionMs.clamp(0, 1 << 53),
    'savedAt': savedAt.toUtc().toIso8601String(),
    'offlineOnly': offlineOnly,
    'offlineTaskId': offlineTaskId,
  });

  static PlaybackCompatibilityResume? decode(String raw, {DateTime? now}) {
    try {
      if (raw.length > 32768) return null;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final savedAt = DateTime.parse(j['savedAt'] as String);
      final age = (now ?? DateTime.now()).difference(savedAt);
      if (j['schema'] != 1 ||
          age.isNegative ||
          age > const Duration(minutes: 30)) {
        return null;
      }
      final sourceId = j['sourceId'] as String;
      final videoId = j['sourceVideoId'] as String;
      final episodeId = j['episodeId'] as String;
      final name = j['episodeName'] as String;
      if (sourceId.isEmpty ||
          videoId.isEmpty ||
          (episodeId.isEmpty && name.isEmpty)) {
        return null;
      }
      return PlaybackCompatibilityResume(
        sourceId: sourceId,
        sourceVideoId: videoId,
        title: j['title'] as String,
        episodeId: episodeId,
        episodeName: name,
        episodeIdentity: j['episodeIdentity'] as String? ?? '',
        lineIdentity: j['lineIdentity'] as String? ?? '',
        lineName: j['lineName'] as String? ?? '',
        positionMs: (j['positionMs'] as int).clamp(0, 1 << 53),
        savedAt: savedAt,
        offlineOnly: j['offlineOnly'] == true,
        offlineTaskId: j['offlineTaskId'] as String? ?? '',
      );
    } catch (_) {
      return null;
    }
  }
}

class PlaybackCompatibilityService {
  const PlaybackCompatibilityService({
    MethodChannel channel = const MethodChannel('jive/playback_compatibility'),
    this.isAndroid,
  }) : _channel = channel;
  final MethodChannel _channel;
  final bool? isAndroid;
  bool get _supported => isAndroid ?? (!kIsWeb && Platform.isAndroid);

  Future<PlaybackCompatibilityState> state() async {
    if (!_supported) return const PlaybackCompatibilityState();
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('state');
      return PlaybackCompatibilityState(
        supported: raw?['supported'] == true,
        active: raw?['active'] == true,
        mode:
            PlaybackCompatibilityMode.values
                .where((m) => m.name == raw?['mode'])
                .firstOrNull ??
            PlaybackCompatibilityMode.automatic,
      );
    } on MissingPluginException {
      return const PlaybackCompatibilityState();
    } on PlatformException {
      return const PlaybackCompatibilityState();
    }
  }

  Future<void> applyAndRestart(
    PlaybackCompatibilityMode mode, {
    PlaybackCompatibilityResume? resume,
  }) async {
    final saved = await _channel.invokeMethod<bool>('applyMode', {
      'mode': mode.name,
      'resume': resume?.encode(),
    });
    if (saved != true) throw StateError('兼容设置保存失败，请重试');
    await _channel.invokeMethod<void>('restart');
  }

  Future<PlaybackCompatibilityResume?> takeResume() async {
    if (!_supported) return null;
    try {
      final raw = await _channel.invokeMethod<String>('takeResume');
      return raw == null ? null : PlaybackCompatibilityResume.decode(raw);
    } on MissingPluginException {
      return null;
    }
  }
}

final playbackCompatibilityServiceProvider = Provider(
  (ref) => const PlaybackCompatibilityService(),
);
final playbackCompatibilityStateProvider = FutureProvider(
  (ref) => ref.watch(playbackCompatibilityServiceProvider).state(),
);

/// Coordinate startup overlays without changing application state during build.
class PlaybackRestoreGate {
  Completer<void>? _pending;
  Future<void> get ready => _pending?.future ?? Future.value();
  Completer<void> begin() => _pending = Completer<void>();
  void finish(Completer<void> ticket) {
    if (!ticket.isCompleted) ticket.complete();
    if (identical(ticket, _pending)) _pending = null;
  }
}

final playbackRestoreGateProvider = Provider((ref) => PlaybackRestoreGate());

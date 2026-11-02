import 'video.dart';

/// The committed playback identity when leaving a player, including source changes.
class PlayerExitResult {
  const PlayerExitResult({required this.video, required this.episode});
  final Video video;
  final Episode episode;
}

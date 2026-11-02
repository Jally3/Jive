/// Distinguishes a missing episode from uncertain matching without parsing text.
enum SourceSwitchFailureReason { missingEpisode, ambiguousEpisode }

class SourceSwitchFailure implements Exception {
  const SourceSwitchFailure(this.reason, this.message);
  final SourceSwitchFailureReason reason;
  final String message;

  @override
  String toString() => message;
}

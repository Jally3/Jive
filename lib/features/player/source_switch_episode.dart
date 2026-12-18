import '../../domain/video.dart';

enum SourceEpisodeMatchOutcome { matched, missing, ambiguous }

typedef SourceEpisodeMatch = ({
  SourceEpisodeMatchOutcome outcome,
  Episode? episode,
});

String _normalized(String name) => name
    .replaceAll(RegExp(r'\s+'), '')
    .replaceAll('（', '(')
    .replaceAll('）', ')')
    .toLowerCase();

int? _episodeNumber(String name) {
  final match = RegExp(
    r'^(?:第|ep(?:isode)?)?0*(\d+)(?:集|话|話|回)?$',
  ).firstMatch(_normalized(name));
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// Zero strict matches establish absence only when all episode numbers can be
/// reliably compared. Split/Chinese/annotated labels remain uncertain.
SourceEpisodeMatch matchSourceSwitchEpisodeResult(
  Episode prior,
  List<Episode> candidates,
) {
  if (candidates.isEmpty) {
    return (outcome: SourceEpisodeMatchOutcome.missing, episode: null);
  }
  final name = _normalized(prior.name);
  final number = _episodeNumber(prior.name);
  final matches = name.isEmpty
      ? <Episode>[]
      : candidates
            .where(
              (candidate) => number == null
                  ? _normalized(candidate.name) == name
                  : _episodeNumber(candidate.name) == number,
            )
            .toList();
  if (matches.length == 1) {
    final uncertainCompetitor =
        number != null &&
        candidates.any((candidate) {
          if (identical(candidate, matches.single) ||
              _episodeNumber(candidate.name) != null) {
            return false;
          }
          final label = _normalized(candidate.name);
          final leading = RegExp(
            r'^(?:第|ep(?:isode)?)?0*(\d+)',
          ).firstMatch(label);
          if (leading != null) return int.tryParse(leading.group(1)!) == number;
          return label.startsWith('第') || label.startsWith('ep');
        });
    if (!uncertainCompetitor) {
      return (
        outcome: SourceEpisodeMatchOutcome.matched,
        episode: matches.single,
      );
    }
  }
  final missing =
      matches.isEmpty &&
      number != null &&
      candidates.every((candidate) => _episodeNumber(candidate.name) != null);
  return (
    outcome: missing
        ? SourceEpisodeMatchOutcome.missing
        : SourceEpisodeMatchOutcome.ambiguous,
    episode: null,
  );
}

/// Cross-source identities and positional ids cannot establish episode identity.
Episode? matchSourceSwitchEpisode(Episode prior, List<Episode> candidates) =>
    matchSourceSwitchEpisodeResult(prior, candidates).episode;

Duration sourceSwitchResume(Duration originalPosition) =>
    originalPosition > const Duration(seconds: 5)
    ? originalPosition - const Duration(seconds: 5)
    : Duration.zero;

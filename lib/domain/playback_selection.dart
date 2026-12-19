import 'playback_source.dart';
import 'video.dart';

class PlaybackSelection {
  const PlaybackSelection({
    required this.sourceId,
    required this.sourceVideoId,
    required this.title,
    required this.playbackLineIdentity,
    required this.episodeIdentity,
    required this.episode,
    required this.playbackSource,
  });

  final String sourceId;
  final String sourceVideoId;
  final String title;
  final String playbackLineIdentity;
  final String episodeIdentity;
  final Episode episode;
  final PlaybackSource playbackSource;

  bool get hasStableIdentity =>
      playbackLineIdentity.isNotEmpty && episodeIdentity.isNotEmpty;

  PlaybackSelection copyWith({
    PlaybackSource? playbackSource,
    Episode? episode,
  }) => PlaybackSelection(
    sourceId: sourceId,
    sourceVideoId: sourceVideoId,
    title: title,
    playbackLineIdentity: playbackLineIdentity,
    episodeIdentity: episodeIdentity,
    episode: episode ?? this.episode,
    playbackSource: playbackSource ?? this.playbackSource,
  );
}

String _label(Episode episode) => normalizeEpisodeLabel(episode.name);

enum SourceEpisodeMatchOutcome { matched, missing, ambiguous }

typedef SourceEpisodeMatch = ({
  SourceEpisodeMatchOutcome outcome,
  Episode? episode,
});

final _plainEpisodeNumber = RegExp(r'^(?:第|ep(?:isode)?)?0*(\d+)(?:集|话|話|回)?$');
final _leadingEpisodeNumber = RegExp(r'^(?:第|ep(?:isode)?)?0*(\d+)');

int? _episodeNumber(String label) {
  final match = _plainEpisodeNumber.firstMatch(label);
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// Across lines and sources, a plain episode number must be unambiguous
/// even among annotated labels. Parts require a unique full label.
SourceEpisodeMatch matchSourceSwitchEpisodeResult(
  Episode prior,
  List<Episode> candidates,
) {
  const missing = (outcome: SourceEpisodeMatchOutcome.missing, episode: null);
  const ambiguous = (
    outcome: SourceEpisodeMatchOutcome.ambiguous,
    episode: null,
  );
  if (candidates.isEmpty) return missing;
  final name = _label(prior);
  if (name.isEmpty) return ambiguous;
  final number = _episodeNumber(name);
  Episode? match;
  var allNumbered = true;
  for (final candidate in candidates) {
    final label = _label(candidate);
    if (number == null) {
      if (label != name) continue;
    } else {
      final candidateNumber = _episodeNumber(label);
      if (candidateNumber == null) {
        allNumbered = false;
        final leading = _leadingEpisodeNumber.firstMatch(label);
        final competitor = leading != null
            ? int.tryParse(leading.group(1)!) == number
            : label.startsWith('第') || label.startsWith('ep');
        if (competitor) return ambiguous;
        continue;
      }
      if (candidateNumber != number) continue;
    }
    if (match != null) return ambiguous;
    match = candidate;
  }
  if (match != null) {
    return (outcome: SourceEpisodeMatchOutcome.matched, episode: match);
  }
  // Only a fully numbered list can establish that an episode is missing.
  return number != null && allNumbered ? missing : ambiguous;
}

Episode? matchSourceSwitchEpisode(Episode prior, List<Episode> candidates) =>
    matchSourceSwitchEpisodeResult(prior, candidates).episode;

bool _sharedIdentity(PlaybackLine line, Episode episode) =>
    episode.identity.isNotEmpty &&
    line.episodes
        .where((item) => item.identity == episode.identity)
        .skip(1)
        .isNotEmpty;

/// Display and legacy history can survive a rename if the identity is unique.
/// A shared number alone cannot identify an upper/lower segment.
int? indexOfEpisode(List<Episode> episodes, Episode target) {
  final match = _matchingEpisode(
    episodes,
    target,
    allowRename: true,
    allowPositionalId: true,
  );
  return match == null ? null : episodes.indexOf(match);
}

PlaybackSelection? selectionFor(
  Video video,
  Episode episode, {
  PlaybackLine? line,
  Map<String, String> headers = const {},
}) {
  final match = _playableMatch(video, episode, line: line);
  if (match == null) return null;
  final (selectedLine, matched) = match;
  if (selectedLine.identity.isEmpty || matched.identity.isEmpty) return null;
  // Some sources (including AGE) give every part of an episode the same
  // identity. Scope only those cache/history keys by the full, verified label.
  final shared = _sharedIdentity(selectedLine, matched);
  if (shared && _label(episode).isEmpty) return null;
  return PlaybackSelection(
    sourceId: video.sourceId,
    sourceVideoId: video.sourceVideoId,
    title: video.title,
    playbackLineIdentity: selectedLine.identity,
    episodeIdentity: shared
        ? '${matched.identity}:segment:${_label(matched)}'
        : matched.identity,
    episode: matched,
    playbackSource: PlaybackSource(
      url: Uri.tryParse(matched.url) ?? Uri(),
      format: inferPlaybackFormat(matched.url),
      headers: headers,
    ),
  );
}

/// Prefer direct media only when the line has the exact segment. If a caller
/// already validated an episode in another line, preserve that concrete pair.
(PlaybackLine, Episode)? _playableMatch(
  Video video,
  Episode requested, {
  PlaybackLine? line,
}) {
  final preferred = line ?? preferredPlaybackLine(video);
  if (preferred == null) return null;
  if (line == null && !preferred.episodes.contains(requested)) {
    final original = video.playbackLines
        .where((item) => item.episodes.contains(requested))
        .singleOrNull;
    if (original != null) {
      final verified = _matchingEpisode(original.episodes, requested);
      if (verified == null) return null;
      if (_sharedIdentity(original, verified)) return (original, verified);
      final direct = matchSourceSwitchEpisode(verified, preferred.episodes);
      return direct == null ? (original, verified) : (preferred, direct);
    }
  }
  final match = _matchingEpisode(preferred.episodes, requested);
  return match == null ? null : (preferred, match);
}

/// Matches a displayed episode in the preferred playable line. Positional ids
/// are only a fallback for unnamed legacy episodes; filtering can renumber ids.
Episode? playbackEpisodeFor(Video video, Episode requested) {
  if (video.playbackLines.isEmpty) {
    return _matchingEpisode(video.episodes, requested, allowRename: true);
  }
  return _playableMatch(video, requested)?.$2;
}

/// Rebuilds a playback selection from freshly resolved video data.
///
/// When [previousSelection] is present, matching is strictly limited to its
/// playback line. A missing line or episode returns `null` instead of silently
/// crossing to another line. When there is no previous selection, the fresh
/// video's preferred line is used for the legacy episode-only flow.
PlaybackSelection? refreshSelectionFor({
  required Video freshVideo,
  required Episode priorEpisode,
  PlaybackSelection? previousSelection,
}) {
  if (previousSelection == null) return selectionFor(freshVideo, priorEpisode);
  if (previousSelection.sourceId != freshVideo.sourceId ||
      previousSelection.sourceVideoId != freshVideo.sourceVideoId) {
    return null;
  }
  final line = freshVideo.playbackLines
      .where((item) => item.identity == previousSelection.playbackLineIdentity)
      .singleOrNull;
  if (line == null) return null;
  return selectionFor(
    freshVideo,
    previousSelection.episode,
    line: line,
    headers: previousSelection.playbackSource.headers,
  );
}

// Even a currently unique key may refer to the other half if a provider
// removed a part since the history record was saved.
final _partMarker = RegExp(r'[(【\[]|[上中下](?:集|篇|部|期|段|半)?$|part\d+$');

// These providers derive the key from a slot or raw listing index. A slot
// can be reused when a trailer is inserted or the listing is reordered.
bool _isPositionalIdentity(String identity) =>
    identity.startsWith('olevod:episode:') ||
    identity.startsWith('age:episode:slot:') ||
    identity.startsWith('macv10:episode:');

Episode? _matchingEpisode(
  List<Episode> episodes,
  Episode requested, {
  bool allowRename = false,
  bool allowPositionalId = false,
}) {
  final label = _label(requested);
  if (label.isNotEmpty && _isPositionalIdentity(requested.identity)) {
    return episodes.where((item) => _label(item) == label).singleOrNull;
  }

  bool compatible(Episode item) {
    if (label.isEmpty || _label(item) == label) return true;
    if (_isPositionalIdentity(item.identity)) return false;
    if (_partMarker.hasMatch(label) || _partMarker.hasMatch(_label(item))) {
      return false;
    }
    final before = requested.parsedEpisodeNumber;
    final after = item.parsedEpisodeNumber;
    return before == null || after == null || before == after;
  }

  if ((allowRename || label.isEmpty) && requested.identity.isNotEmpty) {
    final matches = episodes.where(
      (item) => item.identity == requested.identity,
    );
    if (matches.isNotEmpty) {
      final unique = matches.singleOrNull;
      if (unique == null) {
        if (label.isEmpty) return null;
        return matches.where((item) => _label(item) == label).singleOrNull;
      }
      if (compatible(unique)) return unique;
    }
  }
  if (label.isNotEmpty) {
    final matches = episodes.where((item) => _label(item) == label);
    if (!allowPositionalId || matches.isNotEmpty) return matches.singleOrNull;
  }
  if (requested.id.isEmpty) return null;
  final byId = episodes.where((item) => item.id == requested.id).singleOrNull;
  return byId != null && compatible(byId) ? byId : null;
}

PlaybackLine? preferredPlaybackLine(Video video) {
  PlaybackLine? best;
  var bestScore = -1;
  for (final line in video.playbackLines) {
    final score = _lineScore(line);
    if (score > bestScore) {
      best = line;
      bestScore = score;
    }
  }
  return best;
}

int _lineScore(PlaybackLine line) {
  final name = line.name.toLowerCase();
  var score = name.contains('m3u8') || name.contains('hls') ? 30 : 0;
  for (final episode in line.episodes.take(3)) {
    final url = episode.url.toLowerCase();
    if (url.contains('.m3u8')) {
      score = score < 50 ? 50 : score;
    } else if (url.contains('.mp4')) {
      score = score < 40 ? 40 : score;
    } else if (url.contains('/play/')) {
      score = score < 10 ? 10 : score;
    }
  }
  return score;
}

PlaybackFormat inferPlaybackFormat(String url) {
  final lower = url.toLowerCase();
  if (lower.contains('.m3u8')) return PlaybackFormat.hls;
  if (lower.contains('.mp4') || lower.contains('mp4')) {
    return PlaybackFormat.mp4;
  }
  if (lower.contains('.mpd')) return PlaybackFormat.dash;

  final uri = Uri.tryParse(url);
  if (uri != null) {
    for (final seg in uri.pathSegments) {
      final s = seg.toLowerCase();
      // Bare path segments like `m3u8` or `hls` are resolver directories,
      // not media files. Only dotted extensions count here.
      if (s.contains('.m3u8')) return PlaybackFormat.hls;
      if (s.contains('.mp4')) return PlaybackFormat.mp4;
      if (s.contains('.mpd') || s.contains('.dash')) return PlaybackFormat.dash;
    }
    final query = uri.query.toLowerCase();
    if (query.contains('m3u8')) return PlaybackFormat.hls;
    if (query.contains('mp4')) return PlaybackFormat.mp4;
    if (query.contains('mpd')) return PlaybackFormat.dash;
  }
  return PlaybackFormat.unknown;
}

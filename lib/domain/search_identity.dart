import 'dart:convert';

import 'video.dart';

/// A title's presentation identity; source fields are never rewritten.
class SearchTitleIdentity {
  const SearchTitleIdentity({
    required this.baseTitle,
    required this.seasonNumber,
    required this.hasConflictingSeason,
  });

  final String baseTitle;
  final int? seasonNumber;
  final bool hasConflictingSeason;
}

String _normalizeWidth(String value) => String.fromCharCodes(
  value.runes.map(
    (r) => r >= 0xff01 && r <= 0xff5e
        ? r - 0xfee0
        : r == 0x3000
        ? 32
        : r,
  ),
);

String _normalizeText(String value) => _normalizeWidth(value).toLowerCase();

final _qualitySuffix = RegExp(
  r'(?:\s+(?:hd|fhd|uhd|1080p|720p|2160p|4k)|[\[【(](?:hd|fhd|uhd|1080p|720p|2160p|4k)[\]】)])$',
);
String _titleText(String value) =>
    _normalizeText(value).replaceAll(_qualitySuffix, '').trim();
String _compact(String value) => value.replaceAll(RegExp(r'\s+'), '');

/// Retains the existing width/case/whitespace and quality-only normalization.
String safeSearchTitle(String value) => _compact(_titleText(value));

/// Older download and cache records may lack a title. For named records,
/// retain the full season and edition even when a provider recycles an ID.
bool matchesSavedVideoTitle(String saved, String current) =>
    saved.trim().isEmpty || safeSearchTitle(saved) == safeSearchTitle(current);

const _numberText = r'[+\-]?[0-9零〇一二两三四五六七八九十百千万\s]+';
final _chineseSeason = RegExp(
  '第\\s*($_numberText)\\s*季|(?<![0-9.])([+\\-]?\\d+)\\s*季',
);
final _englishSeason = RegExp(
  r'(?:season\s*|s)([+\-]?\d+)',
  caseSensitive: false,
);
final _seasonRange = RegExp(
  '第\\s*$_numberText(?:季)?\\s*[-–—~～至到、/及和与]\\s*(?:第)?\\s*$_numberText季',
);
final _englishRange = RegExp(
  r'(?:season\s*|s)\d+\s*[-–—~～至到、/,;；]\s*(?:(?:season\s*|s))?\d+',
  caseSensitive: false,
);
const _brackets = {'(': ')', '[': ']', '【': '】'};

bool _englishLeftBoundary(String text, int start) =>
    start == 0 ||
    text[start - 1].trim().isEmpty ||
    _brackets.containsKey(text[start - 1]);
final _rightBoundary = RegExp(r'^[\s\p{P}]$', unicode: true);
bool _englishRightBoundary(String text, int end) =>
    end == text.length || _rightBoundary.hasMatch(text[end]);

int? _seasonNumber(String raw) {
  final value = _compact(raw);
  if (RegExp(r'^\d+$').hasMatch(value)) {
    final number = int.tryParse(value);
    return number != null && number >= 1 && number <= 99 ? number : null;
  }
  if (!RegExp(
    r'^(?:[一二三四五六七八九]|十[一二三四五六七八九]?|[二三四五六七八九]十[一二三四五六七八九]?)$',
  ).hasMatch(value)) {
    return null;
  }
  const digits = {
    '一': 1,
    '二': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  if (!value.contains('十')) return digits[value];
  final parts = value.split('十');
  return (parts.first.isEmpty ? 1 : digits[parts.first]!) * 10 +
      (parts.last.isEmpty ? 0 : digits[parts.last]!);
}

class _SeasonToken {
  const _SeasonToken(this.start, this.end, this.number);
  final int start;
  final int end;
  final int? number;
}

class _SeasonEvidence {
  _SeasonEvidence(this.tokens, {required this.hasRange});
  final List<_SeasonToken> tokens;
  final bool hasRange;
  Set<int> get numbers => tokens.map((t) => t.number).whereType<int>().toSet();
  bool get invalid => tokens.any((t) => t.number == null);
  bool get conflicting => hasRange || numbers.length > 1;
}

_SeasonEvidence _scanSeasons(String text) {
  final tokens = [
    for (final match in _chineseSeason.allMatches(text))
      _SeasonToken(
        match.start,
        match.end,
        _seasonNumber((match.group(1) ?? match.group(2))!),
      ),
    for (final match in _englishSeason.allMatches(text))
      if (_englishLeftBoundary(text, match.start) &&
          _englishRightBoundary(text, match.end))
        _SeasonToken(match.start, match.end, _seasonNumber(match.group(1)!)),
  ]..sort((a, b) => a.start.compareTo(b.start));
  return _SeasonEvidence(
    tokens,
    hasRange:
        _seasonRange.hasMatch(text) ||
        _englishRange
            .allMatches(text)
            .any((m) => _englishLeftBoundary(text, m.start)),
  );
}

/// A season can precede an edition label, e.g. "S2 国语". Keep the full
/// normalized title for grouping even when the season isn't a suffix.
String? seasonTitleKey(String value) {
  final text = _titleText(value);
  final evidence = _scanSeasons(text);
  if (evidence.tokens.isEmpty && !evidence.hasRange) return null;
  return _compact(text);
}

({int baseEnd, int? seasonNumber})? _trailingSeason(
  String text,
  _SeasonEvidence evidence,
) {
  if (evidence.conflicting || evidence.invalid) return null;
  for (final token in evidence.tokens.reversed) {
    var before = text.substring(0, token.start).trimRight();
    final after = text.substring(token.end).trim();
    final opening = before.isEmpty ? '' : before[before.length - 1];
    if (_brackets.containsKey(opening)) {
      if (after != _brackets[opening]) continue;
      before = before.substring(0, before.length - 1).trimRight();
    } else if (after.isNotEmpty) {
      continue;
    }
    return (baseEnd: before.length, seasonNumber: token.number);
  }
  return null;
}

final _seasonSeparator = RegExp(r'(?:[·・]|\s[-–—:：])$');

/// Removes a recognized season suffix for display, preserving the title's
/// original casing and spacing.
String titleWithoutSeasonSuffix(String value) {
  final text = _normalizeWidth(value);
  final suffix = _trailingSeason(text, _scanSeasons(text));
  if (suffix == null) return value;
  final title = value
      .substring(0, suffix.baseEnd)
      .replaceFirst(_seasonSeparator, '')
      .trimRight();
  return title.isEmpty ? value : title;
}

SearchTitleIdentity parseSearchTitle(String value) {
  final text = _titleText(value);
  final evidence = _scanSeasons(text);
  final suffix = _trailingSeason(text, evidence);
  return SearchTitleIdentity(
    baseTitle: _compact(
      suffix == null ? text : text.substring(0, suffix.baseEnd),
    ),
    seasonNumber: suffix?.seasonNumber,
    hasConflictingSeason: evidence.conflicting,
  );
}

String? _contentType(Video video) {
  final category = video.category.trim();
  String? type;
  if (RegExp('动漫|动画|番剧').hasMatch(category)) {
    type = 'animation';
  } else if (RegExp('综艺|真人秀').hasMatch(category)) {
    type = 'variety';
  } else if (RegExp(
    '电视剧|连续剧|国产剧|美剧|韩剧|日剧|港剧|台剧|欧美剧|海外剧|短剧',
  ).hasMatch(category)) {
    type = 'series';
  } else if (RegExp(
    '电影|动作片|喜剧片|爱情片|科幻片|恐怖片|剧情片|战争片|纪录片|动画片',
  ).hasMatch(category)) {
    type = 'movie';
  }
  return type;
}

({SearchTitleIdentity title, List<String> qualifiers})? _identityParts(
  Video video,
) {
  final title = parseSearchTitle(video.title);
  if (title.baseTitle.isEmpty) return null;
  final seasons = <int>{};
  for (final field in [video.title, video.category, video.remarks]) {
    final evidence = _scanSeasons(_normalizeText(field));
    if (evidence.invalid || evidence.conflicting) return null;
    seasons.addAll(evidence.numbers);
  }
  if (seasons.length > 1) return null;
  final metadata = [
    video.title,
    video.category,
    video.remarks,
  ].map(_normalizeText).join(' ');
  final qualifiers = {
    ...RegExp(
      r'国语|粤语|普通话|英语|日语|韩语|原声|配音|双语|多语|港版|台版|美版|导演剪辑版|加长版|未删减版|解说|预告|花絮',
    ).allMatches(metadata).map((match) => match.group(0)!),
    for (final season in seasons) 'season:$season',
  }.toList()..sort();
  return (title: title, qualifiers: qualifiers);
}

/// A recovery candidate must agree on season and edition even when one
/// catalogue omits year or category. Never infer the latest variety season.
bool sameRecoveryVideo(
  Video original,
  Video candidate, {
  bool fromListing = false,
}) {
  final a = _identityParts(original);
  final b = _identityParts(candidate);
  if (a == null ||
      b == null ||
      a.title.baseTitle != b.title.baseTitle ||
      a.title.seasonNumber != b.title.seasonNumber) {
    return false;
  }
  // A list card may omit details such as the dub. It must still agree with
  // the detail on every qualifier it provided. Recovery requires both sets.
  if ((!fromListing && a.qualifiers.length != b.qualifiers.length) ||
      !a.qualifiers.every(b.qualifiers.contains)) {
    return false;
  }
  final year = RegExp(r'(?:19|20)\d{2}');
  final y1 = year.firstMatch(original.year)?.group(0);
  final y2 = year.firstMatch(candidate.year)?.group(0);
  final t1 = _contentType(original);
  final t2 = _contentType(candidate);
  return (y1 == null || y2 == null || y1 == y2) &&
      (t1 == null || t2 == null || t1 == t2);
}

/// Session-only exact identity. A null result keeps the source item separate.
String? searchIdentity(Video video) {
  final year = video.year.trim();
  if (!RegExp(r'^\d{4}$').hasMatch(year)) return null;
  final type = _contentType(video);
  final parts = _identityParts(video);
  if (type == null || parts == null) return null;
  final (:title, :qualifiers) = parts;
  return jsonEncode([
    'search-identity-v2',
    title.baseTitle,
    title.seasonNumber,
    year,
    type,
    qualifiers,
  ]);
}

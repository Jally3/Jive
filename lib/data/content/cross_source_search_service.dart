import 'dart:async';

import '../../domain/video.dart';
import '../../domain/video_search_target.dart';
import '../../domain/vod_source.dart';
import '../video_repository.dart';
import '../vod_source/vod_source_registry.dart';
import '../vod_source/vod_source_access.dart';
import 'video_matcher.dart';

enum CrossSourceSearchStatus { matched, notFound, ambiguous, requestFailed }

class CrossSourceSearchResult {
  const CrossSourceSearchResult({
    required this.source,
    required this.status,
    this.candidate,
    this.error,
    this.candidates = const [],
    this.hasMoreCandidates = false,
  });

  final VodSource source;
  final CrossSourceSearchStatus status;
  final Video? candidate;
  final String? error;
  final List<Video> candidates;
  final bool hasMoreCandidates;
}

/// 首页与详情页共用的跨来源检索、严格匹配和播放信息解析入口。
class CrossSourceSearchService {
  const CrossSourceSearchService({
    required this.repository,
    required this.registry,
    this.isEnabled,
    this.matcher = const VideoMatcher(),
    this.requestTimeout = const Duration(seconds: 8),
  });

  final VideoRepository repository;
  final VodSourceRegistry registry;
  final bool Function(String sourceId)? isEnabled;
  final VideoMatcher matcher;
  final Duration requestTimeout;

  List<VodSource> candidateSources({String? excludedSourceId, int? limit = 3}) {
    final sources = registry.searchableSources.where(
      (source) =>
          source.id != excludedSourceId && source.supportsAutomaticPlayback,
    );
    return limit == null ? sources.toList() : sources.take(limit).toList();
  }

  Future<CrossSourceSearchResult> searchSource(
    VodSource source,
    VideoSearchTarget target,
  ) async {
    final queries = target.searchQueries;
    CrossSourceSearchResult noMatch() => CrossSourceSearchResult(
      source: source,
      status: CrossSourceSearchStatus.notFound,
    );
    if (!source.search || queries.isEmpty) return noMatch();
    final discoveryCandidates = <String, Video>{};
    var hasMoreCandidates = false;
    var sawAmbiguous = false;
    try {
      for (final query in queries.take(2)) {
        if (!_isEnabled(source)) return noMatch();
        final page = await repository
            .fetchPage(source, page: 1, keyword: query)
            .timeout(requestTimeout);
        if (!_isEnabled(source)) return noMatch();
        if (target.requireExactIdentity) {
          for (final video in page.items) {
            discoveryCandidates.putIfAbsent(video.globalId, () => video);
          }
          hasMoreCandidates = hasMoreCandidates || page.hasMore;
        }
        final result = target.requireExactIdentity
            ? matcher.matchDiscoveryTarget(
                target,
                discoveryCandidates.values.toList(),
                completeResults: !hasMoreCandidates,
              )
            : matcher.matchTarget(target, page.items);
        if (result.outcome == VideoMatchOutcome.matched) {
          return CrossSourceSearchResult(
            source: source,
            status: CrossSourceSearchStatus.matched,
            candidate: result.match!.video,
          );
        }
        sawAmbiguous =
            sawAmbiguous || result.outcome == VideoMatchOutcome.ambiguous;
      }
      return CrossSourceSearchResult(
        source: source,
        candidates: discoveryCandidates.values.toList(growable: false),
        hasMoreCandidates: hasMoreCandidates,
        status: sawAmbiguous
            ? CrossSourceSearchStatus.ambiguous
            : CrossSourceSearchStatus.notFound,
      );
    } catch (error) {
      return CrossSourceSearchResult(
        source: source,
        status: CrossSourceSearchStatus.requestFailed,
        error: '$error',
        candidates: discoveryCandidates.values.toList(growable: false),
        hasMoreCandidates: hasMoreCandidates,
      );
    }
  }

  Future<List<CrossSourceSearchResult>> search(
    VideoSearchTarget target, {
    String? excludedSourceId,
    int? limit = 3,
  }) async {
    final sources = candidateSources(
      excludedSourceId: excludedSourceId,
      limit: limit,
    );
    return Future.wait([
      for (final source in sources) searchSource(source, target),
    ]);
  }

  Future<Video> resolve(CrossSourceSearchResult result) {
    final candidate = result.candidate;
    if (candidate == null || result.status != CrossSourceSearchStatus.matched) {
      throw StateError('该来源没有可解析的影片');
    }
    if (!_isEnabled(result.source)) {
      throw const VideoDataException('来源已关闭，请在来源管理中开启');
    }
    return repository.resolvePlayback(result.source, candidate.ref);
  }

  bool _isEnabled(VodSource source) =>
      source.enabled && (isEnabled?.call(source.id) ?? true);
}

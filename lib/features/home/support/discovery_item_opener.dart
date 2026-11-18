import 'dart:convert';
import '../../../domain/home_discovery.dart';
import '../../../domain/video_search_target.dart';
import '../../../domain/vod_source.dart';
import '../../../data/content/cross_source_search_service.dart';

/// Navigation is owned by the caller, which also checks the current source.
class DiscoveryItemOpener {
  DiscoveryItemOpener(this.service);
  final CrossSourceSearchService service;
  final _inFlight = <String, Future<CrossSourceSearchResult>>{};
  int _generation = 0;
  void cancel() => _generation++;
  Future<CrossSourceSearchResult?> open(
    HomeDiscoveryItem item,
    VodSource source,
  ) async {
    final generation = _generation;
    if (!source.search) {
      return CrossSourceSearchResult(
        source: source,
        status: CrossSourceSearchStatus.notFound,
      );
    }
    final key = jsonEncode([
      item.id,
      item.title,
      item.aliases,
      item.year,
      item.seasonNumber,
      item.mappingVerifiedAt?.toIso8601String(),
      source.toJson(),
    ]);
    final work = _inFlight.putIfAbsent(
      key,
      () => service.searchSource(source, VideoSearchTarget.fromDiscovery(item)),
    );
    try {
      final result = await work;
      return generation == _generation ? result : null;
    } finally {
      if (identical(_inFlight[key], work)) _inFlight.remove(key);
    }
  }
}

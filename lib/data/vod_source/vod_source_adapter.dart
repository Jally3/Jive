import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../domain/playback_source.dart';
import '../../domain/video.dart';
import '../../domain/video_feed.dart';
import '../../domain/vod_source.dart';

abstract interface class VodSourceAdapter {
  String get adapterType;

  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  });

  Future<List<VideoCategory>> fetchCategories(VodSource source);

  Future<Video> fetchDetail(VodSource source, VideoRef ref);

  Future<Video> resolvePlayback(VodSource source, VideoRef ref);
}

/// Sources whose detail response already contains the full playback listing.
/// Projection must reuse its lists/strings and perform no network requests.
abstract interface class ReusablePlaybackDetailAdapter {
  Video playbackFromDetail(Video detail);
}

/// Request-scoped cancellation for detail and playback transports. Other
/// adapters can keep implementing the original [VodSourceAdapter] API.
abstract interface class CancellablePlaybackAdapter
    implements VodSourceAdapter {
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    Future<void>? abortTrigger,
  });

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    Future<void>? abortTrigger,
  });
}

/// Optional capability for aborting an in-flight list/search request without
/// closing the adapter's shared HTTP client.
abstract interface class CancellableVodSourceAdapter {
  Future<VideoPage> fetchPageCancellable(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
    required Future<void> abortTrigger,
  });
}

/// Optional source capability for server-side ordered content feeds.
///
/// Adapters that do not implement this interface remain compatible and are
/// treated as supporting [VideoFeed.updated] only.
abstract interface class VideoFeedSourceAdapter {
  Set<VideoFeed> supportedFeeds(VodSource source);

  Future<VideoPage> fetchFeedPage(
    VodSource source, {
    required VideoFeed feed,
    int page = 1,
    int? categoryId,
  });
}

/// Optional adapter stage: turn one episode's intermediate URL into a
/// playable media source (Syncnext `Player()`).
abstract interface class EpisodePlaybackResolver implements VodSourceAdapter {
  Future<PlaybackSource> resolveEpisodePlayback(
    VodSource source,
    String episodeUrl,
  );
}

/// One deadline covers both headers and body. Only the transport gets a local
/// abort signal: timing out must not cancel the repository's shared operation.
Future<http.Response> getVodResponse(
  http.Client client,
  Uri uri, {
  required Duration timeout,
  Future<void>? abortTrigger,
  Map<String, String> headers = const {},
}) async {
  final transportAbort = Completer<void>.sync();
  StreamIterator<List<int>>? body;

  Future<http.Response> load() async {
    final request = http.AbortableRequest(
      'GET',
      uri,
      abortTrigger: transportAbort.future,
    )..headers.addAll(headers);
    final response = await client.send(request);
    if (transportAbort.isCompleted) {
      // A client that ignored the abort can still deliver late headers.
      await response.stream.listen(null).cancel();
      throw http.RequestAbortedException(uri);
    }
    final chunks = StreamIterator(response.stream);
    body = chunks;
    final bytes = BytesBuilder(copy: false);
    while (await chunks.moveNext()) {
      bytes.add(chunks.current);
    }
    if (transportAbort.isCompleted) throw http.RequestAbortedException(uri);
    return http.Response.bytes(
      bytes.takeBytes(),
      response.statusCode,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  try {
    return await Future.any<http.Response>([
      load(),
      if (abortTrigger != null)
        abortTrigger.then<http.Response>(
          (_) => throw http.RequestAbortedException(uri),
        ),
    ]).timeout(timeout);
  } catch (error) {
    if (error is TimeoutException || error is http.RequestAbortedException) {
      // Preserve the winning error even if aborting makes the client throw.
      transportAbort.complete();
      body?.cancel().ignore();
    }
    rethrow;
  }
}

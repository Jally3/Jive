import 'dart:async';

import 'package:http/http.dart' as http;
import '../../../domain/playback_source.dart';
import '../../../domain/video.dart';
import '../../../domain/vod_source.dart';
import '../../video_repository.dart';
import '../vod_source_adapter.dart';
import './syncnext_plugin_models.dart';
import './syncnext_plugin_runtime.dart';

class SyncnextPluginAdapter
    implements EpisodePlaybackResolver, CancellableVodSourceAdapter {
  SyncnextPluginAdapter(
    this.client, {
    SyncnextPluginSessionFactory? sessionFactory,
  }) : _sessionFactory = sessionFactory;

  static const adapterTypeName = 'syncnext_plugin';

  /// Episodes supplies no film title. Recognize only the exact fallback that
  /// this adapter derives from the requested detail URL.
  static bool hasFallbackTitle(Video detail) =>
      detail.sourceVideoId.isNotEmpty &&
      detail.title == pluginFallbackTitle(detail.sourceVideoId);

  final http.Client client;
  final SyncnextPluginSessionFactory? _sessionFactory;
  final _sessions = <(String, Uri), _PluginSessionEntry>{};

  @override
  String get adapterType => adapterTypeName;

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async {
    final session = await _sessionFor(source);
    return session.config.categories();
  }

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) => fetchPageCancellable(
    source,
    page: page,
    categoryId: categoryId,
    keyword: keyword,
  );

  @override
  Future<VideoPage> fetchPageCancellable(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
    Future<void>? abortTrigger,
    void Function()? onDispatch,
  }) async {
    final request = abortTrigger == null
        ? null
        : PluginRequest(abortTrigger, onDispatch: onDispatch);
    final session = await _sessionFor(source, request: request);
    request?.checkActive();
    final trimmed = keyword?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      return _search(
        source,
        session,
        page: page,
        keyword: trimmed,
        request: request,
      );
    }
    return _catalog(
      source,
      session,
      page: page,
      categoryId: categoryId,
      request: request,
    );
  }

  @override
  Future<Video> fetchDetail(VodSource source, VideoRef ref) =>
      _detail(source, ref, requireEpisodes: false);

  @override
  Future<Video> resolvePlayback(VodSource source, VideoRef ref) =>
      _detail(source, ref, requireEpisodes: true);

  @override
  Future<PlaybackSource> resolveEpisodePlayback(
    VodSource source,
    String episodeUrl,
  ) async {
    if (pluginEpisodeHandle(episodeUrl).isEmpty) {
      throw const VideoDataException('播放地址不安全或不受支持');
    }
    final session = await _sessionFor(source);
    final player = session.config.player;
    if (player == null) {
      throw const VideoDataException('插件未提供播放入口');
    }
    final result = await session.invoke(
      player.javascript,
      url: episodeUrl,
      timeout: player.timeout,
    );
    if (result.isEmptyView) {
      throw VideoDataException(_emptyMessage(result.payload));
    }
    if (!result.isPlayer) {
      throw const VideoDataException('插件未返回播放地址');
    }
    final playable = playbackSourceFromPluginPlayer(
      result,
      referer: Uri.parse(session.config.catalogUrl(source.baseUri.toString())),
    );
    if (playable.url.scheme != 'https') {
      throw const VideoDataException('插件返回了无效播放地址');
    }
    return playable;
  }

  Future<VideoPage> _catalog(
    VodSource source,
    SyncnextPluginSession session, {
    required int page,
    int? categoryId,
    PluginRequest? request,
  }) async {
    final spec = session.config.pageFor(categoryId);
    if (spec == null) {
      throw const VideoDataException('插件没有可用分类');
    }
    if (!spec.hasPageNumber && page > 1) {
      return VideoPage(items: const [], page: page, pageCount: page - 1);
    }
    final url = fillPluginTemplate(spec.url, pageNumber: page);
    final result = await session.invoke(
      spec.javascript,
      url: url,
      timeout: spec.timeout,
      request: request,
    );
    if (result.isEmptyView) {
      throw VideoDataException(_emptyMessage(result.payload));
    }
    final items = _videosFromMedias(
      source,
      result.payload,
      typeId: categoryId ?? 1,
      catalog: true,
    );
    if (items.isEmpty && page <= 1) {
      throw const VideoDataException('没有解析到内容，站点可能开启了访问验证');
    }
    return VideoPage(
      items: items
          .where(
            (item) =>
                item.title.isNotEmpty && isPluginDetailUrl(item.sourceVideoId),
          )
          .toList(),
      page: page,
      pageCount: pluginPageCount(
        hasPager: spec.hasPageNumber,
        page: page,
        itemCount: items.length,
      ),
    );
  }

  Future<VideoPage> _search(
    VodSource source,
    SyncnextPluginSession session, {
    required int page,
    required String keyword,
    PluginRequest? request,
  }) async {
    final spec = session.config.search;
    if (spec == null) {
      throw const VideoDataException('该来源不支持搜索');
    }
    final hasPager = spec.url.contains(r'${pageNumber}');
    if (!hasPager && page > 1) {
      return VideoPage(items: const [], page: page, pageCount: 1);
    }
    final url = fillPluginTemplate(
      spec.url,
      pageNumber: page,
      keyword: keyword,
    );
    final result = await session.invoke(
      spec.javascript,
      url: url,
      pluginKey: '${source.pluginConfigUri}',
      timeout: spec.timeout,
      request: request,
    );
    if (result.isEmptyView) {
      throw VideoDataException(_emptyMessage(result.payload));
    }
    final items = _videosFromMedias(source, result.payload);
    if (items.isEmpty && page <= 1) {
      throw const VideoDataException('没有解析到内容，站点可能开启了访问验证');
    }
    return VideoPage(
      items: items,
      page: page,
      pageCount: pluginPageCount(
        hasPager: hasPager,
        page: page,
        itemCount: items.length,
      ),
    );
  }

  Future<Video> _detail(
    VodSource source,
    VideoRef ref, {
    required bool requireEpisodes,
  }) async {
    final session = await _sessionFor(source);
    final spec = session.config.episodes;
    if (spec == null) {
      throw const VideoDataException('插件未提供剧集入口');
    }
    final detailUrl = session.config.catalogUrl(ref.sourceVideoId);
    if (!isPluginDetailUrl(detailUrl)) {
      throw const VideoDataException('视频详情地址无效');
    }
    final result = await session.invoke(
      spec.javascript,
      url: detailUrl,
      timeout: spec.timeout,
    );
    if (result.isEmptyView) {
      throw VideoDataException(_emptyMessage(result.payload));
    }
    final lines = playbackLinesFromPluginPayload(result.payload);
    if (requireEpisodes && (lines.isEmpty || lines.first.episodes.isEmpty)) {
      throw const VideoDataException('该视频暂时没有可用播放地址');
    }
    final defaultLine = lines.isEmpty ? null : lines.first;
    return Video(
      id: ref.sourceVideoId,
      title: pluginFallbackTitle(ref.sourceVideoId),
      sourceId: source.id,
      sourceVideoId: ref.sourceVideoId,
      posterUrl: '',
      episodes: defaultLine?.episodes ?? const [],
      playbackLines: lines,
    );
  }

  List<Video> _videosFromMedias(
    VodSource source,
    Object? payload, {
    int typeId = 0,
    bool catalog = false,
  }) {
    final decoded = decodePluginJson(payload);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map)
          videoFromPluginMedia(
            source,
            Map<String, dynamic>.from(item),
            typeId: typeId,
            useFallbackTitle: !catalog,
          ),
    ].where((item) => item.sourceVideoId.isNotEmpty).toList();
  }

  Future<SyncnextPluginSession> _sessionFor(
    VodSource source, {
    PluginRequest? request,
  }) async {
    final configUri = source.pluginConfigUri;
    if (configUri == null) {
      throw const VideoDataException('插件配置地址无效');
    }
    final key = (source.id, configUri);
    final entry = _sessions.putIfAbsent(key, () {
      final opening = _PluginSessionEntry();
      opening.result = _open(configUri, opening);
      return opening;
    });
    entry.readers++;
    try {
      if (request == null || entry.ready) return await entry.result;
      return await Future.any([
        entry.result,
        request.abortTrigger.then<SyncnextPluginSession>(
          (_) => throw http.RequestAbortedException(),
        ),
      ]);
    } finally {
      // A category, detail or another list reader may still need the bundle.
      if (--entry.readers == 0 && !entry.ready) {
        _sessions.remove(key);
        entry.stop.complete();
      }
    }
  }

  Future<SyncnextPluginSession> _open(
    Uri uri,
    _PluginSessionEntry entry,
  ) async {
    try {
      final factory = _sessionFactory;
      final session = factory == null
          ? await JsPluginSession.open(
              client: client,
              pluginConfigUri: uri,
              request: PluginRequest(entry.stop.future),
            )
          : await factory(client: client, pluginConfigUri: uri);
      entry.ready = true;
      return session;
    } catch (error) {
      if (error is VideoDataException ||
          error is http.RequestAbortedException) {
        rethrow;
      }
      final text = error.toString().toLowerCase();
      if (text.contains('certificate') ||
          text.contains('handshake') ||
          text.contains('ssl')) {
        throw const VideoDataException('插件脚本下载失败（证书校验）');
      }
      throw const VideoDataException('插件加载失败');
    }
  }
}

class _PluginSessionEntry {
  late final Future<SyncnextPluginSession> result;
  final stop = Completer<void>();
  bool ready = false;
  int readers = 0;
}

String _emptyMessage(Object? payload) {
  final text = '$payload'.trim();
  if (text.isEmpty || text == 'null') return '没有找到内容';
  return text;
}

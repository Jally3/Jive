part of 'download_task_manager.dart';

String _fingerprint(HlsMediaPlaylist playlist) =>
    sha256.convert(utf8.encode(playlist.raw)).toString();

// 只忽略已知时效参数，保留端口、重复参数及其顺序。
Uri _unsigned(Uri uri) {
  final kept = uri.query.split('&').where((pair) {
    final key = pair.split('=').first.toLowerCase();
    return !urlNormalizer.timeLimitedQueryParams.contains(key);
  });
  return uri.replace(query: kept.join('&'));
}

HlsProxyPlan? _matchSignedResources(
  HlsParser parser,
  String token,
  HlsMediaPlaylist saved,
  HlsMediaPlaylist fresh,
) {
  if (_unsigned(saved.baseUri) != _unsigned(fresh.baseUri)) return null;
  final original = parser.buildProxyPlan(saved, token);
  final ids = <Uri, String>{};
  for (final resource in original.resources.entries) {
    final key = _unsigned(resource.value);
    if (ids.containsKey(key)) return null;
    ids[key] = resource.key;
  }
  final mapped = <String, Uri>{};
  var ambiguous = false;
  final updated = parser.buildProxyPlan(
    fresh,
    token,
    identify: (uri) {
      final id = ids[_unsigned(uri)];
      if (id == null) return HlsParser.resourceId(uri);
      if (mapped.putIfAbsent(id, () => uri) != uri) ambiguous = true;
      return id;
    },
  );
  // 比较完整代理清单，覆盖分片顺序、时长、序号、MAP、KEY 和 IV 等。
  if (ambiguous ||
      mapped.length != ids.length ||
      updated.proxyManifest != original.proxyManifest) {
    return null;
  }
  return updated;
}

extension _DownloadResume on DownloadTaskManager {
  Future<HlsDecision?> _savedDecision(
    DownloadTask task,
    HlsParser parser,
  ) async {
    final content = task.contentKeyHash;
    final revision = task.revisionKeyHash;
    final base = Uri.tryParse(task.mediaPlaylistUrl);
    if (content == null ||
        revision == null ||
        base == null ||
        !base.isAbsolute) {
      return null;
    }
    // A newly confirmed URL may differ from a different season's URL only
    // by its signature. Never map it onto that season's saved resource IDs.
    final entry = await cacheManager.getEntry('$content|$revision');
    if (entry != null && !entry.matchesLabels(task.title, task.episodeName)) {
      return null;
    }
    final raw = await store.loadSourceManifest(content, revision);
    if (raw == null || raw.isEmpty) return null;
    try {
      final saved = parser.decideMedia(raw, base);
      final playlist = saved.mediaPlaylist;
      // 清单损坏或过滤规则改变时，不能用新解析结果覆盖旧版本。
      if (playlist == null ||
          hlsRevisionKeyHash(base, _fingerprint(playlist)) != revision) {
        return null;
      }
      return saved;
    } on FormatException {
      return null;
    }
  }

  /// 同路径的密钥也可能在换签时轮换。只比较已落盘的密钥，绝不记录密钥内容。
  Future<bool> _keysMatch(
    DownloadTask task,
    HlsProxyPlan plan,
    _DownloadAttempt attempt,
    Map<String, String> headers,
    Map<Uri, List<int>> verifiedKeys, {
    Map<String, Uri>? origins,
  }) async {
    final catalog = await cacheManager.resourceCatalog(
      DownloadTaskManager._entryKey(task)!,
    );
    final hasMedia = catalog.entries.any(
      (item) => item.value.complete && plan.extByResourceId[item.key] != 'key',
    );
    for (final resource in (origins ?? plan.resources).entries) {
      if (plan.extByResourceId[resource.key] != 'key') continue;
      if (catalog[resource.key]?.complete != true) {
        if (hasMedia) return false;
        continue;
      }
      final file = store.resourceFile(
        task.contentKeyHash!,
        task.revisionKeyHash!,
        resource.key,
        'key',
      );
      if (!await file.exists() || await file.length() != 16) return false;
      final cached = await file.readAsBytes();
      final release = await _permits.acquire(cancelled: attempt.cancelled);
      if (release == null) throw const _DownloadInterrupted();
      try {
        final incoming = await attempt.run(
          () => _readKey(attempt, resource.value, headers),
          connectionTimeout,
        );
        verifiedKeys[resource.value] = incoming;
        _lastBytesAt[task.taskId] = DateTime.now().millisecondsSinceEpoch;
        if (cached.length != incoming.length) return false;
        for (var i = 0; i < cached.length; i++) {
          if (incoming[i] != cached[i]) return false;
        }
      } finally {
        release();
      }
    }
    return true;
  }
}

Future<List<int>> _readKey(
  http.Client client,
  Uri uri,
  Map<String, String> headers,
) async {
  final request = http.Request('GET', uri)
    ..headers.addAll(filterSessionHeaders(headers));
  final response = await client.send(request);
  if (response.statusCode != 200) {
    await response.stream.listen((_) {}).cancel();
    throw _DownloadException(switch (response.statusCode) {
      401 || 403 => DownloadFailureReason.sourceAccessDenied,
      404 || 410 => DownloadFailureReason.sourceMissing,
      _ => DownloadFailureReason.network,
    });
  }
  final bytes = <int>[];
  await for (final chunk in response.stream) {
    if (bytes.length + chunk.length > 16) {
      throw const CacheResourceValidationException();
    }
    bytes.addAll(chunk);
  }
  if (bytes.length != 16 ||
      ResourceFetcher.isErrorDocument(response.headers, bytes)) {
    throw const CacheResourceValidationException();
  }
  return bytes;
}

/// 版本和代理清单始终以原始资源 ID 为准。仅在换签后原子保存变化的地址，
/// 避免反复改写任务索引，也不将会话请求头写入磁盘。
class _DownloadOrigins {
  _DownloadOrigins(CacheIndexStore store, String content, String revision)
    : file = File(
        '${store.entryDir(content, revision).path}/download_origins.json',
      );

  final File file;

  Future<void> save(Map<String, Uri> resources) => writeJsonAtomic(file, {
    'schemaVersion': 1,
    'urls': {
      for (final resource in resources.entries)
        if (HlsParser.resourceId(resource.value) != resource.key)
          resource.key: resource.value.toString(),
    },
  });

  Future<Map<String, Uri>> restore(Map<String, Uri> original) async {
    try {
      if (!await file.exists()) return original;
      final data = jsonDecode(await file.readAsString());
      if (data is! Map || data['schemaVersion'] != 1 || data['urls'] is! Map) {
        return original;
      }
      final updated = Map.of(original);
      for (final item in (data['urls'] as Map).entries) {
        final source = original[item.key];
        final uri = item.value is String
            ? Uri.tryParse(item.value as String)
            : null;
        if (source == null ||
            uri == null ||
            _unsigned(source) != _unsigned(uri)) {
          return original;
        }
        updated[item.key as String] = uri;
      }
      return updated;
    } on FormatException {
      return original;
    } on FileSystemException {
      return original;
    }
  }
}

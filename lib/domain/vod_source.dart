class VodSource {
  const VodSource({
    required this.id,
    required this.name,
    required this.baseUri,
    required this.adapterType,
    this.search = true,
    this.enabled = true,
    this.priority = 999,
    this.notification = '',
    this.featuredCategoryIds = const {},
    this.pluginConfigUri,
    this.isLocalImport = false,
  });

  factory VodSource.fromJson(Map<String, dynamic> json) {
    final rawCategoryIds = json['featuredCategoryIds'];
    final rawPlugin =
        json['pluginConfigUri'] ?? json['pluginConfigUrl'] ?? json['plugin'];
    return VodSource(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? json['id'] ?? '未命名源'}',
      baseUri: Uri.parse('${json['baseUri'] ?? ''}'),
      adapterType: '${json['adapterType'] ?? 'mac_cms_v10'}',
      search: json['search'] != false,
      enabled: json['enabled'] != false,
      priority: json['priority'] is int
          ? json['priority'] as int
          : int.tryParse('${json['priority']}') ?? 999,
      notification: '${json['notification'] ?? ''}',
      featuredCategoryIds: rawCategoryIds is List
          ? rawCategoryIds
                .map((e) => int.tryParse('$e'))
                .whereType<int>()
                .toSet()
          : const {},
      pluginConfigUri: _tryUri(rawPlugin),
    );
  }

  final String id;
  final String name;
  final Uri baseUri;
  final String adapterType;
  final bool search;
  final bool enabled;
  final int priority;
  final String notification;
  final Set<int> featuredCategoryIds;
  final Uri? pluginConfigUri;

  /// Registry provenance, deliberately excluded from imported/exported JSON.
  final bool isLocalImport;

  VodSource withAccess({
    required bool enabled,
    required bool search,
    bool? localImport,
  }) => VodSource(
    id: id,
    name: name,
    baseUri: baseUri,
    adapterType: adapterType,
    search: search,
    enabled: enabled,
    priority: priority,
    notification: notification,
    featuredCategoryIds: featuredCategoryIds,
    pluginConfigUri: pluginConfigUri,
    isLocalImport: localImport ?? isLocalImport,
  );

  bool get isHttps => baseUri.scheme == 'https';

  /// 动画接口、签名接口与 Syncnext 插件同属站点源，和 Mac CMS 采集站分开展示。
  bool get isSiteSource =>
      adapterType == 'age_v2' ||
      adapterType == 'olevod_v1' ||
      adapterType == 'syncnext_plugin';

  /// Site resolver URLs and plugin `Player()` handles are not stable media.
  bool get disablesDownload =>
      adapterType == 'age_v2' || adapterType == 'syncnext_plugin';

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseUri': '$baseUri',
    'adapterType': adapterType,
    'search': search,
    'enabled': enabled,
    'priority': priority,
    if (notification.isNotEmpty) 'notification': notification,
    if (featuredCategoryIds.isNotEmpty)
      'featuredCategoryIds': featuredCategoryIds.toList()..sort(),
    if (pluginConfigUri != null) 'pluginConfigUri': '$pluginConfigUri',
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is VodSource && id == other.id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'VodSource($id: $name)';
}

Uri? _tryUri(Object? raw) {
  final text = '$raw'.trim();
  if (text.isEmpty || text == 'null') return null;
  return Uri.tryParse(text);
}

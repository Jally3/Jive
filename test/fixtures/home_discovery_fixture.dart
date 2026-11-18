Map<String, dynamic> discoveryFixture({
  String fetchedAt = '2026-11-13T00:00:00Z',
}) => {
  'schemaVersion': 1,
  'revision': 'r1',
  'generatedAt': '2026-11-13T01:00:00Z',
  'categories': {
    for (final key in ['domestic_tv', 'variety', 'movie'])
      key: {
        'listSource': 'douban',
        'listFetchedAt': fetchedAt,
        'stale': false,
        'unavailable': false,
        'staleAt': null,
        'hideAt': null,
        'itemIds': key == 'domestic_tv'
            ? ['douban:1']
            : key == 'movie'
            ? ['douban:2']
            : [],
      },
  },
  'bannerItemIds': ['douban:1', 'douban:2'],
  'items': {
    for (var id = 1; id <= 2; id++)
      'douban:$id': {
        'doubanId': '$id',
        'title': id == 1 ? '示例剧' : '示例电影',
        'mediaType': id == 1 ? 'tv' : 'movie',
        'contentType': id == 1 ? 'domestic_tv' : 'movie',
        'year': 2026,
        'seasonNumber': id == 1 ? 2 : null,
        'aliases': [],
        'listSource': 'douban',
        'doubanRating': null,
        'imageSource': 'tmdb',
        'posterUrl': 'https://image.tmdb.org/t/p/w500/$id.jpg',
        'backdropUrl': null,
        'matchStatus': 'confirmed',
        'mappingVerifiedAt': null,
      },
  },
};

enum VideoFeed {
  updated,
  recommended,
  popular,
  newReleases,
  topRated,
  doubanPopular,
}

extension VideoFeedLabel on VideoFeed {
  String get label => switch (this) {
    VideoFeed.updated => '综合',
    VideoFeed.recommended => '推荐',
    VideoFeed.popular => '热门',
    VideoFeed.newReleases => '新片',
    VideoFeed.topRated => '高分',
    VideoFeed.doubanPopular => '豆瓣热门',
  };
}

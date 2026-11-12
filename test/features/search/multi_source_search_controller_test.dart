import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/search/multi_source_search_controller.dart';

VodSource _src(String id, String name) => VodSource(
  id: id,
  name: name,
  baseUri: Uri.parse('https://$id.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
  search: true,
);

void main() {
  test('a new source-view keyword discards the old queued requests', () async {
    final repository = _DelayedMultiRepository();
    final sources = [
      for (final id in ['a', 'b', 'c']) _src(id, id),
    ];
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: sources.first,
      allSources: sources,
    );
    addTearDown(controller.dispose);

    controller.search('旧', immediate: true, sourceView: true);
    await Future<void>.delayed(Duration.zero);
    expect(repository.calls.keys, ['a:旧', 'b:旧']);
    controller.search('新', immediate: true, sourceView: true);
    await Future<void>.delayed(Duration.zero);
    expect(repository.calls.keys, ['a:旧', 'b:旧', 'a:新', 'b:新']);
    repository.completions['a:旧']!.complete(
      _page([const Video(id: 'old', sourceId: 'a', title: '旧结果')], 1, 1),
    );
    repository.completions['a:新']!.complete(
      _page([const Video(id: 'new', sourceId: 'a', title: '新结果')], 1, 1),
    );
    await Future<void>.delayed(Duration.zero);
    expect(repository.calls.containsKey('c:旧'), isFalse);
    expect(repository.calls['c:新'], 1);
    expect(controller.groups.single.displayMember.title, '新结果');
  });

  test(
    'selected batch retries the pending page and skips completed duplicates',
    () async {
      final repository = _PageFailureRepository();
      final source = _src('s1', '源1');
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: source,
        allSources: [source],
      );
      addTearDown(controller.dispose);
      controller.search('测试', immediate: true, includeBackups: false);
      await Future<void>.delayed(Duration.zero);
      await controller.loadMore();
      expect(controller.state.sources['s1']!.error, isNotNull);
      await controller.searchSelectedSources(['s1', 's1', 'missing']);
      expect(repository.pagesQueried['s1:测试'], [1, 2, 2]);
      expect(controller.state.sources['s1']!.items.length, 2);
      await controller.searchSelectedSources(['s1']);
      expect(repository.pagesQueried['s1:测试'], [1, 2, 2]);
    },
  );

  test(
    'selected batch shares two slots and does not duplicate an active source',
    () async {
      final repository = _ConcurrentRepository();
      final sources = List.generate(6, (i) => _src('s${i + 1}', '源${i + 1}'));
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: sources.first,
        allSources: sources,
      );
      addTearDown(controller.dispose);
      controller.search('测试', immediate: true, includeBackups: false);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await controller.searchSelectedSources([
        ...sources.map((source) => source.id),
        's2',
        'invalid',
      ]);
      expect(repository.peak, lessThanOrEqualTo(2));
      expect(
        repository.queriedSources.toSet(),
        sources.map((source) => source.id).toSet(),
      );
      expect(repository.queriedSources.length, 6);
    },
  );

  test(
    'new keyword cancels selected queued work from the old session',
    () async {
      final repository = _DelayedMultiRepository();
      final sources = List.generate(4, (i) => _src('s${i + 1}', '源${i + 1}'));
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: sources.first,
        allSources: sources,
      );
      addTearDown(controller.dispose);
      controller.search('旧', immediate: true, includeBackups: false);
      await Future<void>.delayed(Duration.zero);
      final batch = controller.searchSelectedSources(['s2', 's3', 's4']);
      await Future<void>.delayed(Duration.zero);
      controller.search('新', immediate: true, includeBackups: false);
      await Future<void>.delayed(Duration.zero);
      await batch;
      expect(repository.calls.containsKey('s4:旧'), isFalse);
      repository.completions['s1:新']!.complete(
        _page([const Video(id: 'new', sourceId: 's1', title: '新结果')], 1, 1),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.keyword, '新');
      expect(controller.state.sources.keys, ['s1']);
      expect(controller.groups.single.displayMember.title, '新结果');
    },
  );

  test(
    'manual equivalent sources and refresh reuse the stable aggregate card',
    () async {
      final repository = _EquivalentSeasonRepository();
      final sources = [
        for (final id in ['s1', 's2', 's3']) _src(id, id),
      ];
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: sources.first,
        allSources: sources,
      );
      addTearDown(controller.dispose);
      controller.search('现在就出发', immediate: true, includeBackups: false);
      await Future<void>.delayed(Duration.zero);
      final id = controller.groups.single.groupId;
      await controller.searchSingleSource('s2');
      await controller.searchSingleSource('s3');
      expect(controller.groups.length, 1);
      expect(controller.groups.single.groupId, id);
      expect(controller.groups.single.sourceCount, 3);
      expect(repository.queriedSources, ['s1', 's2', 's3']);
      expect(controller.state.sources.keys, ['s1', 's2', 's3']);
      await controller.refresh();
      expect(controller.groups.single.groupId, id);
      expect(controller.groups.single.sourceCount, 3);
      expect(repository.pagesQueried['s1:现在就出发'], [1, 1]);
      expect(repository.pagesQueried['s2:现在就出发'], [1]);
      controller.clear();
      expect(controller.groups, isEmpty);
    },
  );
  test(
    'late equivalent season result cannot repopulate a cleared session',
    () async {
      final repository = _DelayedMultiRepository();
      final source = _src('s1', '源1');
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: source,
        allSources: [source],
      );
      addTearDown(controller.dispose);
      controller.search('现在就出发', immediate: true, includeBackups: false);
      await Future<void>.delayed(Duration.zero);
      final old = repository.completions['s1:现在就出发']!;
      controller.clear();
      old.complete(
        _page(
          [
            Video(
              id: 'v',
              sourceId: 's1',
              title: '现在就出发第四季',
              year: '2026',
              category: '综艺',
            ),
          ],
          1,
          1,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.groups, isEmpty);
      expect(controller.state.sources, isEmpty);
    },
  );
  test('review mode searches only the requested current source', () async {
    final repository = _RecordingRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2'), _src('s3', '源3')],
    );
    addTearDown(controller.dispose);

    controller.searchFromSource('花儿与少年', sourceId: 's2', includeBackups: false);
    await Future<void>.delayed(const Duration(milliseconds: 350));

    expect(controller.state.activeSourceId, 's2');
    expect(controller.state.keyword, '花儿与少年');
    expect(repository.queriedSources, ['s2']);
  });

  test(
    '1+3: searches active source and probes at most three backups',
    () async {
      final repository = _RecordingRepository();
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: _src('s1', '源1'),
        allSources: [
          _src('s1', '源1'),
          _src('s2', '源2'),
          _src('s3', '源3'),
          _src('s4', '源4'),
          _src('s5', '源5'),
        ],
      );
      controller.search('测试');
      await Future<void>.delayed(const Duration(milliseconds: 620));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final queried = repository.queriedSources.toSet();
      expect(queried, contains('s1'));
      expect(queried.length, 4);
      expect(queried, isNot(contains('s5')));
    },
  );

  test('switching source keeps global source untouched', () async {
    final repository = _RecordingRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2')],
    );
    controller.search('影片');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(controller.globalSource.id, 's1');
    await controller.switchSource('s2');
    expect(controller.state.activeSourceId, 's2');
    expect(controller.globalSource.id, 's1');
  });

  test('keyword less than two chars skips backup probing', () async {
    final repository = _RecordingRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2')],
    );
    controller.search('一');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(repository.queriedSources, ['s1']);
  });

  test('a newer keyword result is not overwritten by an older one', () async {
    final repository = _DelayedMultiRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1')],
    );
    controller.search('旧');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    final old = repository.completions['s1:旧'];
    controller.search('新');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    final latest = repository.completions['s1:新'];
    latest!.complete(_page([Video(id: 'new', title: '新结果')], 1, 1));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    old!.complete(_page([Video(id: 'old', title: '旧结果')], 1, 1));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final active = controller.state.sources['s1'];
    expect(active!.items.single.title, '新结果');
    expect(active.loading, isFalse);
  });

  test('loads next page for the active source only', () async {
    final repository = _RecordingRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2')],
    );
    controller.search('连续剧');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    await Future<void>.delayed(const Duration(milliseconds: 350));
    await controller.loadMore();
    expect(repository.pagesQueried['s1:连续剧'], contains(2));
  });

  test('search results are cached within the session', () async {
    final repository = _RecordingRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2')],
    );
    controller.search('缓存');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    await Future<void>.delayed(const Duration(milliseconds: 350));
    final callsBefore = repository.calls['s1:缓存:1'] ?? 0;
    await controller.switchSource('s2');
    await controller.switchSource('s1');
    expect(repository.calls['s1:缓存:1'], callsBefore);
  });

  test('single source failure does not block other sources', () async {
    final repository = _FailingRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2')],
    );
    controller.search('影片');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    await Future<void>.delayed(const Duration(milliseconds: 350));
    final s1 = controller.state.sources['s1'];
    final s2 = controller.state.sources['s2'];
    expect(s1!.error, isNotNull);
    expect(s2!.items, isNotEmpty);
  });

  test(
    'refresh only refetches the active source and keeps backup cache',
    () async {
      final repository = _RecordingRepository();
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: _src('s1', '源1'),
        allSources: [_src('s1', '源1'), _src('s2', '源2'), _src('s3', '源3')],
      );
      controller.search('缓存');
      await Future<void>.delayed(const Duration(milliseconds: 620));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(repository.calls['s2:缓存:1'], 1);
      final backupItems = controller.state.sources['s2']!.items;
      expect(backupItems, isNotEmpty);

      await controller.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // 当前源重新请求，备用源不重新请求且缓存结果保留。
      expect(repository.calls['s1:缓存:1'], 2);
      expect(repository.calls['s2:缓存:1'], 1);
      expect(repository.calls['s3:缓存:1'], 1);
      expect(controller.state.sources['s2']!.items, backupItems);
    },
  );

  test('switching to a source with an in-flight probe waits for it '
      'without duplicate requests', () async {
    final repository = _DelayedMultiRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2')],
    );
    controller.search('影片');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    repository.completions['s1:影片']!.complete(
      _page([Video(id: 'a', title: '甲')], 1, 1),
    );
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(controller.state.sources['s2']!.loading, isTrue);

    await controller.switchSource('s2');
    expect(controller.state.activeSourceId, 's2');
    // 进行中的探测未被作废，也没有重复发请求。
    expect(repository.calls['s2:影片'], 1);

    repository.completions['s2:影片']!.complete(
      _page([Video(id: 'b', title: '乙')], 1, 1),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final s2 = controller.state.sources['s2']!;
    expect(s2.loading, isFalse);
    expect(s2.items.single.title, '乙');
  });

  test('an interrupted probe does not corrupt the new session '
      'and the source stays queryable', () async {
    final repository = _DelayedMultiRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2')],
    );
    controller.search('老电影');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    repository.completions['s1:老电影']!.complete(
      _page([Video(id: 'a', title: '旧')], 1, 1),
    );
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(controller.state.sources['s2']!.loading, isTrue);

    // 新关键词重置会话，旧探测完成时不得写入新会话。
    controller.search('新电影');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    repository.completions['s2:老电影']!.complete(
      _page([Video(id: 'x', title: '过时')], 1, 1),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(controller.state.sources['s2'], isNull);

    // 新会话的备用探测正常发起，源没有被卡死。
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(repository.calls['s2:新电影'], 1);
    repository.completions['s2:新电影']!.complete(
      _page([Video(id: 'y', title: '新')], 1, 1),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final s2 = controller.state.sources['s2']!;
    expect(s2.loading, isFalse);
    expect(s2.items.single.title, '新');
  });

  test('empty active result triggers backup probing immediately', () async {
    final repository = _RecordingRepository(items: const []);
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2')],
    );
    controller.search('测试');
    // 只等防抖的 600ms，不等 300ms 备用延迟：空结果应立即触发探测。
    await Future<void>.delayed(const Duration(milliseconds: 620));
    await Future<void>.delayed(Duration.zero);
    expect(repository.queriedSources, containsAll(<String>['s1', 's2']));
  });

  test('non-empty active result delays backup probing by 300ms', () async {
    final repository = _RecordingRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1'), _src('s2', '源2')],
    );
    controller.search('测试');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    await Future<void>.delayed(Duration.zero);
    expect(repository.queriedSources, ['s1']);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(repository.queriedSources, contains('s2'));
  });

  test('active source request times out and records an error', () async {
    final repository = _DelayedMultiRepository();
    final controller = MultiSourceSearchController(
      repository: repository,
      globalSource: _src('s1', '源1'),
      allSources: [_src('s1', '源1')],
      requestTimeout: const Duration(milliseconds: 100),
    );
    controller.search('测试');
    await Future<void>.delayed(const Duration(milliseconds: 620));
    expect(controller.state.sources['s1']!.loading, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final s1 = controller.state.sources['s1']!;
    expect(s1.loading, isFalse);
    expect(s1.error, isNotNull);
  });

  test(
    'shared search health cooling excludes automatic requests, manual retry remains available',
    () async {
      final repository = _RecordingRepository();
      final health = SourceHealthService();
      addTearDown(health.dispose);
      final source = _src('s2', '源2');
      for (var i = 0; i < 2; i++) {
        final operation = health.beginOperation(
          source,
          SourceCapability.search,
        );
        health.completeOperation(
          operation,
          SourceHealthOutcome.failure,
          reason: SourceFailureReason.timeout,
        );
      }
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: _src('s1', '源1'),
        allSources: [_src('s1', '源1'), source],
        health: health,
      );
      addTearDown(controller.dispose);
      controller.search('测试', immediate: true);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(repository.queriedSources, ['s1']);
      expect(controller.deferred, contains('s2'));
      await controller.searchSingleSource('s2');
      expect(repository.queriedSources, ['s1', 's2']);
      expect(controller.deferred, isNot(contains('s2')));

      controller.search('其他', immediate: true, sourceView: true);
      await Future<void>.delayed(Duration.zero);
      expect(repository.queriedSources, ['s1', 's2', 's1', 's2']);
      expect(controller.deferred, isEmpty);
    },
  );

  test(
    'aggregated refresh drops manual expansion and resets page cursors',
    () async {
      final repository = _RecordingRepository();
      final sources = List.generate(5, (i) => _src('s${i + 1}', '源${i + 1}'));
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: sources.first,
        allSources: sources,
      );
      addTearDown(controller.dispose);
      controller.search('测试', immediate: true);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await controller.searchSingleSource('s5');
      await controller.loadMoreAggregated();
      expect(controller.state.sources['s5']!.nextPage, 3);
      await controller.refreshAggregated();
      expect(controller.state.sources.keys, isNot(contains('s5')));
      expect(
        controller.state.sources.values.every((s) => s.nextPage == 2),
        true,
      );
    },
  );

  test(
    'failed page requires explicit retry and does not skip its cursor',
    () async {
      final repository = _PageFailureRepository();
      final source = _src('s1', '源1');
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: source,
        allSources: [source],
      );
      addTearDown(controller.dispose);
      controller.search('测试', immediate: true);
      await Future<void>.delayed(Duration.zero);
      await controller.loadMoreAggregated();
      expect(controller.state.sources['s1']!.nextPage, 2);
      await controller.loadMoreAggregated();
      expect(repository.pagesQueried['s1:测试'], [1, 2]);
      await controller.retrySource('s1');
      expect(repository.pagesQueried['s1:测试'], [1, 2, 2]);
      expect(controller.state.sources['s1']!.nextPage, 3);
      expect(controller.state.sources['s1']!.items.length, 2);
    },
  );

  test(
    'manual all-source expansion shares automatic concurrency slots',
    () async {
      final repository = _ConcurrentRepository();
      final sources = List.generate(6, (i) => _src('s${i + 1}', '源${i + 1}'));
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: sources.first,
        allSources: sources,
      );
      addTearDown(controller.dispose);
      controller.search('测试', immediate: true);
      await Future<void>.delayed(const Duration(milliseconds: 310));
      await controller.searchAllSources();
      expect(repository.peak, lessThanOrEqualTo(2));
      expect(repository.queriedSources.length, 6);
    },
  );

  test(
    'source refresh removes old projected members and pages while preserving other groups',
    () async {
      final repository = _RefreshProjectionRepository();
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: _src('s1', '源1'),
        allSources: [_src('s1', '源1'), _src('s2', '源2')],
      );
      addTearDown(controller.dispose);
      controller.search('影片', immediate: true);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await controller.loadMore();
      final shared = controller.groups.singleWhere(
        (group) => group.displayMember.title == '影片A',
      );
      final keep = controller.groups.singleWhere(
        (group) => group.displayMember.title == '保留影片',
      );
      final groupId = shared.groupId;
      final order = shared.firstSeenOrder;
      expect(shared.displayMemberId, 's1:a');
      expect(
        controller.groups.any((group) => group.displayMember.title == '旧分页'),
        true,
      );
      repository.refreshed = true;
      await controller.refresh();
      expect(controller.groups.map((group) => group.displayMember.title), [
        '影片A',
        '保留影片',
        '影片B',
      ]);
      expect(controller.groups.first, same(shared));
      expect(shared.groupId, groupId);
      expect(shared.firstSeenOrder, order);
      expect(shared.displayMemberId, 's2:a');
      expect(shared.members.map((video) => video.globalId), ['s2:a']);
      expect(controller.groups[1], same(keep));
      expect(controller.state.sources['s1']!.items.single.title, '影片B');
      expect(controller.state.sources['s1']!.nextPage, 2);
      expect(repository.calls['s2:影片:1'], 1);
    },
  );

  test(
    'automatic backups reserve one oldest eligible trial slot beside healthy sources',
    () async {
      SharedPreferences.setMockInitialValues({});
      var now = DateTime(2026, 10, 28);
      final health = SourceHealthService(clock: () => now);
      addTearDown(health.dispose);
      await health.ready;
      final sources = List.generate(6, (i) => _src('s${i + 1}', '源${i + 1}'));
      _seedTrial(health, sources[5]);
      now = now.add(const Duration(minutes: 1));
      _seedTrial(health, sources[4]);
      for (final source in sources.take(4)) {
        health.completeOperation(
          health.beginOperation(source, SourceCapability.search),
          SourceHealthOutcome.success,
        );
      }
      now = now.add(const Duration(minutes: 20));
      final repository = _RecordingRepository();
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: sources.first,
        allSources: sources,
        health: health,
      );
      addTearDown(controller.dispose);
      controller.search('影片', immediate: true);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(repository.queriedSources, ['s1', 's2', 's3', 's6']);
    },
  );

  test(
    'automatic backups use at most one expired trial even when all backups are trials',
    () async {
      SharedPreferences.setMockInitialValues({});
      var now = DateTime(2026, 10, 28);
      final health = SourceHealthService(clock: () => now);
      addTearDown(health.dispose);
      await health.ready;
      final sources = List.generate(4, (i) => _src('s${i + 1}', '源${i + 1}'));
      for (final source in sources.skip(1).toList().reversed) {
        _seedTrial(health, source);
        now = now.add(const Duration(minutes: 1));
      }
      now = now.add(const Duration(minutes: 20));
      final repository = _RecordingRepository();
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: sources.first,
        allSources: sources,
        health: health,
      );
      addTearDown(controller.dispose);
      controller.search('影片', immediate: true);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(repository.queriedSources, ['s1', 's4']);
    },
  );

  test(
    'automatic aggregate pagination admits only the oldest trial and explicit retries use the pending page',
    () async {
      SharedPreferences.setMockInitialValues({});
      var now = DateTime(2026, 10, 28);
      final health = SourceHealthService(clock: () => now);
      addTearDown(health.dispose);
      await health.ready;
      final sources = List.generate(4, (i) => _src('s${i + 1}', '源${i + 1}'));
      final repository = _RecordingRepository();
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: sources.first,
        allSources: sources,
        health: health,
      );
      addTearDown(controller.dispose);
      controller.search('影片', immediate: true);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      for (final source in sources.skip(1).toList().reversed) {
        _seedTrial(health, source);
        now = now.add(const Duration(minutes: 1));
      }
      now = now.add(const Duration(minutes: 20));
      await controller.loadMoreAggregated();
      expect(repository.pagesQueried['s1:影片'], [1, 2]);
      expect(repository.pagesQueried['s2:影片'], [1]);
      expect(repository.pagesQueried['s3:影片'], [1]);
      expect(repository.pagesQueried['s4:影片'], [1, 2]);
      expect(controller.deferred, containsAll(['s2', 's3']));
      await controller.retrySource('s2');
      await controller.retrySource('s3');
      expect(repository.pagesQueried['s2:影片'], [1, 2]);
      expect(repository.pagesQueried['s3:影片'], [1, 2]);
    },
  );

  test(
    'aggregate refresh treats anchor as manual and admits only one backup trial',
    () async {
      SharedPreferences.setMockInitialValues({});
      var now = DateTime(2026, 10, 28);
      final health = SourceHealthService(clock: () => now);
      addTearDown(health.dispose);
      await health.ready;
      final sources = List.generate(4, (i) => _src('s${i + 1}', '源${i + 1}'));
      final repository = _RecordingRepository();
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: sources.first,
        allSources: sources,
        health: health,
      );
      addTearDown(controller.dispose);
      controller.search('影片', immediate: true);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      for (final source in sources.reversed) {
        _seedTrial(health, source);
        now = now.add(const Duration(minutes: 1));
      }
      now = now.add(const Duration(minutes: 20));
      repository.queriedSources.clear();
      await controller.refreshAggregated();
      expect(repository.queriedSources, ['s1', 's4']);
      expect(controller.deferred, containsAll(['s2', 's3']));
    },
  );

  test('formatSourceCount degrades through total, page inference, 有结果', () {
    const base = SourceSearchState(queried: true);
    expect(formatSourceCount(null), '');
    expect(formatSourceCount(const SourceSearchState()), '');
    expect(formatSourceCount(base.copyWith(error: 'x')), '!');
    expect(formatSourceCount(base.copyWith(total: 24)), '24');
    expect(formatSourceCount(base), '0');
    expect(
      formatSourceCount(
        base.copyWith(
          items: [Video(id: '1', title: '一')],
          hasMore: true,
        ),
      ),
      '1+',
    );
    expect(
      formatSourceCount(
        base.copyWith(
          items: [Video(id: '1', title: '一')],
          hasMore: false,
        ),
      ),
      '有结果',
    );
  });
}

VideoPage _page(List<Video> items, int page, int pageCount, {int? total}) =>
    VideoPage(items: items, page: page, pageCount: pageCount, total: total);

class _RecordingRepository implements VideoRepository {
  _RecordingRepository({List<Video>? items}) : _items = items;

  final List<Video>? _items;
  final List<String> queriedSources = [];
  final Map<String, List<int>> pagesQueried = {};
  final Map<String, int> calls = {};

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    queriedSources.add(source.id);
    pagesQueried
        .putIfAbsent('${source.id}:${keyword ?? ''}', () => [])
        .add(page);
    final key = '${source.id}:${keyword ?? ''}:$page';
    calls[key] = (calls[key] ?? 0) + 1;
    final items =
        _items ??
        [Video(id: '${source.id}-$page', title: '${source.name}-$page')];
    return _page(items, page, 3, total: _items == null ? 25 : null);
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => Video(id: ref.sourceVideoId, title: ref.sourceVideoId);
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => Video(id: ref.sourceVideoId, title: ref.sourceVideoId);
}

class _DelayedMultiRepository implements VideoRepository {
  final Map<String, Completer<VideoPage>> completions = {};
  final Map<String, int> calls = {};

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) {
    final key = '${source.id}:${keyword ?? ''}';
    calls[key] = (calls[key] ?? 0) + 1;
    final completer = Completer<VideoPage>();
    completions[key] = completer;
    return completer.future;
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => throw UnimplementedError();
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => throw UnimplementedError();
}

class _PageFailureRepository extends _RecordingRepository {
  bool failed = false;
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    final result = await super.fetchPage(
      source,
      page: page,
      categoryId: categoryId,
      keyword: keyword,
    );
    if (page == 2 && !failed) {
      failed = true;
      throw TimeoutException('page failed');
    }
    return result;
  }
}

class _ConcurrentRepository extends _RecordingRepository {
  int running = 0, peak = 0;
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    running++;
    if (running > peak) peak = running;
    await Future<void>.delayed(const Duration(milliseconds: 350));
    running--;
    return super.fetchPage(
      source,
      page: page,
      categoryId: categoryId,
      keyword: keyword,
    );
  }
}

class _FailingRepository implements VideoRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    if (source.id == 's1') throw const VideoDataException('源1失败');
    return _page([Video(id: 's2', title: '源2结果')], 1, 1);
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => throw UnimplementedError();
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => throw UnimplementedError();
}

void _seedTrial(SourceHealthService health, VodSource source) {
  for (var i = 0; i < 2; i++) {
    health.completeOperation(
      health.beginOperation(source, SourceCapability.search),
      SourceHealthOutcome.failure,
      reason: SourceFailureReason.timeout,
    );
  }
}

class _RefreshProjectionRepository extends _RecordingRepository {
  bool refreshed = false;
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    await super.fetchPage(
      source,
      page: page,
      categoryId: categoryId,
      keyword: keyword,
    );
    Video movie(String id, String title) => Video(
      id: id,
      sourceId: source.id,
      title: title,
      year: '2019',
      category: '电影',
    );
    return _page(
      source.id == 's2'
          ? [movie('a', '影片A'), movie('keep', '保留影片')]
          : refreshed
          ? [movie('a', '影片B')]
          : page == 1
          ? [movie('a', '影片A'), movie('old', '旧影片')]
          : [movie('page', '旧分页')],
      page,
      2,
    );
  }
}

class _EquivalentSeasonRepository extends _RecordingRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    await super.fetchPage(
      source,
      page: page,
      categoryId: categoryId,
      keyword: keyword,
    );
    final titles = {'s1': '现在就出发第四季', 's2': '现在就出发第4季', 's3': '现在就出发 Season 4'};
    return _page(
      [
        Video(
          id: 'v',
          sourceId: source.id,
          title: titles[source.id]!,
          year: '2026',
          category: '综艺',
        ),
      ],
      page,
      1,
    );
  }
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/adapters/mac_cms_v10_adapter.dart';
import 'package:jive/data/vod_source/adapters/syncnext_plugin_adapter.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/source_switch_failure.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/detail/detail_source_controller.dart';

VodSource _src(String id, String name) => VodSource(
  id: id,
  name: name,
  baseUri: Uri.parse('https://$id.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
  search: true,
);

Video _video(
  String sourceId,
  String id,
  String title, {
  List<Episode> episodes = const [],
}) => Video(id: id, title: title, sourceId: sourceId, episodes: episodes);

void main() {
  final registry = VodSourceRegistry([
    _src('s1', '源1'),
    _src('s2', '源2'),
    _src('s3', '源3'),
    _src('s4', '源4'),
    _src('s5', '源5'),
  ], const {});

  final backup = registry.findById('s2')!;
  const original = Video(
    id: '1',
    title: '剧名 第二季',
    sourceId: 's1',
    episodes: [Episode(id: '1', name: '第1集（下）', url: 'https://a/lower.mp4')],
  );

  group('Syncnext', () {
    final plugin = VodSource(
      id: 'plugin',
      name: '插件源',
      baseUri: Uri.parse('https://plugin.example.com'),
      adapterType: SyncnextPluginAdapter.adapterTypeName,
      pluginConfigUri: Uri.parse('https://plugin.example.com/config.json'),
    );
    final sources = VodSourceRegistry([
      registry.findById('s1')!,
      plugin,
    ], const {});

    test(
      'automatic recovery skips both search and a cached manual hit',
      () async {
        final repository = _GatedRepository();
        final detail = _video(
          plugin.id,
          '1',
          original.title,
          episodes: original.episodes,
        );
        repository.details[plugin.id] = Completer<Video>()..complete(detail);
        final controller = DetailSourceController(
          repository: repository,
          registry: sources,
          initialVideo: original,
        );
        addTearDown(controller.dispose);
        Future<Video?> recover() => controller.recoveryCandidate(
          plugin,
          current: () => true,
          abort: Completer<void>().future,
        );
        expect(controller.switchSources, contains(plugin));
        expect(await recover(), isNull);
        expect(repository.searchCount, isEmpty);
        expect(repository.resolutionCount, isEmpty);

        await controller.retryDetection(plugin.id);
        expect(repository.searchCount[plugin.id], 1);
        expect(
          controller.stateFor(plugin.id)!.status,
          DetailSourceStatus.hasResource,
        );
        expect(await recover(), isNull);
        expect(repository.resolutionCount, isEmpty);
        expect(repository.searchCount[plugin.id], 1);
        expect(await controller.switchSource(plugin.id), isTrue);
        expect(repository.resolutionCount[plugin.id], 1);
      },
    );

    const ref = 'https://plugin.example.com/voddetail/99.html';
    const summary = Video(id: ref, title: '剧名 第二季', sourceId: 'plugin');
    final placeholder = _video(
      plugin.id,
      ref,
      '99',
      episodes: original.episodes,
    );
    for (final (reason, candidate, detail) in [
      ('wrong summary', summary.copyWith(title: '剧名 第一季'), placeholder),
      ('real title', summary, placeholder.copyWith(title: '剧名 第一季')),
      ('unrelated number', summary, placeholder.copyWith(title: '100')),
      ('season in remarks', summary, placeholder.copyWith(remarks: '第一季')),
      (
        'different ref',
        summary,
        _video(plugin.id, '100', '100', episodes: original.episodes),
      ),
    ]) {
      test('manual switching rejects a conflict: $reason', () async {
        final repository = _GatedRepository();
        repository.details[plugin.id] = Completer<Video>()..complete(detail);
        final prepared = <Video>[];
        final controller = DetailSourceController(
          repository: repository,
          registry: sources,
          initialVideo: original,
          prepareSwitch: (video) async => prepared.add(video),
        );
        addTearDown(controller.dispose);
        expect(
          await controller.switchSource(plugin.id, candidate: candidate),
          isFalse,
        );
        expect(prepared, isEmpty);
        expect(controller.activeVideo, same(original));
        expect(
          controller.stateFor(plugin.id)!.status,
          DetailSourceStatus.ambiguous,
        );
      });
    }
  });

  test(
    'a rejected season stays unavailable during manual takeover and episode reset',
    () async {
      final repository = _GatedRepository();
      final prepared = <Video>[];
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: original,
        prepareSwitch: (detail) async => prepared.add(detail),
      );
      addTearDown(controller.dispose);
      final found = controller.recoveryCandidate(
        backup,
        current: () => true,
        abort: Completer<void>().future,
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.stateFor('s2')?.status,
        isNot(DetailSourceStatus.hasResource),
      );
      repository.details['s2']!.complete(
        _video('s2', '1', '剧名 第一季', episodes: original.episodes),
      );
      expect(await found, isNull);
      controller.resetEpisodeFailures();
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.ambiguous);
      expect(controller.stateFor('s2')!.candidates, isEmpty);
      expect(controller.stateFor('s2')!.detail, isNull);
      expect(await controller.switchSource('s2'), isFalse);
      expect(prepared, isEmpty);
      expect(controller.activeVideo, same(original));
      expect(controller.stateFor('s2')!.candidates, isEmpty);
    },
  );

  test(
    'manual preparation rechecks an already detected candidate against the active video',
    () async {
      final repository = _GatedRepository();
      final prepared = <Video>[];
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: original,
        prepareSwitch: (detail) async => prepared.add(detail),
      );
      addTearDown(controller.dispose);
      await controller.retryDetection('s2');
      final candidate = controller.stateFor('s2')!.candidates.single;
      final switching = controller.switchSource('s2', candidate: candidate);
      repository.details['s2']!.complete(candidate.copyWith(remarks: '第一季'));
      expect(await switching, isFalse);
      expect(prepared, isEmpty);
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.ambiguous);
      expect(controller.stateFor('s2')!.candidates, isEmpty);
    },
  );

  test(
    'a manual variety pick can confirm a season omitted by the original listing',
    () async {
      final repository = _GatedRepository();
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: original.copyWith(title: '节目', category: '综艺'),
      );
      addTearDown(controller.dispose);
      const candidate = Video(
        id: '1',
        title: '节目 第二季',
        category: '综艺',
        sourceId: 's2',
      );
      final switching = controller.switchSource('s2', candidate: candidate);
      repository.details['s2']!.complete(
        candidate.copyWith(episodes: original.episodes),
      );
      expect(await switching, isTrue);
      expect(controller.activeVideo.title, '节目 第二季');
    },
  );

  test(
    'variety fallback cannot contradict a season in the original metadata',
    () async {
      final repository = _GatedRepository();
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: original.copyWith(
          title: '节目',
          category: '综艺',
          remarks: '第二季',
        ),
      );
      addTearDown(controller.dispose);
      const candidate = Video(
        id: '1',
        title: '节目 第一季',
        category: '综艺',
        sourceId: 's2',
      );
      final switching = controller.switchSource('s2', candidate: candidate);
      repository.details['s2']!.complete(
        candidate.copyWith(episodes: original.episodes),
      );
      expect(await switching, isFalse);
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.ambiguous);
      expect(controller.activeSourceId, 's1');
    },
  );

  test(
    'a different video ref with the same title cannot reach preparation',
    () async {
      final repository = _GatedRepository();
      final prepared = <Video>[];
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: original,
        prepareSwitch: (detail) async => prepared.add(detail),
      );
      addTearDown(controller.dispose);
      final switching = controller.switchSource(
        's2',
        candidate: _video('s2', '1', original.title),
      );
      repository.details['s2']!.complete(
        _video('s2', '2', original.title, episodes: original.episodes),
      );
      expect(await switching, isFalse);
      expect(prepared, isEmpty);
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.ambiguous);
    },
  );

  test(
    'only a validated recovery hit can be reused by the manual picker',
    () async {
      final repository = _GatedRepository();
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: original,
      );
      addTearDown(controller.dispose);
      final found = controller.recoveryCandidate(
        backup,
        current: () => true,
        abort: Completer<void>().future,
      );
      await Future<void>.delayed(Duration.zero);
      final validated = _video(
        's2',
        '1',
        '剧名 第2季',
        episodes: original.episodes,
      );
      repository.details['s2']!.complete(validated);
      expect(await found, same(validated));
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.hasResource);
      expect(controller.activeVideo, same(original));
      expect(await controller.switchSource('s2'), isTrue);
      expect(repository.searchCount['s2'], 1);
      expect(controller.activeVideo, same(validated));
    },
  );

  test(
    'cancelling automatic resolution makes a late 403 neutral for both capabilities',
    () async {
      final entered = Completer<void>();
      final abort = Completer<void>();
      final response = Completer<http.Response>();
      final client = MockClient((request) async {
        if (request.url.queryParameters.containsKey('ids')) {
          entered.complete();
          return response.future;
        }
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 1,
              'list': [
                {'vod_id': '1', 'vod_name': original.title},
              ],
            }),
          ),
          200,
        );
      });
      final service = SourceHealthService();
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => MacCmsV10Adapter(client),
        healthService: service,
      );
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: original,
      );
      addTearDown(() {
        controller.dispose();
        repository.dispose();
        service.dispose();
        client.close();
      });
      final lookup = controller.recoveryCandidate(
        backup,
        current: () => !abort.isCompleted,
        abort: abort.future,
      );
      await entered.future.timeout(const Duration(seconds: 3));
      abort.complete();
      response.complete(http.Response('denied', 403));
      expect(await lookup, isNull);
      await Future<void>.delayed(Duration.zero);
      for (final capability in [
        SourceCapability.detail,
        SourceCapability.resolve,
      ]) {
        final state = service.stateFor(backup, capability);
        expect(state.status, SourceHealthStatus.unknown);
        expect(state.lastManualUse, isNull);
        expect(state.samples.single.automatic, isTrue);
        expect(state.samples.single.outcome, SourceHealthOutcome.neutral);
        expect(state.samples.single.reason, SourceFailureReason.cancelled);
      }
      expect(
        controller.stateFor('s2')?.status,
        isNot(DetailSourceStatus.hasResource),
      );
    },
  );

  test('initial state has only the active source, no auto detection', () {
    final controller = DetailSourceController(
      repository: _DetailRepository(),
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
    );
    expect(controller.activeSourceId, 's1');
    expect(controller.sourceStates, hasLength(1));
    expect(
      controller.sourceStates.first.status,
      DetailSourceStatus.notDetected,
    );
  });

  test('detectOtherSources probes at most three backups', () async {
    final repository = _RecordingDetailRepository();
    final controller = DetailSourceController(
      repository: repository,
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
    );
    await controller.detectOtherSources();
    final searched = repository.searchedSources;
    expect(searched, isNot(contains('s1')));
    expect(searched.length, 3);
    expect(searched, isNot(contains('s5')));
  });

  test(
    'detecting all sources explicitly probes every searchable backup',
    () async {
      final repository = _RecordingDetailRepository();
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      await controller.detectOtherSources(all: true);
      expect(repository.searchedSources, containsAll(['s2', 's3', 's4', 's5']));
    },
  );

  test('marking the initial detail sets the active source as loaded', () {
    final controller = DetailSourceController(
      repository: _DetailRepository(),
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
    );
    final detail = _video(
      's1',
      '1',
      '测试影片',
      episodes: [Episode(id: '1', name: '第1集', url: 'https://a/1')],
    );
    controller.markActiveLoaded(detail);
    expect(controller.stateFor('s1')!.status, DetailSourceStatus.loaded);
    expect(controller.stateFor('s1')!.episodeCount, 1);
  });

  test(
    'sources with matches report hasResource without changing active',
    () async {
      final repository = _RecordingDetailRepository();
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      await controller.detectOtherSources();
      expect(controller.activeSourceId, 's1');
      final s2 = controller.stateFor('s2');
      expect(s2!.status, DetailSourceStatus.hasResource);
      expect(s2.candidates, isNotEmpty);
    },
  );

  test(
    'loading candidate detail switches the active video atomically',
    () async {
      final controller = DetailSourceController(
        repository: _DetailRepository(),
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      await controller.detectOtherSources();
      final s2 = controller.stateFor('s2');
      await controller.loadCandidateDetail('s2', s2!.candidates.first);
      expect(controller.activeVideo.sourceId, 's2');
      expect(controller.activeVideo.title, '测试影片 HD');
      expect(controller.activeVideo.episodes, hasLength(2));
    },
  );

  test('failed candidate load keeps the current detail intact', () async {
    final controller = DetailSourceController(
      repository: _FailingDetailRepository(),
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
    );
    await controller.detectOtherSources();
    final s2 = controller.stateFor('s2');
    await controller.loadCandidateDetail('s2', s2!.candidates.first);
    expect(controller.activeVideo.sourceId, 's1');
    expect(controller.activeVideo.title, '测试影片');
    expect(controller.stateFor('s2')!.status, DetailSourceStatus.failed);
  });

  test(
    'candidate without playable episodes keeps the current detail',
    () async {
      final controller = DetailSourceController(
        repository: _UnplayableDetailRepository(),
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      await controller.detectOtherSources();
      final s2 = controller.stateFor('s2');
      await controller.loadCandidateDetail('s2', s2!.candidates.first);
      expect(controller.activeVideo.sourceId, 's1');
      expect(controller.activeVideo.title, '测试影片');
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.failed);
    },
  );

  test('an interrupted detection resets the detecting state', () async {
    final repository = _BlockingSearchRepository();
    final controller = DetailSourceController(
      repository: repository,
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
    );
    final pending = controller.retryDetection('s2');
    expect(controller.stateFor('s2')!.status, DetailSourceStatus.detecting);
    await controller.retryDetection('s3');
    expect(controller.stateFor('s2')!.status, DetailSourceStatus.notDetected);
    repository.firstCall.complete(
      const VideoPage(items: [], page: 1, pageCount: 1),
    );
    await pending;
    expect(controller.stateFor('s2')!.status, DetailSourceStatus.notDetected);
  });

  test('one tap searches and resolves an undetected source', () async {
    final controller = DetailSourceController(
      repository: _DetailRepository(),
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
    );
    expect(await controller.switchSource('s2'), isTrue);
    expect(controller.activeSourceId, 's2');
    expect(controller.switching, isFalse);
  });

  test(
    'latest source wins even if an earlier resolution finishes later',
    () async {
      final repository = _GatedRepository();
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      final first = controller.switchSource('s2');
      await Future<void>.delayed(Duration.zero);
      final repeated = controller.switchSource('s2');
      expect(identical(first, repeated), isTrue);
      final second = controller.switchSource('s3');
      await Future<void>.delayed(Duration.zero);
      repository.details['s3']!.complete(_video('s3', '1', '测试影片'));
      expect(await second, isTrue);
      repository.details['s2']!.complete(_video('s2', '1', '测试影片'));
      expect(await first, isFalse);
      expect(controller.activeSourceId, 's3');
      expect(controller.switching, isFalse);
    },
  );

  test(
    'bulk detection runs three sources and stops before dispatching the fourth',
    () async {
      final repository = _GatedRepository(blockSearch: true);
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      final work = controller.detectOtherSources(all: true);
      expect(repository.searches.keys, orderedEquals(['s2', 's3', 's4']));
      expect(controller.detectionProgress.value.total, 4);
      controller.stopDetection();
      for (final gate in repository.searches.values) {
        gate.complete(const VideoPage(items: [], page: 1, pageCount: 1));
      }
      await work;
      expect(repository.searches, isNot(contains('s5')));
      expect(controller.detectionProgress.value.running, isFalse);
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.notDetected);
      expect(controller.activeSourceId, 's1');
    },
  );

  test(
    'manual switch reuses a bulk search without allowing batch to change active',
    () async {
      final repository = _GatedRepository(blockSearch: true);
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      final batch = controller.detectOtherSources(all: true);
      final switching = controller.switchSource('s2');
      repository.searches['s2']!.complete(
        VideoPage(items: [_video('s2', '1', '测试影片')], page: 1, pageCount: 1),
      );
      await Future<void>.delayed(Duration.zero);
      repository.details['s2']!.complete(_video('s2', '1', '测试影片'));
      expect(await switching, isTrue);
      for (final id in ['s3', 's4']) {
        repository.searches[id]!.complete(
          const VideoPage(items: [], page: 1, pageCount: 1),
        );
      }
      await batch;
      expect(controller.activeSourceId, 's2');
      expect(repository.searchCount['s2'], 1);
      expect(repository.searches, isNot(contains('s5')));
    },
  );

  test('stopping and resuming retains completed detections', () async {
    final repository = _GatedRepository(blockSearch: true);
    final controller = DetailSourceController(
      repository: repository,
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
    );
    final first = controller.detectOtherSources(all: true);
    repository.searches['s2']!.complete(
      VideoPage(items: [_video('s2', '1', '测试影片')], page: 1, pageCount: 1),
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.detectionProgress.value.completed, 1);
    controller.stopDetection();
    for (final id in ['s3', 's4', 's5']) {
      repository.searches[id]!.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
    }
    await first;
    repository.searches.clear();
    final second = controller.detectOtherSources(all: true);
    expect(repository.searches.keys, orderedEquals(['s3', 's4', 's5']));
    for (final gate in repository.searches.values) {
      gate.complete(const VideoPage(items: [], page: 1, pageCount: 1));
    }
    await second;
    expect(controller.detectionProgress.value.completed, 4);
    expect(controller.detectionProgress.value.running, isFalse);
    expect(repository.searchCount['s2'], 1);
    expect(controller.activeSourceId, 's1');
  });

  test('selecting the active source cancels a pending switch', () async {
    final repository = _GatedRepository();
    final initial = _video('s1', '1', '测试影片');
    final controller = DetailSourceController(
      repository: repository,
      registry: registry,
      initialVideo: initial,
    );
    final first = controller.switchSource('s2');
    await Future<void>.delayed(Duration.zero);
    expect(await controller.switchSource('s1'), isTrue);
    repository.details['s2']!.complete(_video('s2', '1', '测试影片'));
    expect(await first, isFalse);
    expect(controller.activeVideo, same(initial));
    expect(controller.switching, isFalse);
  });

  test('disposal discards an in-flight switch', () async {
    final repository = _GatedRepository();
    final controller = DetailSourceController(
      repository: repository,
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
    );
    final first = controller.switchSource('s2');
    await Future<void>.delayed(Duration.zero);
    controller.dispose();
    repository.details['s2']!.complete(_video('s2', '1', '测试影片'));
    expect(await first, isFalse);
    expect(controller.activeSourceId, 's1');
  });

  test(
    'returning to a pending source reuses its playback resolution',
    () async {
      final repository = _GatedRepository();
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      final firstA = controller.switchSource('s2');
      await Future<void>.delayed(Duration.zero);
      final sourceB = controller.switchSource('s3');
      await Future<void>.delayed(Duration.zero);
      final latestA = controller.switchSource('s2');
      await Future<void>.delayed(Duration.zero);
      repository.details['s2']!.complete(_video('s2', '1', '测试影片'));
      repository.details['s3']!.complete(_video('s3', '1', '测试影片'));
      expect(await firstA, isFalse);
      expect(await sourceB, isFalse);
      expect(await latestA, isTrue);
      expect(controller.activeSourceId, 's2');
      expect(repository.resolutionCount['s2'], 1);
    },
  );

  test(
    'source is committed only after playback preparation succeeds',
    () async {
      final gate = Completer<void>();
      final controller = DetailSourceController(
        repository: _DetailRepository(),
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
        prepareSwitch: (_) => gate.future,
      );
      final work = controller.switchSource('s2');
      await Future<void>.delayed(Duration.zero);
      expect(controller.activeSourceId, 's1');
      gate.complete();
      expect(await work, isTrue);
      expect(controller.activeSourceId, 's2');
    },
  );

  test('cancelled or failed preparation preserves the active source', () async {
    final gate = Completer<void>();
    final controller = DetailSourceController(
      repository: _DetailRepository(),
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
      prepareSwitch: (_) => gate.future,
    );
    final work = controller.switchSource('s2');
    await Future<void>.delayed(Duration.zero);
    controller.cancelSwitch();
    gate.complete();
    expect(await work, isFalse);
    expect(controller.activeSourceId, 's1');
    expect(controller.switching, isFalse);
    final failed = DetailSourceController(
      repository: _DetailRepository(),
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
      prepareSwitch: (_) async => throw StateError('缺少当前集'),
    );
    expect(await failed.switchSource('s2'), isFalse);
    expect(failed.activeSourceId, 's1');
    expect(failed.stateFor('s2')!.error, contains('缺少当前集'));
  });

  test(
    'all detected non-resource results enter the tail and recovery removes them',
    () async {
      final repository = _AvailabilityRepository();
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      await controller.retryDetection('s2');
      await controller.retryDetection('s3');
      await controller.retryDetection('s2');
      expect(controller.unavailableSourceIds.value, ['s2', 's3']);
      repository.found = true;
      await controller.retryDetection('s2');
      expect(controller.unavailableSourceIds.value, ['s3']);
      await controller.retryDetection('s4');
      expect(controller.stateFor('s4')!.status, DetailSourceStatus.ambiguous);
      await controller.retryDetection('s5');
      expect(controller.stateFor('s5')!.status, DetailSourceStatus.failed);
      expect(controller.unavailableSourceIds.value, ['s3', 's4', 's5']);
    },
  );

  test(
    'typed missing and ambiguous episode results both enter the tail',
    () async {
      var ambiguous = false;
      final controller = DetailSourceController(
        repository: _DetailRepository(),
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
        prepareSwitch: (_) async {
          throw SourceSwitchFailure(
            ambiguous
                ? SourceSwitchFailureReason.ambiguousEpisode
                : SourceSwitchFailureReason.missingEpisode,
            '同集匹配失败',
          );
        },
      );
      expect(await controller.switchSource('s2'), isFalse);
      expect(
        controller.stateFor('s2')!.status,
        DetailSourceStatus.missingEpisode,
      );
      expect(controller.unavailableSourceIds.value, ['s2']);
      controller.resetEpisodeFailures();
      expect(controller.unavailableSourceIds.value, isEmpty);
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.hasResource);
      ambiguous = true;
      expect(await controller.switchSource('s3'), isFalse);
      expect(controller.stateFor('s3')!.status, DetailSourceStatus.ambiguous);
      expect(controller.unavailableSourceIds.value, ['s3']);
    },
  );

  test(
    'episode reset clears a missing source originally loaded without search candidates',
    () async {
      final initial = _video('s1', '1', '测试影片');
      final controller = DetailSourceController(
        repository: _DetailRepository(),
        registry: registry,
        initialVideo: initial,
        prepareSwitch: (video) async {
          if (video.sourceId == 's1') {
            throw const SourceSwitchFailure(
              SourceSwitchFailureReason.missingEpisode,
              '缺少当前集',
            );
          }
        },
      );
      controller.markActiveLoaded(initial);
      expect(await controller.switchSource('s2'), isTrue);
      expect(await controller.switchSource('s1'), isFalse);
      expect(controller.stateFor('s1')!.candidates, isEmpty);
      expect(controller.unavailableSourceIds.value, ['s1']);
      controller.resetEpisodeFailures();
      expect(controller.unavailableSourceIds.value, isEmpty);
    },
  );

  test('findEpisodeByName matches by name then by episode number', () {
    final controller = DetailSourceController(
      repository: _DetailRepository(),
      registry: registry,
      initialVideo: _video(
        's1',
        '1',
        '连续剧',
        episodes: [
          Episode(id: '1', name: '第1集', url: 'https://a/1'),
          Episode(id: '2', name: '第2集', url: 'https://a/2'),
          Episode(id: '3', name: '第3集', url: 'https://a/3'),
        ],
      ),
    );
    expect(controller.findEpisodeByName('第2集'), 1);
    expect(controller.findEpisodeByName('第二集'), isNull);
    expect(controller.findEpisodeByName('第4集'), isNull);
  });

  test(
    'detail source switching keeps the unique full segment or reports it missing',
    () {
      final controller = DetailSourceController(
        repository: _DetailRepository(),
        registry: registry,
        initialVideo: original.copyWith(
          episodes: const [
            Episode(id: '1', name: '第1集（上）', url: ''),
            Episode(id: '1', name: '第1集（下）', url: ''),
            Episode(id: '2', name: '第02集', url: ''),
          ],
        ),
      );
      addTearDown(controller.dispose);
      expect(controller.findEpisodeByName('第1集 (下)'), 1);
      expect(controller.findEpisodeByName('第1集（中）'), isNull);
      expect(controller.findEpisodeByName('第1集'), isNull);
      expect(controller.findEpisodeByName('第2集'), 2);
    },
  );

  test(
    'stale retryDetection result does not overwrite a newer round',
    () async {
      final repository = _BlockingSearchRepository();
      final controller = DetailSourceController(
        repository: repository,
        registry: registry,
        initialVideo: _video('s1', '1', '测试影片'),
      );
      final first = controller.retryDetection('s2');
      final second = controller.retryDetection('s2');
      await second;
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.hasResource);
      repository.firstCall.complete(
        const VideoPage(items: [], page: 1, pageCount: 1),
      );
      await first;
      expect(controller.stateFor('s2')!.status, DetailSourceStatus.hasResource);
    },
  );

  test('a repeated candidate load shares the pending operation', () async {
    final repository = _SlowDetailRepository();
    final controller = DetailSourceController(
      repository: repository,
      registry: registry,
      initialVideo: _video('s1', '1', '测试影片'),
    );
    await controller.detectOtherSources();
    final candidate = controller.stateFor('s2')!.candidates.first;
    final first = controller.loadCandidateDetail('s2', candidate);
    final second = controller.loadCandidateDetail('s2', candidate);
    repository.release.complete();
    await second;
    await first;
    expect(repository.detailRequests, 1);
    expect(controller.activeVideo.sourceId, 's2');
  });

  test('strict matching returns only the best unambiguous candidate', () async {
    final controller = DetailSourceController(
      repository: _MetadataSearchRepository(),
      registry: registry,
      initialVideo: const Video(
        id: '1',
        title: '测试影片',
        sourceId: 's1',
        year: '2020',
        actors: '张三,王五',
        director: '李四',
      ),
    );
    await controller.detectOtherSources();
    final candidates = controller.stateFor('s2')!.candidates;
    expect(candidates, hasLength(1));
    expect(candidates.first.id, 'meta');
  });

  test(
    'equally scored different candidates are treated as ambiguous',
    () async {
      final episodes36 = List.generate(
        36,
        (i) => Episode(id: '${i + 1}', name: '第${i + 1}集', url: 'https://a/$i'),
      );
      final controller = DetailSourceController(
        repository: _EpisodeCountSearchRepository(),
        registry: registry,
        initialVideo: _video('s1', '1', '连续剧', episodes: episodes36),
      );
      await controller.detectOtherSources();
      final state = controller.stateFor('s2')!;
      expect(state.status, DetailSourceStatus.ambiguous);
      expect(state.candidates, isEmpty);
    },
  );
}

class _DetailRepository implements VideoRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => VideoPage(
    items: [_video(source.id, '1', keyword!)],
    page: 1,
    pageCount: 1,
  );

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    return _video(
      source.id,
      ref.sourceVideoId,
      '测试影片 HD',
      episodes: [
        Episode(id: '1', name: '第1集', url: 'https://a/1'),
        Episode(id: '2', name: '第2集', url: 'https://a/2'),
      ],
    );
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

class _RecordingDetailRepository implements VideoRepository {
  final List<String> searchedSources = [];

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    searchedSources.add(source.id);
    if (source.id == 's1') {
      return const VideoPage(items: [], page: 1, pageCount: 1);
    }
    return VideoPage(
      items: [_video(source.id, '1', keyword!)],
      page: 1,
      pageCount: 1,
    );
  }

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => _video(source.id, ref.sourceVideoId, '${source.name}影片');

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

class _FailingDetailRepository implements VideoRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => VideoPage(
    items: [_video(source.id, '1', keyword!)],
    page: 1,
    pageCount: 1,
  );

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => throw const VideoDataException('详情加载失败');

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

/// fetchDetail 能返回详情，但 resolvePlayback 校验播放地址时失败，
/// 模拟“只有集名、没有可用播放地址”的来源。
class _UnplayableDetailRepository implements VideoRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => VideoPage(
    items: [_video(source.id, '1', keyword!)],
    page: 1,
    pageCount: 1,
  );

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => _video(source.id, ref.sourceVideoId, '${source.name}影片');

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => throw const VideoDataException('该视频暂时没有可用播放地址');
}

class _BlockingSearchRepository implements VideoRepository {
  final Completer<VideoPage> firstCall = Completer<VideoPage>();
  var _s2Calls = 0;

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) {
    if (source.id == 's2') {
      _s2Calls++;
      if (_s2Calls == 1) return firstCall.future;
      return Future.value(
        VideoPage(items: [_video('s2', '2', keyword!)], page: 1, pageCount: 1),
      );
    }
    return Future.value(const VideoPage(items: [], page: 1, pageCount: 1));
  }

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => _video(source.id, ref.sourceVideoId, '${source.name}影片');

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

class _SlowDetailRepository implements VideoRepository {
  final Completer<void> release = Completer<void>();
  var detailRequests = 0;

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async =>
      VideoPage(items: [_video(source.id, '9', '测试影片')], page: 1, pageCount: 1);

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    detailRequests++;
    await release.future;
    return _video(source.id, ref.sourceVideoId, '测试影片 HD');
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

class _MetadataSearchRepository implements VideoRepository {
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => VideoPage(
    items: [
      Video(id: 'plain', title: '测试影片', sourceId: source.id),
      Video(
        id: 'meta',
        title: '测试影片',
        sourceId: source.id,
        year: '2020',
        actors: '张三',
        director: '李四',
      ),
    ],
    page: 1,
    pageCount: 1,
  );

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => _video(source.id, ref.sourceVideoId, '${source.name}影片');

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

class _EpisodeCountSearchRepository implements VideoRepository {
  List<Episode> _episodes(int count) => List.generate(
    count,
    (i) => Episode(id: '${i + 1}', name: '第${i + 1}集', url: 'https://b/$i'),
  );

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => VideoPage(
    items: [
      Video(
        id: 'few',
        title: '连续剧',
        sourceId: source.id,
        episodes: _episodes(2),
      ),
      Video(
        id: 'same',
        title: '连续剧',
        sourceId: source.id,
        episodes: _episodes(36),
      ),
    ],
    page: 1,
    pageCount: 1,
  );

  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => _video(source.id, ref.sourceVideoId, '${source.name}影片');

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
}

class _GatedRepository extends _DetailRepository {
  _GatedRepository({this.blockSearch = false});
  final bool blockSearch;
  final searches = <String, Completer<VideoPage>>{};
  final searchCount = <String, int>{};
  final details = <String, Completer<Video>>{};
  final resolutionCount = <String, int>{};

  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) {
    searchCount.update(source.id, (n) => n + 1, ifAbsent: () => 1);
    if (!blockSearch) {
      return super.fetchPage(
        source,
        page: page,
        categoryId: categoryId,
        keyword: keyword,
      );
    }
    return searches.putIfAbsent(source.id, Completer<VideoPage>.new).future;
  }

  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) {
    resolutionCount.update(source.id, (n) => n + 1, ifAbsent: () => 1);
    return details.putIfAbsent(source.id, Completer<Video>.new).future;
  }
}

class _AvailabilityRepository extends _DetailRepository {
  bool found = false;
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    if (source.id == 's5') throw const VideoDataException('网络失败');
    return VideoPage(
      items: source.id == 's4'
          ? [_video('s4', '1', keyword!), _video('s4', '2', keyword)]
          : found
          ? [_video(source.id, '1', keyword!)]
          : [],
      page: 1,
      pageCount: 1,
    );
  }
}

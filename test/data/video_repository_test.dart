import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/vod_source/adapters/age_adapter.dart';
import 'package:jive/data/vod_source/adapters/mac_cms_v10_adapter.dart';
import 'package:jive/data/vod_source/adapters/olevod_adapter.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/video_detail_cache.dart';
import 'package:jive/data/vod_source/source_quick_probe.dart';
import 'package:jive/data/vod_source/vod_source_adapter.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/search/multi_source_search_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _testSource = VodSource(
  id: 'legacy',
  name: '测试源',
  baseUri: Uri.parse('https://test.example.com/api.php/provide/vod'),
  adapterType: 'mac_cms_v10',
);

VideoRef _ref(String id) => VideoRef(sourceId: 'legacy', sourceVideoId: id);

void main() {
  test(
    'listing accepts missing metadata but refuses conflicting seasons or years',
    () {
      final repository = VideoRepositoryImpl();
      addTearDown(repository.dispose);
      const listing = Video(
        id: '1',
        title: '测试剧集',
        year: '2025',
        remarks: '第二季 更新至第1集',
      );
      final detail = listing.copyWith(category: '电视剧', remarks: '第二季 国语');
      Video check(Video card, Video response) => repository.checkedVideo(
        _testSource,
        card,
        response,
        fromListing: true,
      );
      expect(check(listing, detail), same(detail));
      expect(
        check(listing.copyWith(remarks: '', year: ''), detail),
        same(detail),
      );
      for (final other in [
        detail.copyWith(remarks: '第一季 国语'),
        detail.copyWith(year: '2026'),
      ]) {
        expect(() => check(listing, other), throwsA(isA<VideoDataException>()));
      }
    },
  );

  test(
    'quick probe sends one page request per run and uses filtered items',
    () async {
      final queries = <Map<String, String>>[];
      var category = '伦理片';
      final adapter = MacCmsV10Adapter(
        MockClient((request) async {
          queries.add(request.url.queryParameters);
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'code': 1,
                'list': [
                  {'vod_id': 1, 'vod_name': '样片', 'type_name': category},
                ],
              }),
            ),
            200,
          );
        }),
      );
      final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
      addTearDown(repository.dispose);
      final probe = SourceQuickProbe();
      addTearDown(probe.dispose);
      await probe.run(repository, [_testSource]);
      expect(probe.status(_testSource.id), QuickProbeStatus.empty);
      category = '电影';
      await probe.run(repository, [_testSource]);
      expect(probe.status(_testSource.id), QuickProbeStatus.available);
      expect(
        queries,
        List.filled(2, {'ac': 'detail', 'pg': '1', 'pagesize': '3'}),
      );
    },
  );

  test(
    '示例资源 search filters titles and stops after three pages of ten',
    () async {
      final source = VodSource(
        id: 'demo17',
        name: '示例资源',
        baseUri: _testSource.baseUri,
        adapterType: _testSource.adapterType,
      );
      final requests = <Map<String, String>>[];
      final adapter = MacCmsV10Adapter(
        MockClient((request) async {
          final query = request.url.queryParameters;
          requests.add(query);
          final page = int.parse(query['pg']!);
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'code': 1,
                'page': page,
                'pagecount': 100,
                'total': 1000,
                'list': [
                  {'vod_id': 10 * page, 'vod_name': '不相关'},
                  if (page == 2) {'vod_id': 21, 'vod_name': '现在就出发第二季'},
                ],
              }),
            ),
            200,
          );
        }),
      );
      final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
      addTearDown(repository.dispose);
      final controller = MultiSourceSearchController(
        repository: repository,
        globalSource: source,
        allSources: [source],
      );
      addTearDown(controller.dispose);
      await controller.search('现在就出发', sourceView: true);
      expect(controller.state.sources[source.id]!.error, isNull);
      expect(requests.map((query) => query['pg']), ['1', '2']);
      expect(controller.groups.single.displayMember.title, '现在就出发第二季');
      expect(controller.state.sources[source.id]!.items.single.id, '21');
      expect(controller.state.sources[source.id]!.total, 1);

      await controller.loadMore();
      await controller.loadMore();
      expect(requests.map((query) => query['pg']), ['1', '2', '3']);
      expect(requests.map((query) => query['pagesize']), ['10', '10', '10']);
      expect(controller.state.sources[source.id]!.hasMore, isFalse);
      await repository.fetchPage(source, keyword: '现在就出发');
      expect(requests.last['pagesize'], isNull);
    },
  );

  test(
    'repository disposal is idempotent and preserves an injected shared health service',
    () {
      final service = SourceHealthService();
      final repository = VideoRepositoryImpl(healthService: service);
      repository.dispose();
      expect(repository.dispose, returnsNormally);
      void listener() {}
      expect(() => service.addListener(listener), returnsNormally);
      service.removeListener(listener);
      service.dispose();
    },
  );
  test(
    'network search samples settle once, empty results succeed, and 429 honors Retry-After',
    () async {
      final service = SourceHealthService();
      var status = 429;
      final adapter = MacCmsV10Adapter(
        MockClient(
          (_) async => status == 429
              ? http.Response('', 429, headers: {'retry-after': '3600'})
              : http.Response('{"code":1,"list":[]}', 200),
        ),
      );
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => adapter,
        healthService: service,
      );
      addTearDown(repository.dispose);
      await expectLater(
        repository.fetchPage(_testSource, keyword: 'anything'),
        throwsA(isA<VideoDataException>()),
      );
      final cooling = service.stateFor(_testSource, SourceCapability.search);
      expect(cooling.status, SourceHealthStatus.cooling);
      expect(
        cooling.cooldownUntil!.difference(DateTime.now()).inMinutes,
        greaterThanOrEqualTo(59),
      );
      status = 200;
      await repository.fetchPage(_testSource, keyword: 'anything');
      expect(
        service.stateFor(_testSource, SourceCapability.search).status,
        SourceHealthStatus.healthy,
      );
      expect(
        service.stateFor(_testSource, SourceCapability.search).samples,
        hasLength(2),
      );
      expect(
        service.stateFor(_testSource, SourceCapability.list).status,
        SourceHealthStatus.unknown,
      );
    },
  );

  test(
    'identical network searches share one request and one health sample',
    () async {
      final response = Completer<http.Response>();
      var calls = 0;
      final service = SourceHealthService();
      final adapter = MacCmsV10Adapter(
        MockClient((_) {
          calls++;
          return response.future;
        }),
      );
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => adapter,
        healthService: service,
      );
      addTearDown(repository.dispose);
      final first = repository.fetchPage(_testSource, keyword: 'same');
      final second = repository.fetchPage(_testSource, keyword: 'same');
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      response.complete(http.Response('{"code":1,"list":[]}', 200));
      await Future.wait([first, second]);
      expect(
        service.stateFor(_testSource, SourceCapability.search).samples,
        hasLength(1),
      );
    },
  );

  test(
    'cancelling a shared subscriber preserves others; cancelling all settles neutral once',
    () async {
      final service = SourceHealthService();
      var response = Completer<http.Response>();
      final adapter = MacCmsV10Adapter(MockClient((_) => response.future));
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => adapter,
        healthService: service,
      );
      addTearDown(repository.dispose);
      final abortA = Completer<void>();
      final abortB = Completer<void>();
      final a = repository.fetchPageWithHealth(
        _testSource,
        keyword: 'same',
        abortTrigger: abortA.future,
      );
      final b = repository.fetchPageWithHealth(
        _testSource,
        keyword: 'same',
        abortTrigger: abortB.future,
      );
      abortA.complete();
      await expectLater(a, throwsA(isA<http.RequestAbortedException>()));
      response.complete(http.Response('{"code":1,"list":[]}', 200));
      await b;
      expect(
        service
            .stateFor(_testSource, SourceCapability.search)
            .samples
            .single
            .outcome,
        SourceHealthOutcome.success,
      );
      response = Completer<http.Response>();
      final abortAll = Completer<void>();
      final all = repository.fetchPageWithHealth(
        _testSource,
        keyword: 'other',
        abortTrigger: abortAll.future,
      );
      abortAll.complete();
      await expectLater(all, throwsA(isA<http.RequestAbortedException>()));
      await Future<void>.delayed(Duration.zero);
      expect(
        service.stateFor(_testSource, SourceCapability.search).samples,
        hasLength(2),
      );
      expect(
        service
            .stateFor(_testSource, SourceCapability.search)
            .samples
            .last
            .outcome,
        SourceHealthOutcome.neutral,
      );
      response.complete(http.Response('{"code":1,"list":[]}', 200));
      await Future<void>.delayed(Duration.zero);
      expect(
        service.stateFor(_testSource, SourceCapability.search).samples,
        hasLength(2),
      );
    },
  );

  for (final firstAutomatic in [true, false]) {
    test(
      'shared search attributes a denial to the remaining subscriber (first automatic: $firstAutomatic)',
      () async {
        final service = SourceHealthService();
        addTearDown(service.dispose);
        final response = Completer<http.Response>();
        final adapter = MacCmsV10Adapter(MockClient((_) => response.future));
        final repository = VideoRepositoryImpl(
          adapterResolver: (_) => adapter,
          healthService: service,
        );
        addTearDown(repository.dispose);
        final abort = Completer<void>();
        final first = repository.fetchPageWithHealth(
          _testSource,
          keyword: 'same',
          automatic: firstAutomatic,
          abortTrigger: abort.future,
        );
        final second = repository.fetchPageWithHealth(
          _testSource,
          keyword: 'same',
          automatic: !firstAutomatic,
        );
        abort.complete();
        await expectLater(first, throwsA(isA<http.RequestAbortedException>()));
        response.complete(http.Response('', 403));
        await expectLater(second, throwsA(isA<VideoDataException>()));
        final sample = service
            .stateFor(_testSource, SourceCapability.search)
            .samples
            .single;
        expect(sample.reason, SourceFailureReason.denied);
        expect(sample.automatic, !firstAutomatic);
      },
    );
  }

  testWidgets('a timeout aborts a pending send and releases a late body', (
    tester,
  ) async {
    final headers = Completer<http.StreamedResponse>();
    var aborted = false;
    final client = MockClient.streaming((request, _) {
      if (request is http.AbortableRequest) {
        request.abortTrigger!.then((_) => aborted = true);
      }
      return headers.future;
    });
    addTearDown(client.close);
    final failure = expectLater(
      MacCmsV10Adapter(client).fetchCategories(_testSource),
      throwsA(isA<VideoDataException>()),
    );
    await tester.pump(const Duration(seconds: 12));
    expect(aborted, isTrue);
    await failure;

    final released = Completer<void>();
    final body = StreamController<List<int>>(onCancel: released.complete);
    headers.complete(http.StreamedResponse(body.stream, 200));
    await tester.pump();
    expect(released.isCompleted, isTrue);
    unawaited(body.close());
  });

  for (final type in [
    'mac_cms_v10',
    AgeAdapter.adapterTypeName,
    OlevodAdapter.adapterTypeName,
  ]) {
    testWidgets(
      '$type aborts a stalled response body at the shared resolution timeout',
      (tester) async {
        final body = StreamController<List<int>>();
        var aborted = false;
        final client = MockClient.streaming((request, _) async {
          final trigger = (request as http.AbortableRequest).abortTrigger!;
          trigger.then((_) => aborted = true);
          return http.StreamedResponse(body.stream, 200);
        });
        final service = SourceHealthService();
        final repository = VideoRepositoryImpl(
          adapterResolver: (_) => switch (type) {
            AgeAdapter.adapterTypeName => AgeAdapter(client),
            OlevodAdapter.adapterTypeName => OlevodAdapter(client),
            _ => MacCmsV10Adapter(client),
          },
          healthService: service,
        );
        addTearDown(() {
          unawaited(body.close());
          repository.dispose();
          service.dispose();
          client.close();
        });
        final automatic = resolvePlaybackCancellable(
          repository,
          _testSource,
          _ref('9'),
          automatic: true,
          abortTrigger: Completer<void>().future,
        );
        await tester.pump();
        final manual = repository.resolvePlayback(_testSource, _ref('9'));
        final failures = Future.wait([
          for (final result in [automatic, manual])
            expectLater(result, throwsA(isA<VideoDataException>())),
        ]);
        final seconds = type == OlevodAdapter.adapterTypeName ? 15 : 12;
        await tester.pump(Duration(seconds: seconds - 1));
        expect(aborted, isFalse);
        expect(body.hasListener, isTrue);
        body.add([123]);
        await tester.pump(const Duration(seconds: 1));
        final state = service.stateFor(_testSource, SourceCapability.resolve);
        expect(state.samples.single.reason, SourceFailureReason.timeout);
        expect(state.samples.single.automatic, isFalse);
        expect(state.consecutiveFailures, 1);
        expect(aborted, isTrue);
        expect(body.hasListener, isFalse);
        await failures;
      },
    );

    test(
      '$type forwards cancellation of a forced resolution to the HTTP request',
      () async {
        final started = Completer<http.BaseRequest>();
        final response = Completer<http.StreamedResponse>();
        final client = MockClient.streaming((request, _) {
          started.complete(request);
          return response.future;
        });
        final service = SourceHealthService();
        final repository = VideoRepositoryImpl(
          adapterResolver: (_) => switch (type) {
            AgeAdapter.adapterTypeName => AgeAdapter(client),
            OlevodAdapter.adapterTypeName => OlevodAdapter(client),
            _ => MacCmsV10Adapter(client),
          },
          healthService: service,
        );
        addTearDown(() {
          repository.dispose();
          service.dispose();
          client.close();
        });
        final abort = Completer<void>();
        final pending = resolvePlaybackCancellable(
          repository,
          _testSource,
          _ref('9'),
          forceRefresh: true,
          abortTrigger: abort.future,
        );
        final cancelled = expectLater(
          pending,
          throwsA(isA<http.RequestAbortedException>()),
        );
        final request = await started.future.timeout(
          const Duration(seconds: 3),
        );
        expect(request, isA<http.AbortableRequest>());
        final transportAbort = (request as http.AbortableRequest).abortTrigger!;
        abort.complete();
        await transportAbort.timeout(const Duration(seconds: 3));
        response.complete(http.StreamedResponse(const Stream.empty(), 403));
        await cancelled;
        await Future<void>.delayed(Duration.zero);
        final sample = service
            .stateFor(_testSource, SourceCapability.resolve)
            .samples
            .single;
        expect(sample.reason, SourceFailureReason.cancelled);
        expect(sample.automatic, isFalse);
      },
    );
  }

  test('an already cancelled resolution never dispatches a request', () async {
    final adapter = _SeparatePlaybackAdapter();
    final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
    addTearDown(repository.dispose);
    await expectLater(
      resolvePlaybackCancellable(
        repository,
        _testSource,
        _ref('9'),
        abortTrigger: Future.value(),
      ),
      throwsA(isA<http.RequestAbortedException>()),
    );
    expect(adapter.playbackCalls, 0);
  });

  test(
    'cancelling while health history loads prevents deferred search and resolution requests',
    () async {
      SharedPreferences.setMockInitialValues({
        'source_health_migrated_v1': '1',
      });
      final ready = Completer<SharedPreferences>();
      final service = SourceHealthService(preferences: () => ready.future);
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('', 403);
      });
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => MacCmsV10Adapter(client),
        healthService: service,
      );
      addTearDown(() {
        repository.dispose();
        service.dispose();
        client.close();
      });
      final abort = Completer<void>();
      final search = repository.fetchPageWithHealth(
        _testSource,
        keyword: '测试影片',
        automatic: true,
        abortTrigger: abort.future,
      );
      final pending = resolvePlaybackCancellable(
        repository,
        _testSource,
        _ref('9'),
        forceRefresh: true,
        abortTrigger: abort.future,
      );
      final cancelled = Future.wait([
        expectLater(search, throwsA(isA<http.RequestAbortedException>())),
        expectLater(pending, throwsA(isA<http.RequestAbortedException>())),
      ]);
      await Future<void>.delayed(Duration.zero);
      abort.complete();
      await cancelled;
      ready.complete(await SharedPreferences.getInstance());
      await service.ready;
      await Future<void>.delayed(Duration.zero);
      expect(requests, 0);
      for (final capability in [
        SourceCapability.search,
        SourceCapability.detail,
        SourceCapability.resolve,
      ]) {
        final state = service.stateFor(_testSource, capability);
        expect(state.samples.single.reason, SourceFailureReason.cancelled);
        expect(state.samples.single.outcome, SourceHealthOutcome.neutral);
        expect(state.lastResult, isNull);
        expect(state.lastManualUse, isNull);
      }
    },
  );

  test(
    'an early detail error reaches playback after health history loads',
    () async {
      SharedPreferences.setMockInitialValues({
        'source_health_migrated_v1': '1',
      });
      final ready = Completer<SharedPreferences>();
      final service = SourceHealthService(preferences: () => ready.future);
      final adapter = _RejectedDetailAdapter();
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => adapter,
        healthService: service,
      );
      addTearDown(() {
        repository.dispose();
        service.dispose();
      });
      final denied = expectLater(
        repository.resolvePlayback(_testSource, _ref('9')),
        throwsA(same(adapter.failure)),
      );
      ready.complete(await SharedPreferences.getInstance());
      await denied;
      for (final capability in [
        SourceCapability.detail,
        SourceCapability.resolve,
      ]) {
        final state = service.stateFor(_testSource, capability);
        expect(state.samples.single.reason, SourceFailureReason.denied);
        expect(state.status, SourceHealthStatus.cooling);
      }
    },
  );

  for (final manualPlayback in [true, false]) {
    test(
      'cancelled automatic subscriber preserves shared manual ${manualPlayback ? 'playback' : 'detail'}',
      () async {
        final started = Completer<void>();
        final response = Completer<http.StreamedResponse>();
        var requests = 0;
        var transportCancelled = false;
        final client = MockClient.streaming((request, _) {
          requests++;
          if (!started.isCompleted) started.complete();
          if (request is http.AbortableRequest) {
            request.abortTrigger!.then((_) => transportCancelled = true);
          }
          return response.future;
        });
        final service = SourceHealthService();
        final repository = VideoRepositoryImpl(
          adapterResolver: (_) => MacCmsV10Adapter(client),
          healthService: service,
        );
        addTearDown(() {
          repository.dispose();
          service.dispose();
          client.close();
        });
        final abort = Completer<void>();
        final automatic = resolvePlaybackCancellable(
          repository,
          _testSource,
          _ref('9'),
          automatic: true,
          abortTrigger: abort.future,
        );
        final cancelled = expectLater(
          automatic,
          throwsA(isA<http.RequestAbortedException>()),
        );
        await started.future.timeout(const Duration(seconds: 3));
        final manual = manualPlayback
            ? repository.resolvePlayback(_testSource, _ref('9'))
            : repository.fetchDetail(_testSource, _ref('9'));
        final denied = expectLater(
          manual,
          throwsA(
            isA<VideoDataException>().having(
              (e) => e.statusCode,
              'statusCode',
              403,
            ),
          ),
        );
        abort.complete();
        await cancelled;
        expect(transportCancelled, isFalse);
        response.complete(http.StreamedResponse(const Stream.empty(), 403));
        await denied;
        expect(requests, 1);
        final detail = service
            .stateFor(_testSource, SourceCapability.detail)
            .samples
            .single;
        expect(detail.automatic, isFalse);
        expect(detail.reason, SourceFailureReason.denied);
        final resolve = service
            .stateFor(_testSource, SourceCapability.resolve)
            .samples
            .single;
        expect(resolve.automatic, !manualPlayback);
        expect(
          resolve.reason,
          manualPlayback
              ? SourceFailureReason.denied
              : SourceFailureReason.cancelled,
        );
      },
    );
  }

  test(
    'reusable network resolution records once while cache projections add no network sample',
    () async {
      final service = SourceHealthService();
      final response = Completer<http.Response>();
      final adapter = MacCmsV10Adapter(MockClient((_) => response.future));
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => adapter,
        healthService: service,
      );
      addTearDown(repository.dispose);
      final detail = repository.fetchDetail(_testSource, _ref('9'));
      final first = repository.resolvePlayback(_testSource, _ref('9'));
      final duplicate = repository.resolvePlayback(_testSource, _ref('9'));
      response.complete(
        http.Response(
          jsonEncode({
            'code': 1,
            'list': [
              {
                'vod_id': 9,
                'vod_name': 'Video',
                'vod_play_from': 'm3u8',
                'vod_play_url': r'1$https://cdn.example.com/1.m3u8',
              },
            ],
          }),
          200,
        ),
      );
      await Future.wait([detail, first, duplicate]);
      expect(
        service.stateFor(_testSource, SourceCapability.resolve).samples,
        hasLength(1),
      );
      expect(
        service
            .stateFor(_testSource, SourceCapability.resolve)
            .lastResult!
            .outcome,
        SourceHealthOutcome.success,
      );
      await repository.resolvePlayback(_testSource, _ref('9'));
      expect(
        service.stateFor(_testSource, SourceCapability.resolve).samples,
        hasLength(1),
      );
    },
  );

  test(
    'reusable network resolution failure records once; cached resource projection does not repeat evidence',
    () async {
      final service = SourceHealthService();
      var calls = 0;
      final adapter = MacCmsV10Adapter(
        MockClient((_) async {
          calls++;
          return http.Response(
            '{"code":1,"list":[{"vod_id":9,"vod_name":"Video"}]}',
            200,
          );
        }),
      );
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => adapter,
        healthService: service,
      );
      addTearDown(repository.dispose);
      await expectLater(
        repository.resolvePlayback(_testSource, _ref('9')),
        throwsA(isA<VideoDataException>()),
      );
      var samples = service
          .stateFor(_testSource, SourceCapability.resolve)
          .samples;
      expect(samples, hasLength(1));
      expect(samples.single.outcome, SourceHealthOutcome.failure);
      expect(samples.single.reason, SourceFailureReason.resource);
      await expectLater(
        repository.resolvePlayback(_testSource, _ref('9')),
        throwsA(isA<VideoDataException>()),
      );
      samples = service.stateFor(_testSource, SourceCapability.resolve).samples;
      expect(samples, hasLength(1));
      expect(calls, 1);
      expect(
        service.stateFor(_testSource, SourceCapability.search).status,
        SourceHealthStatus.unknown,
      );
    },
  );

  test(
    'shared reusable detail network error settles resolve failure once',
    () async {
      final service = SourceHealthService();
      final pending = Completer<http.Response>();
      final adapter = MacCmsV10Adapter(MockClient((_) => pending.future));
      final repository = VideoRepositoryImpl(
        adapterResolver: (_) => adapter,
        healthService: service,
      );
      addTearDown(repository.dispose);
      final first = repository.resolvePlayback(_testSource, _ref('9'));
      final duplicate = repository.resolvePlayback(_testSource, _ref('9'));
      final firstFailure = expectLater(
        first,
        throwsA(isA<VideoDataException>()),
      );
      final duplicateFailure = expectLater(
        duplicate,
        throwsA(isA<VideoDataException>()),
      );
      pending.complete(http.Response('', 503));
      await Future.wait([firstFailure, duplicateFailure]);
      final state = service.stateFor(_testSource, SourceCapability.resolve);
      expect(state.samples, hasLength(1));
      expect(state.lastResult!.reason, SourceFailureReason.server);
      expect(state.status, SourceHealthStatus.degraded);
      expect(
        service.stateFor(_testSource, SourceCapability.search).status,
        SourceHealthStatus.unknown,
      );
    },
  );

  test('parses paged videos and sends category parameters', () async {
    late Uri requestUri;
    final adapter = MacCmsV10Adapter(
      MockClient((request) async {
        requestUri = request.url;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 1,
              'page': 2,
              'pagecount': 4,
              'total': 30,
              'list': [
                {
                  'vod_id': 7,
                  'vod_name': '测试片',
                  'vod_pic': 'https://example.com/a.jpg',
                  'type_id': 20,
                  'type_name': '电影片',
                  'vod_remarks': 'HD',
                  'vod_content': '<p>简介</p>',
                  'vod_time': '2026-08-12',
                  'vod_year': '2026',
                  'vod_area': '中国',
                  'vod_actor': '演员',
                  'vod_director': '导演',
                },
              ],
            }),
          ),
          200,
        );
      }),
    );
    final page = await adapter.fetchPage(_testSource, page: 2, categoryId: 20);
    expect(requestUri.queryParameters, containsPair('t', '20'));
    expect(page.page, 2);
    expect(page.hasMore, isTrue);
    expect(page.total, 30);
    expect(page.items.single.title, '测试片');
    expect(page.items.single.description, '简介');
    expect(page.items.single.year, '2026');
    expect(page.items.single.sourceId, 'legacy');
    expect(page.items.single.episodes, isEmpty);
  });

  test(
    'parses categories and valid https episodes while ignoring malformed values',
    () async {
      final adapter = MacCmsV10Adapter(
        MockClient((request) async {
          final detail = request.url.queryParameters['ids'] != null;
          final payload = detail
              ? {
                  'code': 1,
                  'list': [
                    {
                      'vod_id': 9,
                      'vod_name': '连续剧',
                      'vod_play_url':
                          r'第1集$https://cdn.example.com/1.m3u8#坏数据#第2集$http://unsafe.example.com/2.m3u8#第1集重复$https://cdn.example.com/1.m3u8',
                    },
                  ],
                }
              : {
                  'code': 1,
                  'class': [
                    {'type_id': 20, 'type_pid': 0, 'type_name': '电影片'},
                  ],
                  'list': [],
                };
          return http.Response.bytes(utf8.encode(jsonEncode(payload)), 200);
        }),
      );
      final categories = await adapter.fetchCategories(_testSource);
      expect(categories.single.name, '电影片');
      final metadata = await adapter.fetchDetail(_testSource, _ref('9'));
      expect(metadata.episodes, hasLength(3));
      expect(metadata.episodes.first.url, isEmpty);
      expect(metadata.playbackLines.single.episodes, hasLength(1));
      final detail = await adapter.resolvePlayback(_testSource, _ref('9'));
      expect(detail.episodes, hasLength(1));
      expect(detail.episodes.single.name, '第1集');
    },
  );

  test('turns invalid server payload into a stable data exception', () async {
    final adapter = MacCmsV10Adapter(
      MockClient((_) async => http.Response('not-json', 200)),
    );
    expect(
      () => adapter.fetchCategories(_testSource),
      throwsA(isA<VideoDataException>()),
    );
  });

  test('rejects API errors, empty details and missing playback URLs', () async {
    Future<void> expectFailure(
      Map<String, dynamic> payload,
      Future<void> Function(MacCmsV10Adapter) action,
    ) async {
      final adapter = MacCmsV10Adapter(
        MockClient(
          (_) async =>
              http.Response.bytes(utf8.encode(jsonEncode(payload)), 200),
        ),
      );
      await expectLater(
        () => action(adapter),
        throwsA(isA<VideoDataException>()),
      );
    }

    await expectFailure({
      'code': 0,
      'msg': '限流',
    }, (a) => a.fetchCategories(_testSource));
    await expectFailure({
      'code': 1,
      'list': [],
    }, (a) => a.fetchDetail(_testSource, _ref('1')));
    await expectFailure({
      'code': 1,
      'list': [
        {'vod_id': 1, 'vod_name': '无地址'},
      ],
    }, (a) => a.resolvePlayback(_testSource, _ref('1')));
  });

  test('parses multiple playback lines', () async {
    final adapter = MacCmsV10Adapter(
      MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 1,
              'list': [
                {
                  'vod_id': 42,
                  'vod_name': '多线路影片',
                  'vod_play_from': '线路1\$\$\$线路2',
                  'vod_play_url':
                      r'第1集$https://cdn.example.com/1.m3u8#第2集$https://cdn.example.com/2.m3u8$$$第1集$https://cdn2.example.com/1.m3u8',
                },
              ],
            }),
          ),
          200,
        ),
      ),
    );
    final detail = await adapter.resolvePlayback(_testSource, _ref('42'));
    expect(detail.playbackLines, hasLength(2));
    expect(detail.playbackLines[0].name, '线路1');
    expect(detail.playbackLines[0].episodes, hasLength(2));
    expect(detail.playbackLines[1].name, '线路2');
    expect(detail.playbackLines[1].episodes, hasLength(1));
  });

  test('repository delegates to the injected adapter resolver', () async {
    var requests = 0;
    final adapter = MacCmsV10Adapter(
      MockClient((request) async {
        requests++;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 1,
              'page': 1,
              'pagecount': 1,
              'list': [
                {'vod_id': 3, 'vod_name': '注入的片'},
              ],
            }),
          ),
          200,
        );
      }),
    );
    final repository = VideoRepositoryImpl(
      adapterResolver: (source) =>
          source.adapterType == 'mac_cms_v10' ? adapter : null,
    );
    final page = await repository.fetchPage(_testSource);
    expect(page.items.single.title, '注入的片');
    expect(requests, 1);
  });

  test(
    'repository caches details per globalId and honors forceRefresh',
    () async {
      var requests = 0;
      final adapter = MacCmsV10Adapter(
        MockClient((request) async {
          requests++;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'code': 1,
                'list': [
                  {'vod_id': 5, 'vod_name': '详情$requests'},
                ],
              }),
            ),
            200,
          );
        }),
      );
      final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
      addTearDown(repository.dispose);
      final first = await repository.fetchDetail(_testSource, _ref('5'));
      final cached = await repository.fetchDetail(_testSource, _ref('5'));
      expect(identical(first, cached), isTrue);
      expect(requests, 1);
      await repository.fetchDetail(_testSource, _ref('5'), forceRefresh: true);
      expect(requests, 2);
    },
  );

  group('MacCMS detail playback reuse', () {
    http.Response response(String version, {String id = '9'}) =>
        http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 1,
              'list': [
                {
                  'vod_id': id,
                  'vod_name': version,
                  'vod_play_from': 'm3u8',
                  'vod_play_url':
                      '第1集\$https://cdn.example.com/$version/1.m3u8#'
                      '第2集\$https://cdn.example.com/$version/2.m3u8',
                },
              ],
            }),
          ),
          200,
        );

    test(
      'a paused forced refresh leaves an automatic subscriber and its attribution intact',
      () async {
        final pending = Completer<http.Response>();
        var requests = 0;
        final client = MockClient((_) {
          requests++;
          return pending.future;
        });
        final service = SourceHealthService();
        final repository = VideoRepositoryImpl(
          adapterResolver: (_) => MacCmsV10Adapter(client),
          healthService: service,
        );
        addTearDown(() {
          repository.dispose();
          service.dispose();
          client.close();
        });
        final pause = Completer<void>();
        final refresh = resolvePlaybackCancellable(
          repository,
          _testSource,
          _ref('9'),
          forceRefresh: true,
          abortTrigger: pause.future,
        );
        final automatic = resolvePlaybackCancellable(
          repository,
          _testSource,
          _ref('9'),
          automatic: true,
          abortTrigger: Completer<void>().future,
        );
        final cancelled = expectLater(
          refresh,
          throwsA(isA<http.RequestAbortedException>()),
        );
        final remaining = expectLater(
          automatic,
          completion(isA<Video>().having((v) => v.title, 'title', 'fresh')),
        );
        await Future<void>.delayed(Duration.zero);
        pause.complete();
        await cancelled;
        pending.complete(response('fresh'));
        await remaining;
        expect(requests, 1);
        for (final capability in [
          SourceCapability.detail,
          SourceCapability.resolve,
        ]) {
          final state = service.stateFor(_testSource, capability);
          expect(state.samples.single.automatic, isTrue);
          expect(state.lastManualUse, isNull);
        }
      },
    );

    for (final playbackFirst in [false, true]) {
      test(
        'detail and playback share one request, playbackFirst=$playbackFirst',
        () async {
          var requests = 0;
          final adapter = MacCmsV10Adapter(
            MockClient((_) async {
              requests++;
              return response('v1');
            }),
          );
          final repository = VideoRepositoryImpl(
            adapterResolver: (_) => adapter,
          );
          addTearDown(repository.dispose);
          if (playbackFirst) {
            await repository.resolvePlayback(_testSource, _ref('9'));
          }
          final detail = await repository.fetchDetail(_testSource, _ref('9'));
          final playable = await repository.resolvePlayback(
            _testSource,
            _ref('9'),
          );
          expect(requests, 1);
          expect(detail.episodes.first.url, isEmpty);
          expect(detail.playbackLines, same(playable.playbackLines));
          expect(playable.episodes, same(detail.playbackLines.first.episodes));
          expect(playable.episodes.last.url, contains('/v1/2.m3u8'));
          expect(
            await repository.fetchDetail(_testSource, _ref('9')),
            same(detail),
          );
        },
      );
    }

    test(
      'an abandoned forced refresh cannot replace a newer cached result',
      () async {
        final pending = Completer<http.Response>();
        final started = Completer<void>();
        var requests = 0;
        final adapter = MacCmsV10Adapter(
          MockClient((_) async {
            if (++requests == 2) {
              started.complete();
              return pending.future;
            }
            return response('v$requests');
          }),
        );
        final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
        addTearDown(repository.dispose);
        await repository.fetchDetail(_testSource, _ref('9'));
        final abort = Completer<void>();
        final refresh = resolvePlaybackCancellable(
          repository,
          _testSource,
          _ref('9'),
          forceRefresh: true,
          abortTrigger: abort.future,
        );
        final cancelled = expectLater(
          refresh,
          throwsA(isA<http.RequestAbortedException>()),
        );
        try {
          await started.future.timeout(const Duration(seconds: 3));
          abort.complete();
          await cancelled;
          // Retry in the cancellation continuation, before the stale response
          // arrives. This must dispatch a third request even on synchronous abort.
          final retry = await repository
              .resolvePlayback(_testSource, _ref('9'))
              .timeout(const Duration(seconds: 3));
          expect(retry.title, 'v3');
          expect(requests, 3);
        } finally {
          pending.complete(response('stale'));
        }
        await Future<void>.delayed(Duration.zero);
        expect(
          (await repository.fetchDetail(_testSource, _ref('9'))).title,
          'v3',
        );
        expect(requests, 3);
      },
    );

    test('concurrent detail and playback share an in-flight request', () async {
      final result = Completer<http.Response>();
      var requests = 0;
      final adapter = MacCmsV10Adapter(
        MockClient((_) {
          requests++;
          return result.future;
        }),
      );
      final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
      addTearDown(repository.dispose);
      final detail = repository.fetchDetail(_testSource, _ref('9'));
      final playback = repository.resolvePlayback(_testSource, _ref('9'));
      result.complete(response('v1'));
      await Future.wait([detail, playback]);
      expect(requests, 1);
    });

    test(
      'forced refresh coalesces and late old results cannot replace fresh data',
      () async {
        final results = [
          Completer<http.Response>(),
          Completer<http.Response>(),
        ];
        var requests = 0;
        final adapter = MacCmsV10Adapter(
          MockClient((_) => results[requests++].future),
        );
        final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
        addTearDown(repository.dispose);
        final old = repository.fetchDetail(_testSource, _ref('9'));
        final fresh = repository.resolvePlayback(
          _testSource,
          _ref('9'),
          forceRefresh: true,
        );
        final duplicate = repository.resolvePlayback(
          _testSource,
          _ref('9'),
          forceRefresh: true,
        );
        results[1].complete(response('fresh'));
        await Future.wait([fresh, duplicate]);
        results[0].complete(response('old'));
        await old;
        expect(requests, 2);
        expect(
          (await repository.fetchDetail(_testSource, _ref('9'))).title,
          'fresh',
        );
      },
    );

    test(
      'failed forced refresh discards stale data and allows a new request',
      () async {
        var requests = 0;
        final adapter = MacCmsV10Adapter(
          MockClient((_) async {
            requests++;
            return requests == 2
                ? http.Response('denied', 403)
                : response('v$requests');
          }),
        );
        final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
        addTearDown(repository.dispose);
        await repository.fetchDetail(_testSource, _ref('9'));
        await expectLater(
          repository.resolvePlayback(
            _testSource,
            _ref('9'),
            forceRefresh: true,
          ),
          throwsA(isA<VideoDataException>()),
        );
        final fresh = await repository.resolvePlayback(_testSource, _ref('9'));
        expect(fresh.title, 'v3');
        expect(requests, 3);
      },
    );

    test(
      'expiry and same-id source config changes require another request',
      () async {
        var now = DateTime(2026);
        var requests = 0;
        final adapter = MacCmsV10Adapter(
          MockClient((_) async => response('v${++requests}')),
        );
        final repository = VideoRepositoryImpl(
          adapterResolver: (_) => adapter,
          detailCache: VideoDetailCache(now: () => now),
        );
        addTearDown(repository.dispose);
        await repository.fetchDetail(_testSource, _ref('9'));
        now = now.add(const Duration(minutes: 2));
        expect(
          (await repository.resolvePlayback(_testSource, _ref('9'))).title,
          'v2',
        );
        final moved = VodSource(
          id: _testSource.id,
          name: 'Moved',
          baseUri: Uri.parse('https://new.example.com/api'),
          adapterType: 'mac_cms_v10',
        );
        expect(
          (await repository.resolvePlayback(moved, _ref('9'))).title,
          'v3',
        );
        final configured = VodSource(
          id: moved.id,
          name: moved.name,
          baseUri: moved.baseUri,
          adapterType: moved.adapterType,
          pluginConfigUri: Uri.parse('https://example.com/plugin'),
        );
        expect(
          (await repository.resolvePlayback(configured, _ref('9'))).title,
          'v4',
        );
        expect(requests, 4);
      },
    );

    test(
      'other adapters still resolve playback independently of detail cache',
      () async {
        final adapter = _SeparatePlaybackAdapter();
        final repository = VideoRepositoryImpl(adapterResolver: (_) => adapter);
        addTearDown(repository.dispose);
        await repository.fetchDetail(_testSource, _ref('9'));
        await repository.resolvePlayback(_testSource, _ref('9'));
        await repository.resolvePlayback(
          _testSource,
          _ref('9'),
          forceRefresh: true,
        );
        expect(adapter.detailCalls, 1);
        expect(adapter.playbackCalls, 2);
      },
    );
  });

  test('repository throws ArgumentError for unknown adapter type', () {
    final repository = VideoRepositoryImpl(adapterResolver: (_) => null);
    final weird = VodSource(
      id: 'w',
      name: '未知协议源',
      baseUri: Uri.parse('https://w.example.com/api.php/provide/vod'),
      adapterType: 'unknown_proto',
    );
    expect(() => repository.fetchPage(weird), throwsArgumentError);
    expect(() => repository.fetchCategories(weird), throwsArgumentError);
    expect(
      () => repository.resolvePlayback(weird, _ref('1')),
      throwsArgumentError,
    );
  });
}

class _SeparatePlaybackAdapter implements VodSourceAdapter {
  int detailCalls = 0;
  int playbackCalls = 0;
  @override
  String get adapterType => 'separate';
  @override
  Future<Video> fetchDetail(VodSource source, VideoRef ref) async {
    detailCalls++;
    return const Video(id: '9', title: 'Metadata');
  }

  @override
  Future<Video> resolvePlayback(VodSource source, VideoRef ref) async {
    playbackCalls++;
    return const Video(id: '9', title: 'Playback');
  }

  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async => const VideoPage(items: [], page: 1, pageCount: 1);
}

class _RejectedDetailAdapter extends _SeparatePlaybackAdapter
    implements ReusablePlaybackDetailAdapter {
  final failure = VideoDataException.http(http.Response('denied', 403));

  // Fail synchronously when the detail observation resumes, before the
  // playback observation has resumed from the same preferences read.
  @override
  Future<Video> fetchDetail(VodSource source, VideoRef ref) => throw failure;

  @override
  Video playbackFromDetail(Video detail) => detail;
}

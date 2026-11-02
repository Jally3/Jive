import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/source_diagnostic.dart';
import 'package:jive/data/vod_source/vod_source_health_service.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';

final source = VodSource(
  id: 's',
  name: '源',
  baseUri: Uri.parse('https://source.test'),
  adapterType: 'test',
);
const video = Video(
  id: 'v',
  title: '样本影片',
  sourceId: 's',
  episodes: [Episode(id: '1', name: '第一集', url: 'https://cdn.test/a.mp4')],
);

class Repo implements VideoRepository {
  final calls = <String>[];
  bool empty = false;
  bool failList = false;
  Completer<VideoPage>? pending;
  @override
  Future<VideoPage> fetchPage(
    VodSource s, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) async {
    calls.add(keyword == null ? 'list' : 'search:$keyword');
    if (failList) throw TimeoutException('controlled timeout');
    if (pending != null) return pending!.future;
    return VideoPage(
      items: keyword != null && empty ? [] : [video],
      page: 1,
      pageCount: 1,
    );
  }

  @override
  Future<Video> fetchDetail(
    VodSource s,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    calls.add('detail');
    return video;
  }

  @override
  Future<Video> resolvePlayback(
    VodSource s,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async {
    calls.add('resolve');
    return video;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class Probe implements SourceMediaProbe {
  int calls = 0;
  @override
  Future<String> check(Uri uri, {required Future<void> abortTrigger}) async {
    calls++;
    return '媒体入口可访问，尚未实播';
  }
}

void main() {
  test(
    'one run selects a source sample then searches details and checks media without playback health',
    () async {
      final repo = Repo(), probe = Probe(), health = SourceHealthService();
      final c = SourceDiagnosticController(
        source: source,
        repository: repo,
        health: health,
        mediaProbe: probe,
      );
      addTearDown(c.dispose);
      addTearDown(health.dispose);
      await c.run();
      expect(repo.calls, ['list', 'search:样本影片', 'detail', 'resolve']);
      expect(
        c.results.values.every((r) => r.status == DiagnosticStatus.success),
        true,
      );
      expect(c.sampleTitle, '样本影片');
      expect(probe.calls, 1);
      expect(
        health.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.healthy,
      );
      expect(
        health.stateFor(source, SourceCapability.playback).samples,
        isEmpty,
      );
    },
  );
  test('empty search is healthy and downstream steps are skipped', () async {
    final repo = Repo()..empty = true,
        health = SourceHealthService(),
        probe = Probe();
    final c = SourceDiagnosticController(
      source: source,
      repository: repo,
      health: health,
      mediaProbe: probe,
    );
    addTearDown(c.dispose);
    addTearDown(health.dispose);
    await c.run();
    expect(c.results[DiagnosticStep.search]!.status, DiagnosticStatus.success);
    expect(c.results[DiagnosticStep.detail]!.status, DiagnosticStatus.skipped);
    expect(repo.calls, ['list', 'search:样本影片']);
    expect(probe.calls, 0);
    expect(
      health.stateFor(source, SourceCapability.search).status,
      SourceHealthStatus.healthy,
    );
  });
  test(
    'list failure stops search and keeps search health unverified',
    () async {
      final repo = Repo()..failList = true;
      final health = SourceHealthService();
      final c = SourceDiagnosticController(
        source: source,
        repository: repo,
        health: health,
        mediaProbe: Probe(),
      );
      addTearDown(c.dispose);
      addTearDown(health.dispose);
      await c.run();
      expect(repo.calls, ['list']);
      expect(
        c.results[DiagnosticStep.search]!.status,
        DiagnosticStatus.skipped,
      );
      expect(
        c.results[DiagnosticStep.detail]!.status,
        DiagnosticStatus.skipped,
      );
      expect(health.stateFor(source, SourceCapability.search).samples, isEmpty);
      expect(
        health.stateFor(source, SourceCapability.list).status,
        SourceHealthStatus.degraded,
      );
    },
  );
  test(
    'explicit diagnostic can recover cooled search without optimistic reset',
    () async {
      final health = SourceHealthService();
      for (var i = 0; i < 2; i++) {
        health.completeOperation(
          health.beginOperation(source, SourceCapability.search),
          SourceHealthOutcome.failure,
          reason: SourceFailureReason.timeout,
        );
      }
      expect(
        health.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.cooling,
      );
      final c = SourceDiagnosticController(
        source: source,
        repository: Repo(),
        health: health,
        mediaProbe: Probe(),
      );
      addTearDown(c.dispose);
      addTearDown(health.dispose);
      await c.run();
      expect(
        health.stateFor(source, SourceCapability.search).status,
        SourceHealthStatus.healthy,
      );
      expect(
        health.stateFor(source, SourceCapability.search).samples,
        hasLength(3),
      );
    },
  );

  test(
    'cancel stops subsequent steps and ignores a late shared response',
    () async {
      final repo = Repo()..pending = Completer<VideoPage>(),
          health = SourceHealthService();
      final c = SourceDiagnosticController(
        source: source,
        repository: repo,
        health: health,
        mediaProbe: Probe(),
      );
      addTearDown(c.dispose);
      addTearDown(health.dispose);
      final task = c.run();
      c.cancel();
      await task;
      repo.pending!.complete(
        const VideoPage(items: [video], page: 1, pageCount: 1),
      );
      await Future<void>.delayed(Duration.zero);
      expect(repo.calls, ['list']);
      expect(c.running, false);
      expect(
        c.results[DiagnosticStep.search]!.status,
        DiagnosticStatus.cancelled,
      );
      expect(
        health.stateFor(source, SourceCapability.list).status,
        SourceHealthStatus.unknown,
      );
    },
  );
}

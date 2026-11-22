import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/vod_source.dart';
import '../video_repository.dart';
import 'vod_source_health_service.dart';

enum QuickProbeStatus { waiting, checking, available, empty, timeout, failed }

/// Results belong to one open source picker. Closing it stops the queue.
class SourceQuickProbe extends ChangeNotifier {
  final _results = <String, QuickProbeStatus>{};
  Completer<void>? _abort;
  int completed = 0;

  int get total => _results.length;
  bool get running => _abort != null;
  QuickProbeStatus? status(String id) => _results[id];

  Future<void> run(VideoRepository repository, List<VodSource> sources) async {
    if (running || sources.isEmpty) return;
    final abort = _abort = Completer<void>();
    final queue = sources.iterator;
    _results.clear();
    for (final source in sources) {
      _results[source.id] = QuickProbeStatus.waiting;
    }
    completed = 0;

    Future<void> worker() async {
      while (!abort.isCompleted && queue.moveNext()) {
        final source = queue.current;
        _results[source.id] = QuickProbeStatus.checking;
        notifyListeners();
        final result = await _probe(repository, source, abort.future);
        if (abort.isCompleted) return;
        _results[source.id] = result;
        completed++;
        notifyListeners();
      }
    }

    await Future.wait(List.generate(4, (_) => worker()));
    if (abort.isCompleted) return;
    _abort = null;
    notifyListeners();
  }

  Future<QuickProbeStatus> _probe(
    VideoRepository repository,
    VodSource source,
    Future<void> abort,
  ) async {
    const timeout = Duration(seconds: 5);
    try {
      final page = repository is HealthAwareVideoRepository
          ? await (repository as HealthAwareVideoRepository)
                .fetchPageWithHealth(
                  source,
                  pageSize: 3,
                  timeout: timeout,
                  abortTrigger: abort,
                )
          : await repository.fetchPage(source).timeout(timeout);
      final hasVideo = page.items.any(
        (video) =>
            video.sourceVideoId.trim().isNotEmpty &&
            video.title.trim().isNotEmpty,
      );
      return hasVideo ? QuickProbeStatus.available : QuickProbeStatus.empty;
    } catch (error) {
      return SourceHealthService.classifyError(error) ==
              SourceFailureReason.timeout
          ? QuickProbeStatus.timeout
          : QuickProbeStatus.failed;
    }
  }

  void cancel() {
    final abort = _abort;
    if (abort == null) return;
    abort.complete();
    _abort = null;
    _results.clear();
    completed = 0;
    notifyListeners();
  }

  @override
  void dispose() {
    _abort?.complete();
    super.dispose();
  }
}

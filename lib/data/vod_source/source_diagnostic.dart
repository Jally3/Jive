import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../domain/video.dart';
import '../../domain/vod_source.dart';
import '../video_repository.dart';
import '../network/diagnostic_http_client.dart';
import 'vod_source_health_service.dart';

enum DiagnosticStep { search, detail, playback }

enum DiagnosticStatus { waiting, running, success, failure, skipped, cancelled }

class DiagnosticResult {
  const DiagnosticResult(this.status, this.message, {this.elapsedMs});
  final DiagnosticStatus status;
  final String message;
  final int? elapsedMs;
}

abstract interface class SourceMediaProbe {
  Future<String> check(Uri uri, {required Future<void> abortTrigger});
}

final sourceMediaProbeProvider = Provider<SourceMediaProbe>(
  (ref) => HttpSourceMediaProbe(),
);

/// A bounded connectivity check, never evidence of successful native playback.
class HttpSourceMediaProbe implements SourceMediaProbe {
  HttpSourceMediaProbe({
    http.Client Function()? clientFactory,
    this.timeout = const Duration(seconds: 8),
  }) : _clientFactory =
           clientFactory ?? (() => createDiagnosticClient('mediaProbe'));
  final http.Client Function() _clientFactory;
  final Duration timeout;
  static const maxBytes = 64 * 1024;

  @override
  Future<String> check(Uri uri, {required Future<void> abortTrigger}) async {
    if (!['http', 'https'].contains(uri.scheme) || uri.host.isEmpty) {
      throw const _DiagnosticSkipped('该地址需实际播放验证');
    }
    final client = _clientFactory();
    Future<String> load() async {
      final response = await client.send(
        http.AbortableRequest('GET', uri, abortTrigger: abortTrigger)
          ..headers['range'] = 'bytes=0-${maxBytes - 1}',
      );
      if (response.statusCode != 200 && response.statusCode != 206) {
        throw VideoDataException(
          '媒体入口不可访问',
          statusCode: response.statusCode,
          healthReason: response.statusCode == 403
              ? SourceFailureReason.denied
              : SourceFailureReason.resource,
        );
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        final remaining = maxBytes - bytes.length;
        bytes.add(
          chunk.length <= remaining ? chunk : chunk.sublist(0, remaining),
        );
        if (bytes.length >= maxBytes) break;
      }
      final data = bytes.takeBytes();
      final text = utf8.decode(data, allowMalformed: true).trimLeft();
      final type = (response.headers['content-type'] ?? '').toLowerCase();
      if (type.contains('html') ||
          RegExp(
            r'^<(?:!doctype|html|head|body)',
            caseSensitive: false,
          ).hasMatch(text)) {
        throw const _DiagnosticSkipped('返回播放页面，需实际播放验证');
      }
      if (text.startsWith('#EXTM3U') &&
          text
              .split('\n')
              .any(
                (line) =>
                    line.trim().isNotEmpty && !line.trim().startsWith('#'),
              )) {
        return '播放清单可访问，尚未实播';
      }
      final signature =
          data.length >= 8 &&
              ascii.decode(data.sublist(4, 8), allowInvalid: true) == 'ftyp' ||
          data.length >= 3 &&
              ascii.decode(data.sublist(0, 3), allowInvalid: true) == 'FLV' ||
          data.isNotEmpty && data.first == 0x47;
      if (data.isNotEmpty &&
          (signature ||
              type.startsWith('video/') ||
              type.startsWith('audio/'))) {
        return '媒体入口可访问，尚未实播';
      }
      throw const _DiagnosticSkipped('未识别到媒体内容，需实际播放验证');
    }

    try {
      return await Future.any([
        load(),
        abortTrigger.then<String>((_) => throw http.RequestAbortedException()),
      ]).timeout(timeout);
    } finally {
      client.close();
    }
  }
}

/// Single-source, user-requested diagnostics. It bypasses automatic scheduling
/// cooldowns without changing those cooldowns optimistically.
class SourceDiagnosticController extends ChangeNotifier {
  SourceDiagnosticController({
    required this.source,
    required this.repository,
    required this.health,
    required this.mediaProbe,
    this.timeout = const Duration(seconds: 8),
  });
  final VodSource source;
  final VideoRepository repository;
  final SourceHealthService health;
  final SourceMediaProbe mediaProbe;
  final Duration timeout;
  final _results = {
    for (final step in DiagnosticStep.values)
      step: const DiagnosticResult(DiagnosticStatus.waiting, '等待检测'),
  };
  Map<DiagnosticStep, DiagnosticResult> get results =>
      Map.unmodifiable(_results);
  bool running = false, _disposed = false;
  String? sampleTitle;
  Completer<void> _abort = Completer<void>();
  Future<void>? _task;

  Future<void> run() {
    if (_disposed) return Future.value();
    return _task ??= _run().whenComplete(() => _task = null);
  }

  void cancel() {
    if (running && !_abort.isCompleted) _abort.complete();
  }

  void _set(DiagnosticStep step, DiagnosticResult value) {
    if (_disposed) return;
    _results[step] = value;
    notifyListeners();
  }

  Future<T> _wait<T>(Future<T> request) => Future.any([
    request.timeout(timeout),
    _abort.future.then<T>((_) => throw http.RequestAbortedException()),
  ]);
  Future<VideoPage> _page({String? keyword}) {
    final repo = repository;
    return repo is HealthAwareVideoRepository
        ? _wait(
            (repo as HealthAwareVideoRepository).fetchPageWithHealth(
              source,
              keyword: keyword,
              timeout: timeout,
              abortTrigger: _abort.future,
            ),
          )
        : _wait(
            health.observe(
              source,
              keyword == null ? SourceCapability.list : SourceCapability.search,
              () => repo.fetchPage(source, keyword: keyword),
              timeout: timeout,
              abortTrigger: _abort.future,
            ),
          );
  }

  Future<T> _metadata<T>(
    SourceCapability capability,
    Future<T> Function() request,
  ) => repository is HealthAwareVideoRepository
      ? _wait(request())
      : _wait(
          health.observe(
            source,
            capability,
            request,
            timeout: timeout,
            abortTrigger: _abort.future,
          ),
        );

  Future<T> _step<T>(
    DiagnosticStep step,
    Future<T> Function() request,
    String success,
  ) async {
    _set(
      step,
      DiagnosticResult(DiagnosticStatus.running, switch (step) {
        DiagnosticStep.search => '正在选取测试影片…',
        DiagnosticStep.detail => '正在获取详情…',
        DiagnosticStep.playback => '正在解析播放地址…',
      }),
    );
    final watch = Stopwatch()..start();
    try {
      final value = await request();
      if (_abort.isCompleted) throw http.RequestAbortedException();
      if (_results[step]!.status == DiagnosticStatus.running) {
        _set(
          step,
          DiagnosticResult(
            DiagnosticStatus.success,
            success,
            elapsedMs: watch.elapsedMilliseconds,
          ),
        );
      } else if (_results[step]!.status == DiagnosticStatus.success) {
        _set(
          step,
          DiagnosticResult(
            DiagnosticStatus.success,
            _results[step]!.message,
            elapsedMs: watch.elapsedMilliseconds,
          ),
        );
      }
      return value;
    } catch (error) {
      final reason = SourceHealthService.classifyError(error);
      _set(
        step,
        DiagnosticResult(
          reason == SourceFailureReason.cancelled
              ? DiagnosticStatus.cancelled
              : error is _DiagnosticSkipped
              ? DiagnosticStatus.skipped
              : DiagnosticStatus.failure,
          reason == SourceFailureReason.cancelled
              ? '已取消'
              : error is _DiagnosticSkipped
              ? error.message
              : switch (reason) {
                  SourceFailureReason.timeout => '请求超时，可重新检测',
                  SourceFailureReason.denied => '访问被拒绝',
                  SourceFailureReason.rateLimited => '请求过于频繁，请稍后重试',
                  SourceFailureReason.connection => '网络连接失败',
                  _ => '检测失败，可重新检测',
                },
          elapsedMs: watch.elapsedMilliseconds,
        ),
      );
      rethrow;
    }
  }

  Future<void> _run() async {
    _abort = Completer<void>();
    running = true;
    sampleTitle = null;
    for (final step in DiagnosticStep.values) {
      _results[step] = const DiagnosticResult(DiagnosticStatus.waiting, '等待检测');
    }
    notifyListeners();
    try {
      final sample = await _step<Video?>(DiagnosticStep.search, () async {
        final VideoPage page;
        try {
          page = await _page();
        } catch (error) {
          if (SourceHealthService.classifyError(error) ==
              SourceFailureReason.cancelled) {
            rethrow;
          }
          throw const _DiagnosticSkipped('获取测试影片失败，搜索未检测');
        }
        final seed = page.items
            .where((v) => v.sourceId == source.id && v.title.trim().isNotEmpty)
            .firstOrNull;
        if (seed == null) throw const _DiagnosticSkipped('没有测试影片，后续未检测');
        sampleTitle = seed.title;
        if (!source.search) {
          _set(
            DiagnosticStep.search,
            const DiagnosticResult(DiagnosticStatus.skipped, '该来源不支持搜索，使用列表样本'),
          );
          return seed;
        }
        _set(
          DiagnosticStep.search,
          const DiagnosticResult(DiagnosticStatus.running, '正在搜索测试影片…'),
        );
        final found = await _page(keyword: seed.title.trim());
        final selected = found.items
            .where((v) => v.sourceId == source.id)
            .firstOrNull;
        if (selected == null) {
          _set(
            DiagnosticStep.search,
            const DiagnosticResult(DiagnosticStatus.success, '搜索正常，未找到匹配影片'),
          );
        } else {
          sampleTitle = selected.title;
        }
        return selected;
      }, '搜索正常');
      if (sample == null) return;
      final detail = await _step(
        DiagnosticStep.detail,
        () => _metadata(
          SourceCapability.detail,
          () => repository.fetchDetail(source, sample.ref, forceRefresh: true),
        ),
        '详情正常',
      );
      await _step(DiagnosticStep.playback, () async {
        final playable = await _metadata(
          SourceCapability.resolve,
          () => repository.resolvePlayback(source, detail.ref),
        );
        final episodes = [
          ...playable.episodes,
          ...playable.playbackLines.expand((line) => line.episodes),
        ];
        final episode = episodes
            .where((e) => e.url.trim().isNotEmpty)
            .firstOrNull;
        if (episode == null) throw const _DiagnosticSkipped('样本没有播放地址，未检测媒体');
        final uri = Uri.tryParse(episode.url);
        if (uri == null) throw const _DiagnosticSkipped('播放地址需实际播放验证');
        _set(
          DiagnosticStep.playback,
          const DiagnosticResult(DiagnosticStatus.running, '正在检查媒体入口…'),
        );
        final message = await _wait(
          mediaProbe.check(uri, abortTrigger: _abort.future),
        );
        _set(
          DiagnosticStep.playback,
          DiagnosticResult(DiagnosticStatus.success, message),
        );
      }, '媒体入口可访问，尚未实播');
    } catch (_) {
      // Each failed step owns a sanitized result. Never run dependent steps.
    } finally {
      if (!_disposed) {
        for (final step in DiagnosticStep.values) {
          if (_results[step]!.status == DiagnosticStatus.waiting) {
            _results[step] = const DiagnosticResult(
              DiagnosticStatus.skipped,
              '前序步骤未完成，未检测',
            );
          }
        }
        running = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    cancel();
    _disposed = true;
    super.dispose();
  }
}

class _DiagnosticSkipped implements Exception {
  const _DiagnosticSkipped(this.message);
  final String message;
}

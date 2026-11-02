import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../playback/trace/playback_trace_config.dart';

/// Extract known failure signatures, never raw messages, URLs or native details.
Map<String, Object?> diagnosticErrorFields(Object error) {
  final text = error is PlatformException
      ? '${error.message} ${error.details}'
      : error.toString();
  final signatures = <String>[
    'CERTIFICATE_VERIFY_FAILED',
    'SSLHandshakeException',
    'CertPathValidatorException',
    'UnknownHostException',
    'Failed host lookup',
    'Connection refused',
    'Connection reset',
    'Network is unreachable',
    'DecoderInitializationException',
    'MediaCodecVideoRenderer',
    'MediaCodecAudioRenderer',
    'MediaCodecDecoderException',
    'UnrecognizedInputFormatException',
    'ParserException',
    'CleartextNotPermittedException',
    'CLEARTEXT communication',
  ].where((s) => text.toLowerCase().contains(s.toLowerCase())).toList();
  final status = RegExp(
    r'(?:Response code:|HTTP(?: status)?)[ :]*(\d{3})\b',
    caseSensitive: false,
  ).firstMatch(text)?.group(1);
  final category = error is TimeoutException
      ? 'timeout'
      : error is HandshakeException ||
            RegExp(
              r'certificate|sslhandshake|certpath|handshakeexception',
              caseSensitive: false,
            ).hasMatch(text)
      ? 'tls'
      : RegExp(
          r'failed host lookup|unknownhostexception|name or service not known',
          caseSensitive: false,
        ).hasMatch(text)
      ? 'dns'
      : RegExp(r'decoder|mediacodec', caseSensitive: false).hasMatch(text)
      ? 'decoder'
      : RegExp(
          r'unrecognizedinputformat|parserexception',
          caseSensitive: false,
        ).hasMatch(text)
      ? 'format'
      : RegExp(r'cleartext', caseSensitive: false).hasMatch(text)
      ? 'cleartext'
      : status != null
      ? 'http'
      : error is http.RequestAbortedException
      ? 'cancelled'
      : error is SocketException || error is http.ClientException
      ? 'connection'
      : 'unknown';
  return {
    'errorType': error.runtimeType.toString(),
    'category': category,
    if (signatures.isNotEmpty) 'signatures': signatures,
    if (status != null) 'statusCode': int.parse(status),
    if (error is SocketException && error.osError != null)
      'osErrorCode': error.osError!.errorCode,
    if (error is PlatformException && error.code == 'VideoError')
      'platformCode': 'VideoError',
  };
}

/// Callers pass structured, non-secret fields only. Logging is best effort.
void writeDiagnostic(String tag, Map<String, Object?> fields) {
  if (!PlaybackTraceConfig.enabled) return;
  try {
    debugPrint(
      '$tag ${jsonEncode({'time': DateTime.now().toUtc().toIso8601String(), ...fields})}',
    );
  } catch (_) {}
}

http.Client createDiagnosticClient(String area) {
  final client = http.Client();
  return PlaybackTraceConfig.enabled
      ? DiagnosticHttpClient(client, area: area)
      : client;
}

/// Observes transport failures before adapters replace them with UI messages.
/// Bodies remain streamed; request headers, paths, queries and bodies are never
/// logged. Successful requests are sampled to bound playback log volume.
class DiagnosticHttpClient extends http.BaseClient {
  DiagnosticHttpClient(
    this._inner, {
    required this.area,
    this.enabled = PlaybackTraceConfig.enabled,
    void Function(String)? log,
  }) : _log = log ?? debugPrint;

  final http.Client _inner;
  final String area;
  final bool enabled;
  final void Function(String) _log;
  static int _sequence = 0;
  int _requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!enabled) return _inner.send(request);
    final id = ++_sequence;
    final sampled = ++_requests <= 40;
    final clock = Stopwatch()..start();
    final endpoint = {
      'requestId': id,
      'area': area,
      'method': request.method,
      'scheme': request.url.scheme,
      'host': request.url.host,
      'port': request.url.port,
    };
    void emit(String event, Map<String, Object?> fields) {
      try {
        _log(
          'JIVE_NETWORK_TRACE ${jsonEncode({'time': DateTime.now().toUtc().toIso8601String(), ...endpoint, 'event': event, 'elapsedMs': clock.elapsedMilliseconds, ...fields})}',
        );
      } catch (_) {}
    }

    if (sampled) emit('start', const {});
    final http.StreamedResponse response;
    try {
      response = await _inner.send(request);
    } catch (error) {
      emit('requestError', diagnosticErrorFields(error));
      rethrow;
    }
    final effectiveUrl = response is http.BaseResponseWithUrl
        ? (response as http.BaseResponseWithUrl).url
        : request.url;
    final report = sampled || response.statusCode >= 400;
    if (report) {
      emit('headers', {
        'statusCode': response.statusCode,
        'responseHost': effectiveUrl.host,
        'responseScheme': effectiveUrl.scheme,
        'responsePort': effectiveUrl.port,
      });
    }
    Stream<List<int>> observeBody() async* {
      var bytes = 0;
      int? firstByteMs;
      var outcome = 'cancelled';
      try {
        await for (final chunk in response.stream) {
          if (chunk.isNotEmpty) firstByteMs ??= clock.elapsedMilliseconds;
          bytes += chunk.length;
          yield chunk;
        }
        outcome = 'complete';
      } catch (error) {
        outcome = 'bodyError';
        emit(outcome, {
          'statusCode': response.statusCode,
          'bytes': bytes,
          ...diagnosticErrorFields(error),
        });
        rethrow;
      } finally {
        if (report && outcome != 'bodyError') {
          emit(outcome, {
            'statusCode': response.statusCode,
            'bytes': bytes,
            if (firstByteMs != null) 'firstByteMs': firstByteMs,
          });
        }
      }
    }

    return _DiagnosticResponse(observeBody(), response, effectiveUrl);
  }

  @override
  void close() => _inner.close();
}

class _DiagnosticResponse extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  _DiagnosticResponse(
    Stream<List<int>> body,
    http.StreamedResponse original,
    this.url,
  ) : super(
        body,
        original.statusCode,
        contentLength: original.contentLength,
        request: original.request,
        headers: original.headers,
        isRedirect: original.isRedirect,
        persistentConnection: original.persistentConnection,
        reasonPhrase: original.reasonPhrase,
      );

  @override
  final Uri url;
}

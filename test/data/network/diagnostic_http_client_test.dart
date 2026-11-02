import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/network/diagnostic_http_client.dart';

void main() {
  test('preserves effective response URL after an HTTP redirect', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path == '/redirect') {
        request.response.statusCode = 302;
        request.response.headers.set('location', '/media?token=private');
      } else {
        request.response.write('media');
      }
      await request.response.close();
    });
    final logs = <String>[];
    final client = DiagnosticHttpClient(
      http.Client(),
      area: 'test',
      enabled: true,
      log: logs.add,
    );
    try {
      final response = await client.send(
        http.Request(
          'GET',
          Uri.parse('http://127.0.0.1:${server.port}/redirect'),
        ),
      );
      expect(response, isA<http.BaseResponseWithUrl>());
      expect((response as http.BaseResponseWithUrl).url.path, '/media');
      expect(await response.stream.bytesToString(), 'media');
      expect(logs.join(), isNot(contains('private')));
    } finally {
      client.close();
      await server.close(force: true);
    }
  });

  test('forwards abortable requests to the actual transport', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final received = Completer<void>();
    server.listen((_) => received.complete());
    final logs = <String>[];
    final client = DiagnosticHttpClient(
      http.Client(),
      area: 'test',
      enabled: true,
      log: logs.add,
    );
    final abort = Completer<void>();
    try {
      final pending = client.send(
        http.AbortableRequest(
          'GET',
          Uri.parse('http://127.0.0.1:${server.port}'),
          abortTrigger: abort.future,
        ),
      );
      final check = expectLater(
        pending,
        throwsA(isA<http.RequestAbortedException>()),
      );
      await received.future;
      abort.complete();
      await check;
      expect(logs.last, contains('"category":"cancelled"'));
    } finally {
      client.close();
      await server.close(force: true);
    }
  });

  test(
    'cancelling a body subscription cancels upstream without buffering',
    () async {
      final cancelled = Completer<void>();
      final body = StreamController<List<int>>(
        onCancel: () => cancelled.complete(),
      );
      final client = DiagnosticHttpClient(
        MockClient.streaming(
          (_, _) async => http.StreamedResponse(body.stream, 200),
        ),
        area: 'test',
        enabled: true,
        log: (_) {},
      );
      final response = await client.send(
        http.Request('GET', Uri.parse('https://example.com')),
      );
      final first = response.stream.first;
      body.add([1, 2, 3]);
      expect(await first, [1, 2, 3]);
      await cancelled.future;
      await body.close();
      client.close();
    },
  );

  test('identifies transport and native errors without copying secrets', () {
    final cases = <(Object, String)>[
      (http.ClientException('Failed host lookup: secret.example'), 'dns'),
      (const HandshakeException('CERTIFICATE_VERIFY_FAILED secret'), 'tls'),
      (TimeoutException('https://secret.example?token=private'), 'timeout'),
      (
        const SocketException('refused', osError: OSError('secret', 111)),
        'connection',
      ),
      (
        PlatformException(
          code: 'VideoError',
          message:
              'DecoderInitializationException https://secret.example/private',
        ),
        'decoder',
      ),
      (
        PlatformException(
          code: 'VideoError',
          message: 'Response code: 403 https://secret.example?token=private',
        ),
        'http',
      ),
    ];
    for (final (error, category) in cases) {
      final fields = diagnosticErrorFields(error);
      expect(fields['category'], category);
      expect(jsonEncode(fields), isNot(contains('secret')));
      expect(jsonEncode(fields), isNot(contains('private')));
    }
    expect(diagnosticErrorFields(cases[3].$1)['osErrorCode'], 111);
    expect(diagnosticErrorFields(cases.last.$1)['statusCode'], 403);
  });

  test('preserves response while logging only endpoint and timings', () async {
    final logs = <String>[];
    final client = DiagnosticHttpClient(
      MockClient(
        (request) async =>
            http.Response('hello', 206, headers: {'x-test': 'yes'}),
      ),
      area: 'test',
      enabled: true,
      log: logs.add,
    );
    final response = await client.get(
      Uri.parse('https://user:password@example.com/private/path?token=secret'),
      headers: {'Authorization': 'Bearer private'},
    );
    expect(response.statusCode, 206);
    expect(response.body, 'hello');
    expect(response.headers['x-test'], 'yes');
    final events = logs
        .map(
          (line) =>
              jsonDecode(line.substring(line.indexOf('{')))
                  as Map<String, dynamic>,
        )
        .toList();
    expect(events.map((event) => event['event']), [
      'start',
      'headers',
      'complete',
    ]);
    expect(events.last['bytes'], 5);
    expect(events.last['host'], 'example.com');
    expect(events.last['statusCode'], 206);
    for (final secret in [
      'user:',
      'password',
      '/private',
      'token',
      'secret',
      'Authorization',
      'Bearer',
    ]) {
      expect(logs.join(), isNot(contains(secret)));
    }
    client.close();
  });

  test(
    'logs transport failure before adapter sanitization and rethrows it',
    () async {
      final logs = <String>[];
      final failure = http.ClientException(
        'Failed host lookup: secret.example',
      );
      final client = DiagnosticHttpClient(
        MockClient((_) async => throw failure),
        area: 'source',
        enabled: true,
        log: logs.add,
      );
      await expectLater(
        client.get(Uri.parse('https://example.com')),
        throwsA(same(failure)),
      );
      expect(logs.last, contains('"category":"dns"'));
      expect(logs.join(), isNot(contains('secret')));
      client.close();
    },
  );

  test('logs body stream failure and preserves the original error', () async {
    final logs = <String>[];
    final failure = const SocketException('connection reset');
    final client = DiagnosticHttpClient(
      MockClient.streaming(
        (_, _) async =>
            http.StreamedResponse(Stream<List<int>>.error(failure), 200),
      ),
      area: 'playback',
      enabled: true,
      log: logs.add,
    );
    final response = await client.send(
      http.Request('GET', Uri.parse('https://example.com')),
    );
    await expectLater(response.stream.toBytes(), throwsA(same(failure)));
    expect(logs.last, contains('"event":"bodyError"'));
    client.close();
  });

  test(
    'disabled tracing emits nothing and logger failure does not break HTTP',
    () async {
      final logs = <String>[];
      final client = DiagnosticHttpClient(
        MockClient((_) async => http.Response('ok', 200)),
        area: 'test',
        enabled: false,
        log: logs.add,
      );
      expect((await client.get(Uri.parse('https://example.com'))).body, 'ok');
      expect(logs, isEmpty);
      client.close();
      final brokenLogger = DiagnosticHttpClient(
        MockClient((_) async => http.Response('ok', 200)),
        area: 'test',
        enabled: true,
        log: (_) => throw StateError('logger failed'),
      );
      expect(
        (await brokenLogger.get(Uri.parse('https://example.com'))).body,
        'ok',
      );
      brokenLogger.close();
    },
  );
}

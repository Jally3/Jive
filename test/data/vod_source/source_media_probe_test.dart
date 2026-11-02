import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jive/data/vod_source/source_diagnostic.dart';

void main() {
  final uri = Uri.parse('https://cdn.test/video');
  Future<void> never() => Completer<void>().future;
  test(
    'valid HLS is reported as a reachable playlist rather than successful playback',
    () async {
      final probe = HttpSourceMediaProbe(
        clientFactory: () => MockClient((request) async {
          expect(request.headers['range'], 'bytes=0-65535');
          return http.Response('#EXTM3U\n#EXTINF:5,\nsegment.ts', 200);
        }),
      );
      expect(await probe.check(uri, abortTrigger: never()), '播放清单可访问，尚未实播');
    },
  );
  test('HTTP 200 HTML is not reported as reachable media', () async {
    final probe = HttpSourceMediaProbe(
      clientFactory: () => MockClient(
        (_) async => http.Response(
          '<html>access denied</html>',
          200,
          headers: {'content-type': 'text/html'},
        ),
      ),
    );
    await expectLater(probe.check(uri, abortTrigger: never()), throwsException);
  });
  test('empty video response does not pass the media check', () async {
    final probe = HttpSourceMediaProbe(
      clientFactory: () => MockClient(
        (_) async =>
            http.Response('', 200, headers: {'content-type': 'video/mp4'}),
      ),
    );
    await expectLater(probe.check(uri, abortTrigger: never()), throwsException);
  });
  test(
    'range-ignoring server is stopped after a bounded prefix without waiting for EOF',
    () async {
      var cancelled = false;
      final body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      final prefix = List<int>.filled(HttpSourceMediaProbe.maxBytes + 4096, 0);
      prefix.setRange(4, 8, ascii.encode('ftyp'));
      body.add(prefix);
      final client = _StreamClient(body.stream);
      final probe = HttpSourceMediaProbe(clientFactory: () => client);
      expect(await probe.check(uri, abortTrigger: never()), '媒体入口可访问，尚未实播');
      expect(cancelled, true);
      expect(client.closed, true);
      await body.close();
    },
  );
  test('cancellation closes an in-flight probe promptly', () async {
    final abort = Completer<void>();
    final body = StreamController<List<int>>();
    final client = _StreamClient(body.stream);
    final probe = HttpSourceMediaProbe(clientFactory: () => client);
    final result = probe.check(uri, abortTrigger: abort.future);
    abort.complete();
    await expectLater(result, throwsA(isA<http.RequestAbortedException>()));
    expect(client.closed, true);
    unawaited(body.close());
  });
}

class _StreamClient extends http.BaseClient {
  _StreamClient(this.stream);
  final Stream<List<int>> stream;
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(stream, 200);
  @override
  void close() {
    closed = true;
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/detail/detail_more_sources_sheet.dart';
import 'package:jive/features/detail/detail_source_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Repository implements VideoRepository {
  final gates = <String, Completer<VideoPage>>{};
  @override
  Future<VideoPage> fetchPage(
    VodSource source, {
    int page = 1,
    int? categoryId,
    String? keyword,
  }) => (gates[source.id] = Completer<VideoPage>()).future;
  @override
  Future<Video> fetchDetail(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) async => Video(id: ref.sourceVideoId, title: '影片', sourceId: source.id);
  @override
  Future<Video> resolvePlayback(
    VodSource source,
    VideoRef ref, {
    bool forceRefresh = false,
  }) => fetchDetail(source, ref);
  @override
  Future<List<VideoCategory>> fetchCategories(VodSource source) async => [];

  void finish(
    String id, {
    bool found = false,
    bool ambiguous = false,
    bool failed = false,
  }) {
    if (failed) {
      gates[id]!.completeError(const VideoDataException('网络失败'));
      return;
    }
    gates[id]!.complete(
      VideoPage(
        items: [
          if (found || ambiguous) Video(id: '1', title: '影片', sourceId: id),
          if (ambiguous) Video(id: '2', title: '影片', sourceId: id),
        ],
        page: 1,
        pageCount: 1,
      ),
    );
  }
}

Finder row(String id) => find.byKey(ValueKey('detail-source-$id'));
Finder get sourceList => find.descendant(
  of: find.byType(DetailMoreSourcesSheet),
  matching: find.byType(ListView),
);
ScrollableState listState(WidgetTester tester) => tester.state(
  find.descendant(of: sourceList, matching: find.byType(Scrollable)),
);

Future<
  ({
    DetailSourceController controller,
    _Repository repository,
    List<String> tapped,
  })
>
mountSheet(WidgetTester tester, {int count = 5, double height = 1000}) async {
  tester.view.physicalSize = Size(400, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final sources = [
    for (var i = 0; i < count; i++)
      VodSource(
        id: String.fromCharCode(97 + i),
        name: '来源${String.fromCharCode(97 + i)}',
        baseUri: Uri.parse('https://s$i.example/api'),
        adapterType: 'mac_cms_v10',
        priority: i,
      ),
  ];
  final repository = _Repository();
  final controller = DetailSourceController(
    repository: repository,
    registry: VodSourceRegistry(sources, const {}),
    initialVideo: const Video(id: '1', title: '影片', sourceId: 'a'),
  );
  addTearDown(controller.dispose);
  final tapped = <String>[];
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: DetailMoreSourcesSheet(
            sources: sources,
            controller: controller,
            onSourceTap: tapped.add,
            onDetectAll: () => controller.detectOtherSources(all: true),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, repository: repository, tapped: tapped);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'an empty source moves last while the three-source batch is still running',
    (tester) async {
      final h = await mountSheet(tester);
      final work = h.controller.detectOtherSources(all: true);
      h.repository.finish('b');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(h.controller.detectionProgress.value.running, isTrue);
      expect(
        tester.getTopLeft(row('a')).dy,
        lessThan(tester.getTopLeft(row('c')).dy),
      );
      expect(
        tester.getTopLeft(row('e')).dy,
        lessThan(tester.getTopLeft(row('b')).dy),
      );
      for (final id in ['c', 'd', 'e']) {
        h.repository.finish(id, found: true);
      }
      await work;
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'pressing a row defers its move and releasing still taps the intended source',
    (tester) async {
      final h = await mountSheet(tester);
      final press = await tester.startGesture(tester.getCenter(row('b')));
      final work = h.controller.retryDetection('b');
      h.repository.finish('b');
      await work;
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        tester.getTopLeft(row('b')).dy,
        lessThan(tester.getTopLeft(row('c')).dy),
      );
      await press.up();
      await tester.pumpAndSettle();
      expect(h.tapped, ['b']);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(
        tester.getTopLeft(row('e')).dy,
        lessThan(tester.getTopLeft(row('b')).dy),
      );
    },
  );

  testWidgets(
    'ambiguous and failed requests move last and a successful retry restores order',
    (tester) async {
      final h = await mountSheet(tester);
      var work = h.controller.retryDetection('b');
      h.repository.finish('b');
      await work;
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(
        tester.getTopLeft(row('e')).dy,
        lessThan(tester.getTopLeft(row('b')).dy),
      );
      work = h.controller.retryDetection('c');
      h.repository.finish('c', ambiguous: true);
      await work;
      work = h.controller.retryDetection('d');
      h.repository.finish('d', failed: true);
      await work;
      work = h.controller.retryDetection('b');
      h.repository.finish('b', found: true);
      await work;
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(
        tester.getTopLeft(row('b')).dy,
        lessThan(tester.getTopLeft(row('e')).dy),
      );
      expect(
        tester.getTopLeft(row('e')).dy,
        lessThan(tester.getTopLeft(row('c')).dy),
      );
      expect(
        tester.getTopLeft(row('e')).dy,
        lessThan(tester.getTopLeft(row('d')).dy),
      );
      expect(h.controller.unavailableSourceIds.value, ['c', 'd']);
    },
  );

  testWidgets(
    'moving an offscreen empty row keeps the visible normal row anchored',
    (tester) async {
      final h = await mountSheet(tester, count: 12, height: 600);
      final extent = tester.widget<ListView>(sourceList).itemExtent!;
      listState(tester).position.jumpTo(extent * 3 + 12);
      await tester.pumpAndSettle();
      final before = tester.getTopLeft(row('d')).dy;
      final work = h.controller.retryDetection('b');
      h.repository.finish('b');
      await work;
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.getTopLeft(row('d')).dy, closeTo(before, .1));
      expect(listState(tester).position.pixels, closeTo(extent * 2 + 12, .1));
    },
  );

  testWidgets(
    'dragging delays reorder until scrolling and touch have both ended',
    (tester) async {
      final h = await mountSheet(tester, count: 12, height: 600);
      final extent = tester.widget<ListView>(sourceList).itemExtent!;
      listState(tester).position.jumpTo(extent * 2 + 12);
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(tester.getCenter(sourceList));
      await gesture.moveBy(const Offset(0, -50));
      await tester.pump();
      final before = tester.getTopLeft(row('d')).dy;
      final offset = listState(tester).position.pixels;
      final work = h.controller.retryDetection('b');
      h.repository.finish('b');
      await work;
      await tester.pump(const Duration(milliseconds: 350));
      expect(listState(tester).position.pixels, offset);
      expect(tester.getTopLeft(row('d')).dy, before);
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(listState(tester).position.pixels, closeTo(offset - extent, .1));
      expect(tester.getTopLeft(row('d')).dy, closeTo(before, .1));
    },
  );

  testWidgets(
    'a pending source switch defers reorder until the switch finishes',
    (tester) async {
      final h = await mountSheet(tester);
      final empty = h.controller.retryDetection('b');
      h.repository.finish('b');
      await empty;
      final switching = h.controller.switchSource('d');
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        tester.getTopLeft(row('b')).dy,
        lessThan(tester.getTopLeft(row('c')).dy),
      );
      h.repository.finish('d');
      expect(await switching, isFalse);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(
        tester.getTopLeft(row('e')).dy,
        lessThan(tester.getTopLeft(row('b')).dy),
      );
      expect(
        tester.getTopLeft(row('b')).dy,
        lessThan(tester.getTopLeft(row('d')).dy),
      );
    },
  );

  testWidgets('a recovered result cancels an unapplied empty-source move', (
    tester,
  ) async {
    final h = await mountSheet(tester);
    var work = h.controller.retryDetection('b');
    h.repository.finish('b');
    await work;
    await tester.pump(const Duration(milliseconds: 50));
    work = h.controller.retryDetection('b');
    h.repository.finish('b', found: true);
    await work;
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.getTopLeft(row('b')).dy,
      lessThan(tester.getTopLeft(row('c')).dy),
    );
    expect(h.controller.unavailableSourceIds.value, isEmpty);
  });

  testWidgets(
    'disposing the sheet cancels a pending move and ignores late detection',
    (tester) async {
      final h = await mountSheet(tester);
      final work = h.controller.retryDetection('b');
      await tester.pumpWidget(const SizedBox.shrink());
      h.repository.finish('b');
      await work;
      await tester.pump(const Duration(milliseconds: 400));
      expect(h.controller.unavailableSourceIds.value, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}

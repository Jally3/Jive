import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/video_repository.dart';
import 'package:jive/data/vod_source/source_diagnostic.dart';
import 'package:jive/shared/source_health_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/vod_source/source_diagnostic_test.dart'
    show Repo, Probe, source;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  Future<Repo> mount(
    WidgetTester tester, {
    double scale = 1,
    bool autoStart = false,
  }) async {
    final repo = Repo();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          videoRepositoryProvider.overrideWithValue(repo),
          sourceMediaProbeProvider.overrideWithValue(Probe()),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSourceHealthDialog(
                  context,
                  source: source,
                  autoStart: autoStart,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    return repo;
  }

  testWidgets(
    'history opens without requests; one tap runs automatically without a keyword field',
    (tester) async {
      final repo = await mount(tester);
      expect(repo.calls, isEmpty);
      expect(find.text('恢复自动尝试'), findsNothing);
      expect(find.text('重试搜索'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();
      expect(repo.calls, ['list', 'search:样本影片', 'detail', 'resolve']);
      expect(find.textContaining('媒体入口可访问，尚未实播'), findsOneWidget);
      expect(find.text('清除健康记录'), findsNothing);
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('清除健康记录'), findsOneWidget);
    },
  );
  testWidgets(
    'narrow large text keeps bottom actions side by side and content scrollable',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await mount(tester, scale: 1.6, autoStart: true);
      expect(tester.takeException(), isNull);
      final retry = tester.getRect(find.text('重新检测'));
      final close = tester.getRect(find.text('关闭'));
      expect((retry.center.dy - close.center.dy).abs(), lessThan(3));
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
}

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/vod_source/local_vod_sources.dart';
import 'package:jive/domain/vod_source.dart';
import 'package:jive/features/settings/local_source_import.dart';

void main() {
  testWidgets('unavailable native picker does not blame the JSON file', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: LocalSourceImportButton(
              pickFile: () async => throw StateError('picker unavailable'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('导入 JSON'));
    await tester.pumpAndSettle();
    expect(find.text('无法打开系统文件选择器，请重试'), findsOneWidget);
    expect(
      tester.widget<TextButton>(find.byType(TextButton)).onPressed,
      isNotNull,
    );
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });
  testWidgets(
    'conflicts start unchecked; cancel discards and confirm returns only checked IDs',
    (tester) async {
      final local = [
        for (final id in ['one', 'two'])
          VodSource.fromJson({'id': id, 'baseUri': 'https://old.test'}),
      ];
      final preview = LocalImportPreview.parse(
        jsonEncode({
          'sources': [
            for (final source in local)
              {...source.toJson(), 'baseUri': 'https://new.test'},
          ],
        }),
        {},
        local,
      );
      Set<String>? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<Set<String>>(
                  context: context,
                  builder: (_) => LocalSourceImportDialog(
                    name: 'sources.json',
                    preview: preview,
                  ),
                );
              },
              child: const Text('导入'),
            ),
          ),
        ),
      );
      for (final cancel in [true, false]) {
        await tester.tap(find.text('导入'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        await tester.tap(find.text('更新 one 的地址'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(cancel ? '取消' : '更新 1 个'));
        await tester.pumpAndSettle();
        expect(result, cancel ? isNull : equals({'one'}));
      }
    },
  );
}

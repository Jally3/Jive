import 'package:flutter_test/flutter_test.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/domain/search_identity.dart';

Video video(
  String title, {
  String year = '2026',
  String category = '大陆综艺',
  String remarks = '',
}) => Video(
  id: 'v',
  sourceId: 'a',
  title: title,
  year: year,
  category: category,
  remarks: remarks,
);

void main() {
  group('complete identity', () {
    test('Unicode punctuation retains conflicting English season evidence', () {
      for (final remarks in [
        'S03《完结》',
        'S03“完结”',
        'Season 3。',
        'Season 3：完结',
      ]) {
        expect(
          searchIdentity(video('X S04', remarks: remarks)),
          isNull,
          reason: remarks,
        );
      }
    });
    test('comma-separated English season collections remain independent', () {
      for (final remarks in ['S04,S05', 'Season 4，Season 5']) {
        expect(
          searchIdentity(video('X S04', remarks: remarks)),
          isNull,
          reason: remarks,
        );
      }
    });
    for (final pair in [
      ('现在就出发第四季', '现在就出发第4季'),
      ('现在就出发第四季', '现在就出发4季'),
      ('X（第四季）', 'X[第04季]'),
      ('X Season 4', 'X S04'),
      ('X 第 ４ 季', 'X第4季 HD'),
      ('X第十一季', 'X第11季'),
      ('X第二十四季', 'X第24季'),
    ]) {
      test('equivalent identity for ${pair.$1} and ${pair.$2}', () {
        final identity = searchIdentity(video(pair.$1));
        expect(identity, isNotNull);
        expect(searchIdentity(video(pair.$2)), identity);
      });
    }
    for (final pair in [
      ('X第四季', 'X第三季'),
      ('X第四季', 'X'),
      ('三体', '3体'),
      ('一九四二', '1942'),
      ('X第四季', 'X第四季预告'),
      ('X第四季', 'X第4季导演剪辑版'),
      ('ExampleS4', 'Example S4'),
    ]) {
      test('different identities for ${pair.$1} and ${pair.$2}', () {
        expect(
          searchIdentity(video(pair.$1)),
          isNot(searchIdentity(video(pair.$2))),
        );
      });
    }
    test('requires known matching year and content type', () {
      final identity = searchIdentity(video('X第四季'));
      expect(searchIdentity(video('X第4季', year: '2025')), isNot(identity));
      expect(searchIdentity(video('X第4季', category: '电影')), isNot(identity));
      for (final year in ['', '0', '2025-2026']) {
        expect(searchIdentity(video('X第四季', year: year)), isNull);
      }
      expect(searchIdentity(video('X第四季', category: '未知')), isNull);
      expect(searchIdentity(video('第四季')), isNull);
    });
    test(
      'normalizes season evidence across fields without filling title season',
      () {
        final identity = searchIdentity(video('X第四季'));
        expect(searchIdentity(video('X第4季', remarks: '第四季')), identity);
        expect(searchIdentity(video('X第4季', remarks: '第4季更新至8期')), identity);
        expect(searchIdentity(video('X第4季', remarks: 'Ｓｅａｓｏｎ ４')), identity);
        expect(searchIdentity(video('X', remarks: '第四季')), isNot(identity));
        expect(searchIdentity(video('X第四季', remarks: '第三季')), isNull);
        expect(searchIdentity(video('X第四季', category: '大陆综艺 第三季')), isNull);
      },
    );
    test(
      'preserves language cut and extra markers; progress is not identity',
      () {
        expect(
          searchIdentity(video('X第四季', remarks: '更新至8期')),
          searchIdentity(video('X第4季', remarks: '更新至7期')),
        );
        final original = searchIdentity(video('X第四季'));
        for (final remarks in [
          'HD国语',
          'HD粤语',
          '普通话',
          '导演剪辑版',
          '解说',
          '预告',
          '花絮',
        ]) {
          expect(
            searchIdentity(video('X第4季', remarks: remarks)),
            isNot(original),
          );
        }
        expect(
          searchIdentity(video('X第四季', remarks: 'HD国语')),
          isNot(searchIdentity(video('X第4季', remarks: 'HD粤语'))),
        );
      },
    );
    for (final marker in [
      '第0季',
      '第一百季',
      '第100季',
      '第零四季',
      '第两季',
      '第-1季',
      'Season 100',
      'S00',
      'Season -1',
      '第一季至第四季',
      '第1-4季',
      'Season 1-4',
      'S01-S04',
      '第三季第四季',
    ]) {
      test('rejects unsafe season evidence $marker in title or metadata', () {
        expect(searchIdentity(video('X $marker')), isNull);
        expect(searchIdentity(video('X第四季', remarks: marker)), isNull);
      });
    }
    test('does not read season abbreviations inside words', () {
      expect(
        searchIdentity(video('X第四季', remarks: 'ExampleS3')),
        searchIdentity(video('X第4季')),
      );
    });
  });
  group('structured title', () {
    for (final title in [
      '现在就出发第四季',
      '现在就出发第4季',
      '现在就出发（第四季）',
      '现在就出发[第04季]',
      '现在就出发【第四季】',
      '现在就出发 Season 4',
      '现在就出发 S04',
      '现在就出发(S4)',
      '现在就出发 第 ４ 季',
      '现在就出发第4季 HD',
    ]) {
      test('extracts the same season from $title', () {
        final parsed = parseSearchTitle(title);
        expect(parsed.baseTitle, '现在就出发');
        expect(parsed.seasonNumber, 4);
        expect(parsed.hasConflictingSeason, isFalse);
      });
    }
    for (final entry in {
      '十': 10,
      '十一': 11,
      '十九': 19,
      '二十': 20,
      '二十四': 24,
      '九十九': 99,
    }.entries) {
      test('converts canonical Chinese season ${entry.key}', () {
        expect(parseSearchTitle('X第${entry.key}季').seasonNumber, entry.value);
      });
    }
    for (final title in [
      '三体',
      '一九四二',
      '四季',
      'X第4期',
      'X第4部',
      'ExampleS4',
      'X第四季预告',
      'X第四季导演剪辑版',
      'X(第四季',
      'X第四季)',
      'X2026',
    ]) {
      test('preserves unrecognized title $title', () {
        final parsed = parseSearchTitle(title);
        expect(parsed.seasonNumber, isNull);
        expect(parsed.baseTitle, safeSearchTitle(title));
      });
    }
    test(
      'keeps empty base empty and detects ranges and conflicting seasons',
      () {
        expect(parseSearchTitle('第四季').baseTitle, isEmpty);
        expect(parseSearchTitle('X第一季至第四季').hasConflictingSeason, isTrue);
        expect(parseSearchTitle('X第1-4季').hasConflictingSeason, isTrue);
        expect(parseSearchTitle('X第三季第四季').hasConflictingSeason, isTrue);
      },
    );
    test('preserves safe title normalization', () {
      expect(safeSearchTitle('ＡＢＣ HD'), 'abc');
      expect(safeSearchTitle('ＡＢＣ（1080P）'), 'abc');
    });
  });
}

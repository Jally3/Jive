import 'package:flutter_test/flutter_test.dart';
import 'package:jive/domain/video.dart';
import 'package:jive/features/search/search_group.dart';

Video v(
  String id, {
  String title = '流浪地球',
  String year = '2019',
  String category = '电影',
  String source = 'a',
}) => Video(
  id: id,
  sourceId: source,
  title: title,
  year: year,
  category: category,
);
void main() {
  test('recorded live source titles aggregate into four seasons', () {
    // 2026-11-01, ac=detail search responses; retain matching metadata only.
    final samples = [
      Video(
        id: '10001',
        sourceId: 'demo15',
        title: '现在就出发第4季',
        year: '2026',
        category: '大陆综艺',
        remarks: '更新至20261101期',
      ),
      Video(
        id: '10003',
        sourceId: 'demo15',
        title: '现在就出发第三季',
        year: '2025',
        category: '大陆综艺',
        remarks: '已完结',
      ),
      Video(
        id: '10007',
        sourceId: 'demo15',
        title: '现在就出发',
        year: '2023',
        category: '大陆综艺',
        remarks: '已完结',
      ),
      Video(
        id: '10005',
        sourceId: 'demo15',
        title: '现在就出发第二季',
        year: '2024',
        category: '大陆综艺',
        remarks: '已完结',
      ),
      Video(
        id: '10002',
        sourceId: 'demo01',
        title: '现在就出发第四季',
        year: '2026',
        category: '大陆综艺',
        remarks: '261030直播回放',
      ),
      Video(
        id: '10004',
        sourceId: 'demo01',
        title: '现在就出发第三季',
        year: '2025',
        category: '大陆综艺',
        remarks: '加更名场面特辑',
      ),
      Video(
        id: '10006',
        sourceId: 'demo01',
        title: '现在就出发 第二季',
        year: '2024',
        category: '大陆综艺',
        remarks: '游戏特辑',
      ),
      Video(
        id: '10008',
        sourceId: 'demo01',
        title: '现在就出发',
        year: '2023',
        category: '大陆综艺',
        remarks: '第10期上',
      ),
    ];
    for (final input in [samples, samples.reversed]) {
      final index = SearchGroupIndex()..add(input);
      expect(index.groups.length, 4);
      expect(index.groups.every((group) => group.sourceCount == 2), isTrue);
      expect(
        index.groups.map(
          (group) => group.members.map((v) => v.year).toSet().length,
        ),
        everyElement(1),
      );
      expect(
        index.groups
            .expand((group) => group.members)
            .map((v) => v.globalId)
            .toSet()
            .length,
        8,
      );
    }
  });
  test('equivalent season versions join the first card without moving it', () {
    for (final titles in [
      ['现在就出发第四季', '现在就出发第4季'],
      ['现在就出发第4季', '现在就出发第四季'],
    ]) {
      final index = SearchGroupIndex();
      index.add([v('1', title: titles.first)]);
      final first = index.groups.single;
      final id = first.groupId;
      index.add([v('other', title: '其他影片')]);
      index.add([v('2', title: titles.last, source: 'b')]);
      expect(index.groups.length, 2);
      expect(index.groups.first, same(first));
      expect(first.groupId, id);
      expect(first.firstSeenOrder, 0);
      expect(first.displayMemberId, 'a:1');
      expect(first.sourceCount, 2);
      expect(first.members.map((v) => v.title), titles);
    }
  });
  test(
    'same-source equivalent versions survive deduplication and source refresh',
    () {
      final index = SearchGroupIndex();
      index.add([
        v('1', title: 'X第四季'),
        v('2', title: 'X第4季'),
        v('1', title: 'X第四季'),
        v('3', title: 'X Season 4', source: 'b'),
      ]);
      expect(index.groups.length, 1);
      final group = index.groups.single;
      expect(group.members.length, 3);
      expect(group.sourceCount, 2);
      final id = group.groupId;
      index.removeSource('a');
      expect(index.groups.single.groupId, id);
      expect(group.displayMemberId, 'b:3');
      expect(group.members.map((v) => v.globalId), ['b:3']);
      index.add([v('4', title: 'X第04季')]);
      expect(index.groups.single, same(group));
      index.removeSource('b');
      index.removeSource('a');
      expect(index.groups, isEmpty);
    },
  );
  test('updated season does not migrate a member until it is removed', () {
    final index = SearchGroupIndex();
    index.add([v('1', title: 'X第四季'), v('2', title: 'X第4季', source: 'b')]);
    final id = index.groups.first.groupId;
    index.add([v('2', title: 'X第三季', source: 'b')]);
    expect(index.groups.length, 1);
    expect(index.groups.single.groupId, id);
    index.removeSource('b');
    index.add([v('2', title: 'X第三季', source: 'b')]);
    expect(index.groups.length, 2);
    index.clear();
    expect(index.groups, isEmpty);
  });
  test(
    'conservative identity keeps uncertain and conflicting versions apart',
    () {
      final index = SearchGroupIndex();
      index.add([
        v('1'),
        v('2', source: 'b'),
        v('3', year: ''),
        v('4', category: '电视剧'),
        v('5', title: '流浪地球解说'),
        v('6', title: '流浪地球第二季'),
        v('7', title: '流浪地球第一季'),
        v('8', title: '流浪地球导演剪辑版'),
      ]);
      expect(index.groups.length, 7);
      expect(index.groups.first.sourceCount, 2);
      expect(index.groups.first.members.map((v) => v.globalId), ['a:1', 'b:2']);
    },
  );
  test(
    'deduplicates ids, preserves same-source versions and frozen display',
    () {
      final index = SearchGroupIndex();
      index.add([v('1', source: 'b')]);
      final id = index.groups.first.groupId;
      index.add([v('2'), v('3'), v('1', source: 'b', year: '2020')]);
      expect(index.groups.length, 1);
      expect(index.groups.first.members.length, 3);
      expect(index.groups.first.displayMemberId, 'b:1');
      expect(index.groups.first.groupId, id);
    },
  );
  test(
    'explicit language/cut/category and remark season are identity evidence',
    () {
      final index = SearchGroupIndex();
      index.add([
        v('1'),
        v('2', category: '电影解说'),
        v('3').copyWith(remarks: 'HD国语'),
        v('4').copyWith(remarks: 'HD粤语'),
        v('5').copyWith(remarks: '第二季'),
      ]);
      expect(index.groups.length, 5);
    },
  );

  test('safe width/case/whitespace and controlled quality normalization', () {
    final index = SearchGroupIndex();
    index.add([v('1', title: 'ＡＢＣ HD'), v('2', title: 'abc', source: 'b')]);
    expect(index.groups.length, 1);
  });
}

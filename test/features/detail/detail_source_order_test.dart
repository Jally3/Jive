import 'package:flutter_test/flutter_test.dart';
import 'package:jive/features/detail/detail_source_order.dart';

void main() {
  test(
    'current stays first, normal order is retained and non-resource sources follow result order',
    () {
      expect(
        orderDetailSourceIds(
          ['b', 'a', 'c', 'd'],
          activeId: 'a',
          unavailableIds: ['c', 'b'],
        ),
        ['a', 'd', 'c', 'b'],
      );
    },
  );
  test(
    'retry recovery restores personal order without affecting remaining empty sources',
    () {
      expect(
        orderDetailSourceIds(
          ['a', 'b', 'c', 'd'],
          activeId: 'a',
          unavailableIds: ['c'],
        ),
        ['a', 'b', 'd', 'c'],
      );
    },
  );
  test(
    'unknown and duplicate unavailable ids cannot duplicate or invent rows',
    () {
      expect(
        orderDetailSourceIds(
          ['b', 'a', 'c'],
          activeId: 'a',
          unavailableIds: ['missing', 'a', 'b', 'b'],
        ),
        ['a', 'c', 'b'],
      );
    },
  );
}

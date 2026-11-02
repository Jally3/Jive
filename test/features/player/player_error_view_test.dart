import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/features/player/widgets/player_error_view.dart';

void main() {
  testWidgets(
    'compatibility action is fully visible in the portrait video area',
    (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 364,
                height: 205,
                child: PlayerErrorView(
                  message: '当前视频播放失败，可切换来源或重新获取播放地址。',
                  onRetry: () {},
                  onSwitchSource: () {},
                  onEnableCompatibility: () => tapped = true,
                ),
              ),
            ),
          ),
        ),
      );
      final action = find.widgetWithText(OutlinedButton, '尝试兼容模式');
      expect(tester.getBottomRight(action).dy, lessThanOrEqualTo(205));
      await tester.tap(action);
      expect(tapped, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}

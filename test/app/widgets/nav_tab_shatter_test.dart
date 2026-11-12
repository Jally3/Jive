import 'package:flutter_test/flutter_test.dart';
import 'package:jive/app/widgets/nav_tab_shatter.dart';

void main() {
  const near = NavTabShatter(from: Offset(0, 40), to: Offset(100, 40));
  const far = NavTabShatter(from: Offset(101, 40), to: Offset(0, 40));
  const htmlTiming = bool.fromEnvironment('JIVE_NAV_SHATTER_HTML_TIMING');
  const nearTravel = Duration(milliseconds: htmlTiming ? 165 : 210);
  const farTravel = Duration(milliseconds: htmlTiming ? 205 : 250);

  test('the ball travels between icon centers on a 19 dp arc', () {
    expect(near.travelDuration, nearTravel);
    expect(far.travelDuration, farTravel);
    expect(near.ballCenterAt(Duration.zero), const Offset(0, 40));
    expect(near.ballCenterAt(nearTravel ~/ 4).dx, 25);
    expect(near.ballCenterAt(nearTravel ~/ 2), const Offset(50, 21));
    expect(near.ballCenterAt(near.travelDuration), const Offset(100, 40));
    expect(far.ballCenterAt(far.travelDuration), const Offset(0, 40));
  });

  test(
    'impact creates nine fading fragments that rotate in opposite directions',
    () {
      expect(
        near.fragmentsAt(nearTravel - const Duration(milliseconds: 1)),
        isEmpty,
      );
      final impact = near.fragmentsAt(nearTravel);
      final midway = near.fragmentsAt(
        nearTravel + const Duration(milliseconds: 150),
      );
      expect(impact, hasLength(9));
      expect(midway[0].rotation, lessThan(impact[0].rotation));
      expect(midway[1].rotation, greaterThan(impact[1].rotation));
      expect(midway[0].opacity, lessThan(impact[0].opacity));
      expect(
        near.fragmentsAt(nearTravel + const Duration(milliseconds: 295)),
        isEmpty,
      );
    },
  );

  test('the icon recoils only during the first part of the impact', () {
    expect(near.iconScaleAt(nearTravel - const Duration(milliseconds: 1)), 1);
    expect(
      near.iconScaleAt(nearTravel + const Duration(milliseconds: 82)),
      closeTo(1.12, 0.001),
    );
    expect(near.iconScaleAt(nearTravel + const Duration(milliseconds: 171)), 1);
  });
}

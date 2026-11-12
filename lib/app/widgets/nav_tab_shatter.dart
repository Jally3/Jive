import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

class NavTabShatter {
  const NavTabShatter({required this.from, required this.to});

  static const _useHtmlTiming = bool.fromEnvironment(
    'JIVE_NAV_SHATTER_HTML_TIMING',
  );
  static const _nearTravel = Duration(milliseconds: _useHtmlTiming ? 165 : 210);
  static const _farTravel = Duration(milliseconds: _useHtmlTiming ? 205 : 250);
  static const _impactDuration = Duration(milliseconds: 295);
  static const _recoilPeak = Duration(milliseconds: 82);
  static const _recoilDuration = Duration(milliseconds: 171);
  // Interleave three gold pieces with two each of coral, teal and lavender.
  static const _fragmentPaletteIndices = [0, 1, 2, 0, 3, 1, 0, 2, 3];

  final Offset from;
  final Offset to;

  Duration get travelDuration =>
      (to.dx - from.dx).abs() > 100 ? _farTravel : _nearTravel;

  Duration get duration => travelDuration + _impactDuration;

  Duration elapsedAt(double progress) =>
      Duration(microseconds: (progress * duration.inMicroseconds).round());

  Offset ballCenterAt(Duration elapsed) {
    if (elapsed <= Duration.zero) return from;
    if (elapsed >= travelDuration) return to;
    final progress = elapsed.inMicroseconds / travelDuration.inMicroseconds;
    return _flightPoint(progress);
  }

  Offset _flightPoint(double progress) =>
      Offset.lerp(from, to, progress)! -
      Offset(0, 19 * math.sin(math.pi * progress));

  double iconScaleAt(Duration elapsed) {
    final impact = elapsed - travelDuration;
    if (impact <= Duration.zero || impact >= _recoilDuration) return 1;
    if (impact <= _recoilPeak) {
      final rise = impact.inMicroseconds / _recoilPeak.inMicroseconds;
      return 1 + math.sin(math.pi * rise / 2) * 0.12;
    }
    final fall =
        (impact - _recoilPeak).inMicroseconds /
        (_recoilDuration - _recoilPeak).inMicroseconds;
    return 1 + (1 + math.cos(math.pi * fall)) * 0.06;
  }

  List<NavTabFragment> fragmentsAt(Duration elapsed) {
    final impact = elapsed - travelDuration;
    if (impact < Duration.zero || impact >= _impactDuration) return const [];
    final progress = impact.inMicroseconds / _impactDuration.inMicroseconds;
    final spread = 1 - math.pow(1 - progress, 2.5).toDouble();
    final opacity = math.pow(1 - progress, 1.1).toDouble();
    return List.generate(9, (index) {
      final angle = -math.pi + index * math.pi * 2 / 9;
      final distance = ui.lerpDouble(3, 21 + (index * 7 % 5) * 3, spread)!;
      final facing = math.cos(progress * 7 + index).abs();
      final flip = 0.58 + 0.42 * facing;
      return NavTabFragment(
        center:
            to +
            Offset(
              math.cos(angle) * distance,
              math.sin(angle) * distance * 0.76 + 8 * progress * progress,
            ),
        size: Size(ui.lerpDouble(6, 2.6, progress)! * flip, 3),
        rotation: angle + progress * (index.isOdd ? 4 : -4),
        opacity: opacity,
        paletteIndex: _fragmentPaletteIndices[index],
        facing: facing,
      );
    }, growable: false);
  }
}

class NavTabFragment {
  const NavTabFragment({
    required this.center,
    required this.size,
    required this.rotation,
    required this.opacity,
    required this.paletteIndex,
    required this.facing,
  });

  final Offset center;
  final Size size;
  final double rotation;
  final double opacity;
  final int paletteIndex;
  final double facing;
}

class NavTabShatterPainter extends CustomPainter {
  NavTabShatterPainter({
    required this.progress,
    required this.effect,
    required this.brightness,
    required this.accent,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final NavTabShatter effect;
  final Brightness brightness;
  final Color accent;

  static const _trailFade = Duration(milliseconds: 42);

  bool get _isDark => brightness == Brightness.dark;

  late final _highlight = Color.lerp(accent, const Color(0xFFFFF0C2), 0.9)!;
  late final _shadow = Color.lerp(
    accent,
    const Color(0xFFC98924),
    _isDark ? 0.55 : 0.88,
  )!;
  late final _ballColors = [
    _isDark ? Color.lerp(_highlight, Colors.white, 0.18)! : _highlight,
    accent,
    _shadow,
  ];
  late final _fragmentColors = [
    for (final color in [
      accent,
      const Color(0xFFEB8F9B),
      const Color(0xFF65BEC4),
      const Color(0xFFB39ADD),
    ])
      Color.lerp(
        color,
        _isDark ? Colors.white : Colors.black,
        _isDark ? 0.12 : 0.06,
      )!,
  ];
  late final _fragmentShadows = [
    // Neutral shading keeps the cool pieces from turning muddy as they flip.
    for (final color in _fragmentColors)
      Color.lerp(color, Colors.black, _isDark ? 0.16 : 0.22)!,
  ];
  late final _trailColors = [
    for (var index = 0; index < 9; index++)
      HSLColor.fromColor(accent)
          .withSaturation(
            HSLColor.fromColor(accent).saturation * (1 - index / 8 * 0.35),
          )
          .toColor(),
  ];

  late final _ballShader = ui.Gradient.radial(
    const Offset(-1.6, -2.1),
    8,
    _ballColors,
    const [0, 0.5, 1],
  );
  late final _highlightShader = ui.Gradient.radial(
    const Offset(-1.6, -2.1),
    2.2,
    [
      _ballColors[0].withValues(alpha: 0.5),
      _ballColors[0].withValues(alpha: 0),
    ],
  );

  @override
  void paint(Canvas canvas, Size size) {
    final elapsed = effect.elapsedAt(progress.value);
    final paint = Paint();
    if (elapsed < effect.travelDuration) {
      final travel =
          elapsed.inMicroseconds / effect.travelDuration.inMicroseconds;
      _paintTrail(canvas, paint, travel, opacity: 1);
      final center = effect.ballCenterAt(elapsed);
      canvas.save();
      canvas.translate(center.dx, center.dy);
      paint
        ..color = Colors.white
        ..shader = _ballShader;
      canvas.drawCircle(Offset.zero, 5, paint);
      paint.shader = _highlightShader;
      canvas.drawCircle(const Offset(-1.6, -2.1), 2.2, paint);
      canvas.restore();
      return;
    }

    final sinceImpact = elapsed - effect.travelDuration;
    if (sinceImpact < _trailFade) {
      _paintTrail(
        canvas,
        paint,
        1,
        opacity: 1 - sinceImpact.inMicroseconds / _trailFade.inMicroseconds,
      );
    }

    for (final fragment in effect.fragmentsAt(elapsed)) {
      paint.color = Color.lerp(
        _fragmentShadows[fragment.paletteIndex],
        _fragmentColors[fragment.paletteIndex],
        fragment.facing,
      )!.withValues(alpha: fragment.opacity);
      canvas.save();
      canvas.translate(fragment.center.dx, fragment.center.dy);
      canvas.rotate(fragment.rotation);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset.zero,
            width: fragment.size.width,
            height: fragment.size.height,
          ),
          const Radius.circular(0.9),
        ),
        paint,
      );
      canvas.restore();
    }
  }

  void _paintTrail(
    Canvas canvas,
    Paint paint,
    double travel, {
    required double opacity,
  }) {
    for (var index = 9; index >= 1; index--) {
      final behind = travel - 0.24 * index / 9;
      if (behind < 0) continue;
      final strength = 1 - index / 10;
      paint.color = _trailColors[index - 1].withValues(
        alpha: 0.65 * strength * strength * opacity,
      );
      canvas.drawCircle(
        effect._flightPoint(behind),
        0.6 + 1.7 * strength,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(NavTabShatterPainter oldDelegate) =>
      progress != oldDelegate.progress ||
      effect != oldDelegate.effect ||
      brightness != oldDelegate.brightness ||
      accent != oldDelegate.accent;
}

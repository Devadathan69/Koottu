import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/language.dart';

enum ArtScene { orders, work, earnings, delivery, inbox, synced }

/// Small vector vignettes share the backwater sunset and the local craft motif.
/// Adjacent text carries the actual status for both sighted and spoken users.
class WorkflowArt extends StatelessWidget {
  final ArtScene scene;
  final double height;
  const WorkflowArt(this.scene, {super.key, this.height = 96});

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Center(
      child: SizedBox(
        width: height * 2.4,
        height: height,
        child: FittedBox(
          child: SizedBox(
            width: 240,
            height: 100,
            child: CustomPaint(painter: _ScenePainter(scene)),
          ),
        ),
      ),
    ),
  );
}

class _ScenePainter extends CustomPainter {
  final ArtScene scene;
  const _ScenePainter(this.scene);

  static const jade = Color(0xff15664f),
      mint = Color(0xff95d3b2),
      sand = Color(0xffffd594),
      clay = Color(0xffda6835),
      cream = Color(0xfffff9ec),
      gold = Color(0xffefa934),
      leaf = Color(0xff759a46),
      ink = Color(0xff224b3a);

  @override
  void paint(Canvas c, Size size) {
    void shape(Color color, Path path) =>
        c.drawPath(path, Paint()..color = color);
    void box(double x, double y, double w, double h, double r, Color color) {
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
        Paint()..color = color,
      );
    }

    void dot(double x, double y, double r, Color color) =>
        c.drawCircle(Offset(x, y), r, Paint()..color = color);
    void line(
      double a,
      double b,
      double x,
      double y,
      Color color, [
      double width = 3,
    ]) {
      c.drawLine(
        Offset(a, b),
        Offset(x, y),
        Paint()
          ..color = color
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round,
      );
    }

    void check(double x, double y) {
      dot(x, y, 16, cream);
      dot(x, y, 14, jade);
      line(x - 6, y, x - 1, y + 5, Colors.white);
      line(x - 1, y + 5, x + 7, y - 5, Colors.white);
    }

    void parcel(double x, double y) {
      box(x, y, 57, 42, 4, const Color(0xffdc9042));
      box(x, y, 44, 42, 4, sand);
      box(x - 2, y - 3, 61, 11, 3, gold);
      box(x - 2, y - 3, 48, 11, 3, const Color(0xffffc05b));
      box(x + 16, y - 3, 10, 45, 1, clay);
      box(x + 29, y + 18, 11, 8, 1, cream);
    }

    c.drawOval(
      const Rect.fromLTWH(22, 83, 196, 10),
      Paint()..color = const Color(0xffdfead9),
    );
    dot(158, 34, 23, const Color(0xffffe4a2));
    shape(
      const Color(0xffe7f2e4),
      Path()
        ..moveTo(28, 85)
        ..quadraticBezierTo(44, 44, 68, 54)
        ..quadraticBezierTo(107, 4, 136, 50)
        ..quadraticBezierTo(174, 28, 209, 85)
        ..close(),
    );
    for (final mirror in [false, true]) {
      c.save();
      if (mirror) {
        c.translate(240, 0);
        c.scale(-1, 1);
      }
      c.translate(66, 86);
      c.scale(mirror ? .78 : 1, mirror ? .86 : 1);
      for (final (angle, length, color) in [
        (-1.23, 40.0, mint),
        (-.76, 54.0, leaf),
        (-.25, 40.0, jade),
        (.27, 32.0, mint),
      ]) {
        c.save();
        c.rotate(angle);
        shape(
          color,
          Path()
            ..moveTo(0, 0)
            ..quadraticBezierTo(-16, -length * .68, 0, -length)
            ..quadraticBezierTo(11, -length * .45, 0, 0),
        );
        line(0, 0, -1, -length * .65, cream, 1.2);
        c.restore();
      }
      c.restore();
    }
    switch (scene) {
      case ArtScene.orders:
        c.save();
        c.translate(100, 19);
        c.rotate(.12);
        box(0, 0, 49, 62, 5, jade);
        box(4, 5, 41, 53, 3, cream);
        box(13, -4, 23, 12, 3, mint);
        for (double y in [19, 28, 37]) {
          line(13, y, 36, y, jade, 2);
        }
        c.restore();
        parcel(74, 46);
      case ArtScene.work:
        // A vintage tabletop sewing machine, spool and fabric.
        box(72, 77, 94, 10, 4, ink);
        box(76, 71, 88, 8, 3, leaf);
        box(122, 29, 29, 45, 8, jade);
        dot(150, 41, 13, ink);
        dot(150, 41, 8, sand);
        dot(150, 41, 4, gold);
        box(80, 28, 62, 20, 8, jade);
        box(80, 30, 17, 28, 5, jade);
        box(84, 22, 7, 7, 1, ink);
        box(81, 11, 13, 14, 3, clay);
        line(88, 58, 88, 70, ink, 2);
        box(96, 32, 34, 3, 2, mint);
        shape(
          sand,
          Path()
            ..moveTo(69, 69)
            ..lineTo(113, 69)
            ..lineTo(103, 89)
            ..lineTo(56, 89)
            ..close(),
        );
        line(76, 71, 64, 87, clay);
        line(90, 71, 78, 87, clay);
      case ArtScene.earnings:
        c.save();
        c.translate(78, 41);
        c.rotate(-.21);
        box(0, 0, 69, 33, 4, jade);
        box(4, 4, 61, 25, 3, mint);
        dot(35, 16, 10, leaf);
        c.restore();
        box(75, 44, 75, 43, 8, ink);
        box(75, 48, 75, 35, 7, jade);
        box(120, 54, 34, 19, 6, sand);
        dot(128, 63, 3, clay);
        for (var i = 0; i < 3; i++) {
          box(142, 81 - i * 6, 25, 6, 3, i == 1 ? gold : sand);
        }
        dot(106, 27, 15, gold);
        dot(106, 27, 12, sand);
        line(101, 21, 111, 21, ink, 1.8);
        line(101, 25, 111, 25, ink, 1.8);
        shape(
          ink,
          Path()
            ..moveTo(105, 21)
            ..quadraticBezierTo(110, 27, 101, 28)
            ..lineTo(108, 35)
            ..lineTo(111, 35)
            ..lineTo(105, 29)
            ..quadraticBezierTo(112, 27, 107, 21),
        );
      case ArtScene.delivery:
        box(64, 34, 75, 40, 8, jade);
        parcel(74, 31);
        box(131, 43, 31, 33, 6, leaf);
        box(137, 47, 19, 15, 3, cream);
        box(62, 68, 105, 10, 3, jade);
        for (double x in [84, 146]) {
          dot(x, 79, 10, ink);
          dot(x, 79, 4, cream);
        }
        check(138, 26);
      case ArtScene.inbox:
        box(82, 32, 76, 52, 7, sand);
        shape(
          gold,
          Path()
            ..moveTo(82, 79)
            ..lineTo(120, 50)
            ..lineTo(158, 79)
            ..close(),
        );
        shape(
          cream,
          Path()
            ..moveTo(82, 34)
            ..lineTo(120, 62)
            ..lineTo(158, 34)
            ..close(),
        );
        check(120, 38);
      case ArtScene.synced:
        dot(98, 60, 20, jade);
        dot(122, 49, 28, jade);
        dot(148, 61, 19, jade);
        box(96, 55, 54, 25, 4, jade);
        line(106, 54, 118, 65, cream, 5);
        line(118, 65, 137, 43, cream, 5);
    }
    for (final center in [
      const Offset(54, 23),
      const Offset(187, 34),
      const Offset(174, 11),
    ]) {
      c.save();
      c.translate(center.dx, center.dy);
      c.rotate(math.pi / 12);
      line(0, -4, 0, 4, gold, 2);
      line(-4, 0, 4, 0, gold, 2);
      c.restore();
    }
  }

  @override
  bool shouldRepaint(_ScenePainter oldDelegate) => oldDelegate.scene != scene;
}

/// A finite animation avoids distracting motion on a slow connection.
class LoadingRows extends StatelessWidget {
  const LoadingRows({super.key});

  @override
  Widget build(BuildContext c) => Semantics(
    label: tr(c, 'loadingKoottu'),
    liveRegion: true,
    excludeSemantics: true,
    child: TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: MediaQuery.disableAnimationsOf(c)
          ? Duration.zero
          : const Duration(milliseconds: 1450),
      builder: (context, t, _) {
        final fill = Color.lerp(
          const Color(0xffe7eae4),
          const Color(0xfff3f5ef),
          .5 - .5 * math.cos(t * math.pi * 4),
        );
        Widget block(double w, double h) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(10),
          ),
        );
        return Column(
          children: [
            for (final width in [.78, .62])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    block(48, 48),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FractionallySizedBox(
                            widthFactor: width,
                            child: block(double.infinity, 14),
                          ),
                          const SizedBox(height: 9),
                          FractionallySizedBox(
                            widthFactor: width * .68,
                            child: block(double.infinity, 10),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    ),
  );
}

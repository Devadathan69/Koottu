import 'package:flutter/material.dart';
import '../core/language.dart';
import '../core/theme.dart';

const entryBody = TextStyle(
  fontSize: 15,
  color: KoottuColors.muted,
  height: 1.45,
);

class EntryLayout extends StatelessWidget {
  final Widget header, introduction, actions;
  final bool isSignIn;
  const EntryLayout({
    required this.header,
    required this.introduction,
    required this.actions,
    this.isSignIn = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: LayoutBuilder(
        builder: (c, viewport) {
          final wide = viewport.maxWidth >= 900;
          final padding = viewport.maxWidth < 355 ? 16.0 : 20.0;
          return SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(padding, 12, padding, 26),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: wide ? 1040 : 490),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    SizedBox(height: wide ? 24 : 16),
                    if (wide)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: (viewport.maxHeight - 146).clamp(
                            0.0,
                            double.infinity,
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(flex: 11, child: introduction),
                            const SizedBox(width: 64),
                            Expanded(
                              flex: 9,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(28),
                                  color: isSignIn ? KoottuColors.paper : null,
                                  border: isSignIn
                                      ? Border.all(color: KoottuColors.line)
                                      : null,
                                ),
                                child: Padding(
                                  padding: EdgeInsets.all(isSignIn ? 28 : 0),
                                  child: actions,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    else ...[
                      introduction,
                      SizedBox(height: isSignIn ? 10 : 20),
                      actions,
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class EntryBanner extends StatelessWidget {
  final String asset;
  final double aspect;
  const EntryBanner(this.asset, {required this.aspect, super.key});
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(22),
    child: AspectRatio(
      aspectRatio: aspect,
      child: Image.asset(
        'assets/$asset.webp',
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => Image.asset(
          asset == 'community'
              ? 'assets/welcome_v2.png'
              : 'assets/landscape_v2.png',
          fit: BoxFit.cover,
          excludeFromSemantics: true,
        ),
      ),
    ),
  );
}

class EntryHeader extends StatelessWidget {
  final Widget language;
  final VoidCallback? onBack;
  const EntryHeader({required this.language, this.onBack, super.key});

  @override
  Widget build(BuildContext context) {
    final brand = Semantics(
      label: 'Koottu',
      excludeSemantics: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 44,
              height: 42,
              child: CustomPaint(painter: _Emblem()),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Koottu',
                  textScaler: TextScaler.noScaling,
                  style: Theme.of(context).textTheme.headlineMedium!.copyWith(
                    fontSize: 26,
                    height: 1.1,
                    letterSpacing: -.9,
                  ),
                ),
                const Text(
                  'കൂട്ട്',
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    color: KoottuColors.green,
                    fontFamily: 'Noto Sans Malayalam',
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    height: 1.16,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    return Row(
      children: [
        if (onBack != null) ...[
          IconButton(
            tooltip: tr(context, 'back'),
            onPressed: onBack,
            color: KoottuColors.word,
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          const SizedBox(width: 4),
        ],
        Expanded(child: brand),
        const SizedBox(width: 10),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width < 355 ? 120 : 155,
            minHeight: 48,
          ),
          child: Center(
            widthFactor: 1,
            child: Material(
              color: KoottuColors.paper,
              shape: const StadiumBorder(
                side: BorderSide(color: KoottuColors.line),
              ),
              clipBehavior: Clip.antiAlias,
              child: language,
            ),
          ),
        ),
      ],
    );
  }
}

// Koottu's three people, kept sharp even when the icon font is being refreshed.
class _Emblem extends CustomPainter {
  const _Emblem();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 48, size.height / 46);
    final ink = Paint();
    const leaf = Color(0xff829413);
    const forest = KoottuColors.green;
    canvas.drawCircle(const Offset(24, 6), 5.2, ink..color = forest);
    for (final mirror in [false, true]) {
      canvas.save();
      if (mirror) {
        canvas.translate(48, 0);
        canvas.scale(-1, 1);
      }
      ink.color = mirror ? leaf : forest;
      canvas.drawCircle(const Offset(12.5, 16), 4.9, ink);
      canvas.drawPath(
        Path()
          ..moveTo(23.9, 13)
          ..quadraticBezierTo(18, 14, 18.2, 21)
          ..lineTo(24, 27)
          ..close(),
        ink,
      );
      canvas.drawPath(
        Path()
          ..moveTo(19.8, 26)
          ..cubicTo(11, 16, -4, 27, 3, 39)
          ..quadraticBezierTo(7, 44, 8.5, 38)
          ..cubicTo(8.5, 30, 17, 35, 19.8, 26)
          ..close(),
        ink,
      );
      canvas.drawPath(
        Path()
          ..moveTo(21, 29)
          ..cubicTo(26, 40, 19, 46, 11, 44)
          ..quadraticBezierTo(9, 43, 11.2, 39)
          ..cubicTo(12, 35, 19, 37, 21, 29)
          ..close(),
        ink,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_Emblem oldDelegate) => false;
}

(IconData, Color, Color) _roleStyle(String role) => switch (role) {
  'leader' => (
    Icons.groups_rounded,
    KoottuColors.green,
    const Color(0xffdff2e7),
  ),
  'member' => (
    Icons.assignment_turned_in_outlined,
    const Color(0xff79528c),
    const Color(0xfff1e9f8),
  ),
  'buyer' => (
    Icons.shopping_bag_outlined,
    const Color(0xff216699),
    const Color(0xffe4f1fa),
  ),
  _ => (
    Icons.storefront_outlined,
    const Color(0xff9c511b),
    const Color(0xffffeed6),
  ),
};

class RoleIdentity extends StatelessWidget {
  final String role, title;
  const RoleIdentity({required this.role, required this.title, super.key});

  @override
  Widget build(BuildContext context) {
    final (icon, ink, background) = _roleStyle(role);
    return Align(
      alignment: Alignment.centerLeft,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 19, color: ink),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  title,
                  style: TextStyle(
                    color: ink,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class RoleChoice extends StatelessWidget {
  final String role, title, description;
  final VoidCallback onTap;
  const RoleChoice({
    required this.role,
    required this.title,
    required this.description,
    required this.onTap,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final (icon, ink, background) = _roleStyle(role);
    const radius = BorderRadius.all(Radius.circular(18));
    return Semantics(
      button: true,
      child: Material(
        color: KoottuColors.paper,
        shape: const RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: KoottuColors.line),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Padding(
            padding: const EdgeInsets.all(13),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(15),
                    color: background,
                  ),
                  child: Icon(icon, color: ink, size: 27),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: Theme.of(
                          context,
                        ).textTheme.titleMedium!.copyWith(fontSize: 17),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        description,
                        style: entryBody.copyWith(fontSize: 13.5, height: 1.35),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 5),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: KoottuColors.muted,
                  size: 22,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

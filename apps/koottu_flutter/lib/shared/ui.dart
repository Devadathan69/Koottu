import 'dart:async';
import '../core/notifications.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';

class Panel extends StatelessWidget {
  final Widget child;
  final Color color;
  final EdgeInsets padding;
  const Panel(
    this.child, {
    super.key,
    this.color = KoottuColors.paper,
    this.padding = const EdgeInsets.all(16),
  });
  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: Material(
      color: color,
      elevation: 1,
      shadowColor: KoottuColors.green.withValues(alpha: .06),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: KoottuColors.line),
      ),
      child: Padding(padding: padding, child: child),
    ),
  );
}

class StackList extends StatelessWidget {
  final List<Widget> children;
  final double gap;
  const StackList(this.children, {super.key, this.gap = 12});
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0) SizedBox(height: gap),
        children[i],
      ],
    ],
  );
}

Widget heading(BuildContext c, String key) =>
    Text(tr(c, key), style: Theme.of(c).textTheme.titleLarge);
Widget subheading(BuildContext c, String key) =>
    Text(tr(c, key), style: Theme.of(c).textTheme.titleMedium);
Widget figure(BuildContext c, String label, dynamic value) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 5),
  child: Wrap(
    alignment: WrapAlignment.spaceBetween,
    runSpacing: 3,
    spacing: 16,
    children: [
      Text(label, style: const TextStyle(color: KoottuColors.muted)),
      Text(
        value?.toString() ?? '—',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ],
  ),
);

class ActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final Color color;
  const ActionButton(
    this.label,
    this.icon,
    this.onTap, {
    super.key,
    this.color = KoottuColors.green,
  });
  @override
  Widget build(BuildContext c) => FilledButton.icon(
    onPressed: onTap,
    style: FilledButton.styleFrom(backgroundColor: color),
    icon: Icon(icon, size: 20),
    label: Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Text(tr(c, label), textAlign: TextAlign.center),
    ),
  );
}

class Notice extends StatelessWidget {
  final String text;
  final bool error;
  const Notice(this.text, {super.key, this.error = false});
  @override
  Widget build(BuildContext c) => Panel(
    Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          error ? Icons.error_outline : Icons.info_outline,
          color: error ? KoottuColors.error : KoottuColors.amber,
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(text)),
      ],
    ),
    color: error ? KoottuColors.peach : KoottuColors.honey,
  );
}

class Tile extends StatelessWidget {
  final String label, desc;
  final IconData icon;
  final Color surface, ink;
  final VoidCallback tap;
  const Tile(
    this.label,
    this.desc,
    this.icon,
    this.surface,
    this.ink,
    this.tap, {
    super.key,
  });
  @override
  Widget build(BuildContext c) => Material(
    color: surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: ink.withValues(alpha: .16)),
    ),
    child: InkWell(
      onTap: tap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 15),
        child: Column(
          children: [
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                color: ink.withValues(alpha: .11),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 27, color: ink),
            ),
            const SizedBox(height: 8),
            Text(
              tr(c, label),
              textAlign: TextAlign.center,
              style: Theme.of(c).textTheme.titleMedium,
            ),
            if (desc.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                tr(c, desc),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class PairGrid extends StatelessWidget {
  final List<Widget> tiles;
  const PairGrid(this.tiles, {super.key});
  @override
  Widget build(BuildContext c) => LayoutBuilder(
    builder: (c, box) {
      final single =
          box.maxWidth < 265 || MediaQuery.textScalerOf(c).scale(16) > 25;
      if (single) return StackList(tiles);
      return StackList([
        for (int i = 0; i < tiles.length; i += 2)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: tiles[i]),
                const SizedBox(width: 12),
                Expanded(
                  child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox(),
                ),
              ],
            ),
          ),
      ]);
    },
  );
}

class Load extends ConsumerStatefulWidget {
  final String path;
  final Widget Function(Json) builder;
  final int epoch;
  const Load(this.path, this.builder, {super.key, this.epoch = 0});
  @override
  ConsumerState<Load> createState() => _LoadState();
}

class _LoadState extends ConsumerState<Load> {
  late Future<Json> future;
  late int sessionGeneration;
  Timer? timer;
  late final AppLifecycleListener lifecycle;
  bool pending = false;
  void refresh() {
    if (!mounted || pending || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return;
    final session = ref.read(sessionProvider);
    if (session.token != null) {
      unawaited(session.synchronize().catchError((_) {}));
    }
    setState(() => future = fetch());
  }

  @override
  void dispose() {
    timer?.cancel();
    lifecycle.dispose();
    super.dispose();
  }

  Future<Json> fetch() async {
    pending = true;
    try {
      return await ref.read(sessionProvider).read(widget.path);
    } finally {
      pending = false;
    }
  }

  @override
  void initState() {
    super.initState();
    sessionGeneration = ref.read(sessionProvider).generation;
    future = fetch();
    timer = Timer.periodic(const Duration(seconds: 18), (_) => refresh());
    lifecycle = AppLifecycleListener(onResume: refresh);
  }

  @override
  void didUpdateWidget(Load old) {
    super.didUpdateWidget(old);
    if (widget.path != old.path || widget.epoch != old.epoch) future = fetch();
  }

  @override
  Widget build(BuildContext c) {
    final current = ref.watch(
      sessionProvider.select((session) => session.generation),
    );
    if (current != sessionGeneration) {
      sessionGeneration = current;
      future = fetch();
    }
    return FutureBuilder<Json>(
      key: ValueKey(current),
      future: future,
      builder: (c, s) {
        if (!s.hasData && !s.hasError) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(30),
              child: CircularProgressIndicator(),
            ),
          );
        }
        if (s.hasError) {
          return StackList([
            Notice(humanError(c, s.error), error: true),
            ActionButton(
              'retry',
              Icons.refresh,
              () => setState(() => future = fetch()),
            ),
          ]);
        }
        final at = ref.read(sessionProvider).offlineAt;
        return StackList([
          if (at != null) Notice('${tr(c, "cached")} · $at'),
          widget.builder(s.requireData),
        ]);
      },
    );
  }
}

String humanError(BuildContext c, Object? e) {
  final k = e is ApiIssue
      ? e.code
      : e is PushIssue
      ? e.code
      : 'request_failed';
  final t = tr(c, k);
  return t == k ? k.replaceAll('_', ' ') : t;
}

Future<bool> confirmDialog(BuildContext c, String title, String detail) async =>
    await showDialog<bool>(
      context: c,
      builder: (d) => AlertDialog(
        title: Text(tr(d, title)),
        content: SingleChildScrollView(child: Text(detail)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text(tr(d, 'cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(tr(d, 'confirm')),
          ),
        ],
      ),
    ) ??
    false;
Widget linkCard(
  BuildContext c,
  String title,
  String sub,
  IconData icon,
  VoidCallback tap,
) => Material(
  color: KoottuColors.paper,
  elevation: 1,
  shadowColor: KoottuColors.green.withValues(alpha: .06),
  shape: RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(16),
    side: const BorderSide(color: KoottuColors.line),
  ),
  child: ListTile(
    leading: Icon(icon, color: KoottuColors.green),
    title: Text(title),
    subtitle: sub.isEmpty ? null : Text(sub),
    trailing: const Icon(Icons.chevron_right),
    onTap: tap,
  ),
);

class PageFrame extends ConsumerWidget {
  final String title;
  final Widget child;
  final Color color;
  final String? subtitle;
  final bool nav;
  final int selected;
  final bool wide;
  const PageFrame(
    this.title,
    this.child, {
    super.key,
    this.color = KoottuColors.green,
    this.subtitle,
    this.nav = false,
    this.selected = 0,
    this.wide = false,
  });
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final member = session.role == 'member';
    final destinations = member
        ? ['home', 'myWork', 'earnings', 'support']
        : ['home', 'orders', 'team', 'more'];
    final paths = member
        ? [
            '/member/home',
            '/member/work',
            '/member/earnings',
            '/member/support',
          ]
        : ['/leader/home', '/leader/orders', '/leader/team', '/leader/more'];
    final icons = member
        ? [
            Icons.home_outlined,
            Icons.work_outline,
            Icons.account_balance_wallet_outlined,
            Icons.help_outline,
          ]
        : [
            Icons.home_outlined,
            Icons.inventory_2_outlined,
            Icons.diversity_3_outlined,
            Icons.grid_view_rounded,
          ];
    return Scaffold(
      appBar: AppBar(
        backgroundColor: KoottuColors.paper,
        foregroundColor: KoottuColors.word,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: Container(color: color, height: 3),
        ),
        leading: IconButton(
          tooltip: tr(c, 'back'),
          color: color,
          icon: Icon(nav ? Icons.menu : Icons.arrow_back),
          onPressed: () {
            if (nav) {
              c.push('/settings');
            } else if (c.canPop()) {
              c.pop();
            } else {
              c.go('/welcome');
            }
          },
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(c, title),
              style: Theme.of(c).appBarTheme.titleTextStyle,
            ),
            if (subtitle != null)
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: KoottuColors.muted),
              ),
          ],
        ),
        actions: [
          if (['leader', 'member', 'operator'].contains(session.role))
            IconButton(
              tooltip: tr(c, 'inbox'),
              icon: const Icon(Icons.notifications_outlined),
              onPressed: () => c.push('/inbox'),
            ),
        ],
      ),
      body: SafeArea(
        child: KoottuBackdrop(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 950 : 560),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 28),
                children: [child, const SizedBox(height: 24)],
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: nav
          ? SafeArea(
              top: false,
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  color: KoottuColors.paper,
                  border: Border(top: BorderSide(color: KoottuColors.line)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < 4; i++)
                      Expanded(
                        child: Semantics(
                          selected: selected == i,
                          button: true,
                          child: InkWell(
                            onTap: () => c.go(paths[i]),
                            borderRadius: BorderRadius.circular(14),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                                vertical: 10,
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: selected == i
                                      ? color.withValues(alpha: .10)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    icons[i],
                                    color: selected == i
                                        ? color
                                        : KoottuColors.muted,
                                  ),
                                  Text(
                                    tr(c, destinations[i]),
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: selected == i
                                          ? FontWeight.w700
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            )
          : null,
    );
  }
}

class KoottuBackdrop extends StatelessWidget {
  final Widget child;
  const KoottuBackdrop({required this.child, super.key});

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const Positioned.fill(child: CustomPaint(painter: _BrandBackdropPainter())),
      child,
    ],
  );
}

class _BrandBackdropPainter extends CustomPainter {
  const _BrandBackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final top = Paint()
      ..color = KoottuColors.leaf.withValues(alpha: .58)
      ..style = PaintingStyle.fill;
    final bottom = Paint()
      ..color = KoottuColors.honey.withValues(alpha: .40)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(Offset(size.width * .97, size.height * .05), 150, top);
    canvas.drawCircle(Offset(size.width * .03, size.height * .96), 115, bottom);

    final wave = Paint()
      ..color = KoottuColors.green.withValues(alpha: .07)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final path = Path()
      ..moveTo(-20, size.height * .16)
      ..cubicTo(
        size.width * .25,
        size.height * .10,
        size.width * .48,
        size.height * .22,
        size.width * .72,
        size.height * .15,
      )
      ..cubicTo(
        size.width * .84,
        size.height * .11,
        size.width * .94,
        size.height * .13,
        size.width + 20,
        size.height * .09,
      );
    canvas.drawPath(path, wave);
  }

  @override
  bool shouldRepaint(covariant _BrandBackdropPainter oldDelegate) => false;
}

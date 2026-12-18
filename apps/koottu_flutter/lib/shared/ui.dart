import 'dart:async';
import '../core/notifications.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import 'workflow_art.dart';

export 'workflow_art.dart';

class SimpleModeControl extends ConsumerStatefulWidget {
  final bool compact;
  const SimpleModeControl({super.key, this.compact = false});

  @override
  ConsumerState<SimpleModeControl> createState() => _SimpleModeControlState();
}

class _SimpleModeControlState extends ConsumerState<SimpleModeControl> {
  bool writing = false;

  Future<void> update(bool value) async {
    if (writing) return;
    setState(() => writing = true);
    try {
      await ref.read(sessionProvider).setSimpleMode(value);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(humanError(context, e))));
      }
    } finally {
      if (mounted) setState(() => writing = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    final on = ref.watch(sessionProvider.select((s) => s.simpleMode));
    final toggle = SwitchListTile.adaptive(
      value: on,
      onChanged: writing ? null : update,
      contentPadding: EdgeInsets.symmetric(
        horizontal: widget.compact ? 5 : 14,
        vertical: widget.compact ? 0 : 5,
      ),
      title: Row(
        children: [
          const Icon(
            Icons.text_increase_rounded,
            size: 22,
            color: KoottuColors.green,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              tr(c, 'simpleMode'),
              style: Theme.of(c).textTheme.titleMedium,
            ),
          ),
        ],
      ),
      subtitle: widget.compact ? null : Text(tr(c, 'simpleModeHelp')),
    );
    return widget.compact ? toggle : Panel(toggle, padding: EdgeInsets.zero);
  }
}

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
    label: Text(tr(c, label), textAlign: TextAlign.center),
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

class DashboardGreeting extends StatelessWidget {
  final String name, detail;
  const DashboardGreeting(this.name, this.detail, {super.key});

  @override
  Widget build(BuildContext c) => ClipRRect(
    borderRadius: BorderRadius.circular(20),
    child: Stack(
      children: [
        Positioned.fill(
          child: Image.asset(
            'assets/backwaters.webp',
            fit: BoxFit.cover,
            alignment: Alignment.centerRight,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) =>
                const ColoredBox(color: KoottuColors.word),
          ),
        ),
        Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Color(0xff104d3b),
                Color(0xf411533f),
                Color(0xc5134936),
                Color(0x12113b2e),
              ],
              stops: [0, .36, .68, 1],
            ),
          ),
          padding: const EdgeInsets.fromLTRB(20, 23, 20, 23),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: .76,
            child: StackList([
              Text(
                '${tr(c, "hello")}, $name',
                style: Theme.of(c).textTheme.titleLarge!.copyWith(
                  color: Colors.white,
                  fontSize: 22,
                ),
              ),
              Text(
                detail,
                style: const TextStyle(fontSize: 14, color: Colors.white),
              ),
            ], gap: 6),
          ),
        ),
      ],
    ),
  );
}

class Tile extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color surface, ink;
  final VoidCallback tap;

  const Tile(
    this.label,
    this.icon,
    this.surface,
    this.ink,
    this.tap, {
    super.key,
  });

  @override
  Widget build(BuildContext c) => Material(
    color: KoottuColors.paper,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: KoottuColors.line),
    ),
    child: InkWell(
      onTap: tap,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: surface,
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(icon, size: 25, color: ink),
                ),
                const Spacer(),
                const Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 14,
                  color: KoottuColors.muted,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(tr(c, label), style: Theme.of(c).textTheme.titleMedium),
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
  int pending = 0;
  void refresh() {
    if (!mounted || pending > 0 || ModalRoute.of(context)?.isCurrent == false) {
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
    pending++;
    try {
      return await ref.read(sessionProvider).read(widget.path);
    } finally {
      pending--;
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
      // Retain the current data on refresh, but never show another order's
      // data while a new path is loading.
      key: ValueKey((current, widget.path)),
      future: future,
      builder: (c, s) {
        if (!s.hasData && !s.hasError) {
          return const LoadingRows();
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
        final at = ref.read(sessionProvider).cachedAt(s.requireData);
        return StackList([
          if (at != null) Notice(_offlineLabel(c, at)),
          widget.builder(s.requireData),
        ]);
      },
    );
  }
}

String _offlineLabel(BuildContext context, String raw) {
  final label = tr(context, 'cached');
  final date = DateTime.tryParse(raw)?.toLocal();
  if (date == null) return label;
  final local = MaterialLocalizations.of(context);
  final time = local.formatTimeOfDay(
    TimeOfDay.fromDateTime(date),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return '$label · ${local.formatShortDate(date)} · $time';
}

String displayCalendarDay(BuildContext context, String? day) {
  if (day == null || day.isEmpty) return tr(context, 'unknown');
  // A delivery day is a calendar date, independent of the phone's time zone.
  final date = DateTime.tryParse(day);
  if (date == null || date.toIso8601String().split('T').first != day) {
    return day;
  }
  return MaterialLocalizations.of(context).formatShortDate(date);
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

class LanguageMenu extends ConsumerWidget {
  final bool compact;
  const LanguageMenu({this.compact = false, super.key});
  @override
  Widget build(BuildContext c, WidgetRef ref) => PopupMenuButton<String>(
    tooltip: tr(c, 'language'),
    onSelected: (v) async {
      try {
        await ref.read(sessionProvider).setLanguage(v);
      } catch (e) {
        if (c.mounted) {
          ScaffoldMessenger.of(
            c,
          ).showSnackBar(SnackBar(content: Text(humanError(c, e))));
        }
      }
    },
    itemBuilder: (_) => [
      for (final e in Words.languageNames.entries)
        CheckedPopupMenuItem(
          value: e.key,
          checked: Localizations.localeOf(c).languageCode == e.key,
          child: Text(e.value, locale: Locale(e.key)),
        ),
    ],
    icon: compact ? const Icon(Icons.language) : null,
    child: compact
        ? null
        : Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.language, size: 20),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    Words.languageNames[Localizations.localeOf(
                          c,
                        ).languageCode] ??
                        Words.languageNames['en']!,
                  ),
                ),
                const Icon(Icons.expand_more, size: 18),
              ],
            ),
          ),
  );
}

class PageFrame extends ConsumerWidget {
  final String title;
  final Widget child;
  final Color color;
  final String? subtitle;
  final bool nav;
  final int selected;
  final bool wide;
  final bool scroll;
  const PageFrame(
    this.title,
    this.child, {
    super.key,
    this.color = KoottuColors.green,
    this.subtitle,
    this.nav = false,
    this.selected = 0,
    this.wide = false,
    this.scroll = true,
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
        toolbarHeight:
            (MediaQuery.textScalerOf(c).scale(19) *
                        (subtitle == null ? 1.65 : 2.6) +
                    10)
                .clamp(60.0, double.infinity)
                .toDouble(),
        backgroundColor: KoottuColors.paper,
        foregroundColor: KoottuColors.word,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: const Divider(height: 1),
        ),
        leading: IconButton(
          tooltip: tr(c, nav ? 'settings' : 'back'),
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
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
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
          // A direct invitation or buyer link can bypass the welcome screen.
          if (const {
            'joinGroup',
            'privacyTitle',
            'buyerPortal',
            'groupCapabilities',
            'cafe',
          }.contains(title))
            const LanguageMenu(compact: true),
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
              child: scroll
                  ? ListView(
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 28),
                      children: [child, const SizedBox(height: 24)],
                    )
                  : child,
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
                                padding: EdgeInsets.symmetric(
                                  horizontal: MediaQuery.sizeOf(c).width < 400
                                      ? 2
                                      : 8,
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
      const Positioned.fill(
        child: CustomPaint(painter: _BrandBackdropPainter()),
      ),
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

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/ui.dart';
import '../shared/product_art.dart';
import 'voice.dart';

const _views = {
  'all': 'dashCurrent',
  'due': 'dashDueList',
  'reviews': 'dashReviewList',
  'money': 'dashPayList',
};

bool _oldDay(Json data) {
  final today = DateTime.now().toUtc().add(
    const Duration(hours: 5, minutes: 30),
  );
  return data['day'] != null &&
      data['day'] != today.toIso8601String().substring(0, 10);
}

// A server suggestion identifies the step, never an arbitrary route or write.
(String, String) dashboardAction(Json row, {String view = 'all'}) {
  final id = Uri.encodeComponent(row['id'] as String);
  final (label, target) = switch (view == 'money' ? 'payment' : row['action']) {
    'quote' => ('follow_up_buyer', '/feasibility'),
    'cost' => ('costFeasibility', '/feasibility'),
    'correction' => ('dashCorrection', '/accounts'),
    'verify' => ('dashCheckPayment', '/accounts'),
    'settle' || 'settlement' => ('dashReviewDistribution', '/accounts'),
    'delivery' => ('dashDelivery', '/accounts'),
    'payment' => ('review_payment_followup', '/accounts'),
    'inspect' => ('dashInspect', '/production'),
    'work' => ('dashWork', '/production'),
    'plan' => ('reviewWork', '/production'),
    'change' => ('dashReviewChange', '/changes'),
    'pause' => ('dashReviewPause', ''),
    'draft' => ('dashContinue', ''),
    _ => ('dashOpen', ''),
  };
  return (label, '/orders/$id$target');
}

String _briefing(BuildContext c, Json data, int joins) {
  // No customer names, addresses, order titles or balances go to speech providers.
  final text = tr(c, 'dashBriefText')
      .replaceAll('{today}', "${data['today_count'] ?? 0}")
      .replaceAll('{late}', "${data['late_count'] ?? 0}")
      .replaceAll('{reviews}', "${data['reviews_count'] ?? 0}")
      .replaceAll('{money}', "${data['money_count'] ?? 0}")
      .replaceAll('{joins}', '$joins');
  final top = (data['items'] as List).firstOrNull;
  if (top == null) return text;
  return '$text ${tr(c, "dashNext")}. ${tr(c, dashboardAction(top).$1)}.';
}

class LeaderPriorities extends ConsumerWidget {
  final Json data;
  final int joins;
  final bool simple;
  const LeaderPriorities(
    this.data, {
    required this.joins,
    required this.simple,
    super.key,
  });

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final epoch = session.generation;
    final saved = _oldDay(data);
    final summary = saved
        ? tr(
            c,
            'dashAsOf',
          ).replaceAll('{day}', displayCalendarDay(c, data['day']))
        : _briefing(c, data, joins);
    final top = (data['items'] as List).firstOrNull;
    final late = data['late_count'] ?? 0;
    void open(String view) async {
      final route = await showModalBottomSheet<String>(
        context: c,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        constraints: const BoxConstraints(maxWidth: 560),
        backgroundColor: KoottuColors.cream,
        builder: (sheet) => FractionallySizedBox(
          heightFactor: .8,
          child: _Worklist(view, epoch),
        ),
      );
      if (route != null &&
          c.mounted &&
          epoch == session.generation &&
          session.role == 'leader') {
        c.push(route);
      }
    }

    Widget count(
      String view,
      String label,
      int number,
      IconData icon,
      Color ink,
    ) {
      return Material(
        color: KoottuColors.paper,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: KoottuColors.line),
          borderRadius: BorderRadius.circular(16),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => open(view),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            child: Column(
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    Icon(icon, color: ink, size: 21),
                    Text(
                      '$number',
                      style: Theme.of(
                        c,
                      ).textTheme.titleLarge?.copyWith(color: ink),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  tr(c, label),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (view == 'due' && late > 0)
                  Text(
                    '$late ${tr(c, "dashLate")}',
                    style: const TextStyle(
                      color: KoottuColors.error,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    final metrics = [
      count(
        'due',
        'dashToday',
        data['today_count'] ?? 0,
        Icons.event_available_rounded,
        KoottuColors.green,
      ),
      count(
        'reviews',
        'dashReviews',
        data['reviews_count'] ?? 0,
        Icons.fact_check_outlined,
        const Color(0xff654488),
      ),
      count(
        'money',
        'dashMoney',
        data['money_count'] ?? 0,
        Icons.account_balance_wallet_outlined,
        const Color(0xff905515),
      ),
    ];
    return StackList([
      if (saved) Notice(summary),
      if (!simple && top != null && !saved)
        LayoutBuilder(
          builder: (c, box) {
            if (box.maxWidth < 260 ||
                MediaQuery.textScalerOf(c).scale(14) > 21) {
              return StackList(metrics, gap: 8);
            }
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final metric in metrics) ...[
                    if (metric != metrics.first) const SizedBox(width: 8),
                    Expanded(child: metric),
                  ],
                ],
              ),
            );
          },
        ),
      if (top != null) ...[
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            heading(c, 'dashNext'),
            TextButton.icon(
              onPressed: () => open('all'),
              icon: const Icon(Icons.list_alt_rounded, size: 19),
              label: Text(tr(c, 'dashAll')),
            ),
          ],
        ),
        DashboardCard(top, onOpen: c.push, oldDay: saved),
      ],
      if (!saved)
        ReadAloud(
          summary,
          key: ValueKey((summary, session.language, epoch)),
          label: 'dashBrief',
        ),
    ], gap: 8);
  }
}

class DashboardCard extends StatelessWidget {
  final Json row;
  final String view;
  final bool oldDay;
  final ValueChanged<String> onOpen;
  const DashboardCard(
    this.row, {
    required this.onOpen,
    this.view = 'all',
    this.oldDay = false,
    super.key,
  });

  @override
  Widget build(BuildContext c) {
    final (label, path) = dashboardAction(row, view: view);
    final done = row['completed'] as int? ?? 0;
    final total = row['quantity'] as int?;
    final hasProgress =
        total != null &&
        total > 0 &&
        [
          'agreed',
          'in_production',
          'delivered',
          'settlement_pending',
          'closed',
        ].contains(row['status']);
    final overdue = !oldDay && row['deadline'] == 'late';
    final color = overdue ? KoottuColors.error : KoottuColors.green;
    final due = row['due'] == null ? null : displayCalendarDay(c, row['due']);
    final when = switch (oldDay ? null : row['deadline']) {
      'today' => tr(c, 'dashToday'),
      'late' => '${tr(c, "dashLate")} · $due',
      'tomorrow' => tr(c, 'dashTomorrow'),
      _ => '${tr(c, "due")} · $due',
    };
    final amountLocale = Localizations.localeOf(c).languageCode;
    return Panel(
      StackList([
        Row(
          children: [
            if (hasProgress) ...[
              Semantics(
                label: tr(
                  c,
                  'dashProgress',
                ).replaceAll('{done}', '$done').replaceAll('{total}', '$total'),
                child: ExcludeSemantics(
                  child: SizedBox.square(
                    dimension: 52,
                    child: Stack(
                      alignment: Alignment.center,
                      fit: StackFit.expand,
                      children: [
                        CircularProgressIndicator(
                          value: (done / total).clamp(0, 1),
                          strokeWidth: 5,
                          color: KoottuColors.green,
                          backgroundColor: KoottuColors.leaf,
                        ),
                        Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '${(done * 100 ~/ total).clamp(0, 100)}%',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                              textScaler: TextScaler.noScaling,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
            ] else if (row['product'] != null) ...[
              ProductArt(
                product: row['product'],
                title: row['title'],
                unit: row['unit'],
                size: 52,
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: StackList([
                Text(row['title'], style: Theme.of(c).textTheme.titleMedium),
                Text(
                  [
                    if (total != null) orderQuantity(c, total, row['unit']),
                    tr(c, row['status']),
                  ].join(' · '),
                  style: const TextStyle(color: KoottuColors.muted),
                ),
                if (due != null && row['deadline'] != null)
                  Text(
                    [when, if (row['time'] != null) row['time']].join(' · '),
                    style: TextStyle(color: color, fontWeight: FontWeight.w700),
                  ),
              ], gap: 3),
            ),
          ],
        ),
        if (view == 'money' || path.endsWith('/accounts')) ...[
          if ((row['buyer_due_paise'] ?? 0) > 0)
            figure(
              c,
              tr(c, 'dashBuyerBalance'),
              money(row['buyer_due_paise'], amountLocale),
            ),
          if ((row['worker_due_paise'] ?? 0) > 0)
            figure(
              c,
              tr(c, 'dashMemberBalance'),
              money(row['worker_due_paise'], amountLocale),
            ),
          if (row['action'] == 'verify' && view == 'money')
            Text(tr(c, 'dashCheckPayment')),
        ],
        ActionButton(label, Icons.arrow_forward_rounded, () => onOpen(path)),
      ], gap: 10),
    );
  }
}

class _Worklist extends ConsumerStatefulWidget {
  final String view;
  final int epoch;
  const _Worklist(this.view, this.epoch);
  @override
  ConsumerState<_Worklist> createState() => _WorklistState();
}

class _WorklistState extends ConsumerState<_Worklist> {
  final cursors = <String>[];
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void page([String? next]) {
    setState(() {
      if (next == null) {
        cursors.removeLast();
      } else {
        cursors.add(next);
      }
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext c) {
    final session = ref.watch(sessionProvider);
    final path = Uri(
      path: '/leader/dashboard',
      queryParameters: {
        'view': widget.view,
        if (cursors.isNotEmpty) 'cursor': cursors.last,
      },
    ).toString();
    return SafeArea(
      child: ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
        children: [
          Row(
            children: [
              Expanded(child: heading(c, _views[widget.view]!)),
              IconButton(
                onPressed: () => Navigator.pop(c),
                tooltip: MaterialLocalizations.of(c).closeButtonTooltip,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          if (session.generation != widget.epoch || session.role != 'leader')
            Notice(tr(c, 'session_changed'), error: true)
          else ...[
            if (cursors.isNotEmpty)
              TextButton(onPressed: page, child: Text(tr(c, 'previousPage'))),
            Load(
              path,
              (response) => StackList([
                if (response['items'].isEmpty) Notice(tr(c, 'dashNone')),
                if (_oldDay(response))
                  Notice(
                    tr(c, 'dashAsOf').replaceAll(
                      '{day}',
                      displayCalendarDay(c, response['day']),
                    ),
                  ),
                for (final row in response['items'])
                  DashboardCard(
                    row,
                    view: widget.view,
                    oldDay: _oldDay(response),
                    onOpen: (p) => Navigator.pop(c, p),
                  ),
                if (response['next_cursor'] case final String next)
                  OutlinedButton(
                    onPressed: () => page(next),
                    child: Text(tr(c, 'nextPage')),
                  ),
              ]),
              key: ValueKey(path),
            ),
          ],
        ],
      ),
    );
  }
}

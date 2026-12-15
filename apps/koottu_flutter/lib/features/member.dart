import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'member_progress.dart';
import 'task_offer.dart';
import 'voice.dart';

export 'member_progress.dart' show progressCount;

class Member extends ConsumerStatefulWidget {
  final String tab;
  const Member(this.tab, {super.key});
  @override
  ConsumerState<Member> createState() => _MemberState();
}

class _MemberState extends ConsumerState<Member> with ApiActions {
  Session get api => ref.read(sessionProvider);
  String t(String k) => tr(context, k);
  Future<void> response(Json a, String decision) async {
    if (busy || ModalRoute.of(context)?.isCurrent != true) return;
    final generation = api.generation;
    Json body = {'revision': a['revision'], 'decision': decision};
    if (decision == 'counter') {
      final v = await edit(context, 'counter', [
        const Input('counter', 'quantity', kind: 'int', min: 1, max: 10000000),
      ]);
      if (v == null) return;
      body.addAll(v);
    } else if (!await confirmDialog(
      context,
      decision,
      [
        '${a["title"]} · ${taskLabel(context, a["operation"])}',
        if (a['batch_name']?.isNotEmpty == true) a['batch_name'],
        '${orderQuantity(context, a["quantity"], a["spec"]["unit"])} · ${displayCalendarDay(context, a["due"])}',
        taskPayLabel(context, a),
      ].join('\n'),
    )) {
      return;
    }
    if (!mounted || api.generation != generation) return;
    await act(() async {
      await api.request('POST', '/assignments/${a['id']}/respond', body: body);
    });
  }

  Future<void> update(Json a, WorkCounts counts, List<Json> jobs) async {
    if (busy || ModalRoute.of(context)?.isCurrent != true) return;
    final generation = api.generation;
    final value = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: KoottuColors.paper,
      constraints: const BoxConstraints(maxWidth: 520),
      builder: (_) => ProgressReview(a, counts, generation),
    );
    if (value == null || !mounted || generation != api.generation) return;
    await act(() async {
      final queue = await api.queue();
      if (!mounted || generation != api.generation) return;
      final latest = WorkCounts.forJobs(jobs, queue)[a['id']]!;
      if (latest.remaining != counts.remaining ||
          latest.needsRefresh ||
          value <= 0 ||
          value > latest.ready) {
        throw const ApiIssue('assignment_quantity_exceeded', 409);
      }
      final id = uuid.v4();
      await api.enqueueProgress(a['batch_id'], {
        'assignment_id': a['id'],
        'event_id': id,
        'delta': value,
        'revision': a['revision'],
        'occurred_at': DateTime.now().toUtc().toIso8601String(),
      });
      if (!mounted || generation != api.generation) return;
      // Show the durable entry immediately even if the radio goes away mid-sync.
      setState(() {});
      try {
        await api.clearDraft('audio:progress:${a["id"]}');
      } finally {
        if (mounted && generation == api.generation) await api.synchronize();
      }
    });
  }

  String units(String label, int n) => t(label).replaceAll('{n}', '$n');

  bool activeAssignment(Json a) =>
      const {'proposed', 'accepted'}.contains(a['status']) &&
      !const {
        'superseded',
        'cancelled',
        'closed',
        'delivered',
        'settlement_pending',
      }.contains(a['order_status']);

  Widget assignment(
    Json a,
    WorkCounts count,
    String today,
    bool queueKnown,
    List<Json> jobs,
  ) {
    final simple = api.simpleMode;
    final active = activeAssignment(a);
    final due = a['due'] as String;
    final dueLabel = displayCalendarDay(context, due);
    final urgent = active && !count.complete && due.compareTo(today) <= 0;
    final title = '${a['title']} · ${taskLabel(context, a["operation"])}';
    final phases = a['spec']['work_phases'] as List? ?? const [];
    final stage = phases.indexWhere(
      (p) => p is List && p.contains(a['operation']),
    );
    final pay = taskPayLabel(context, a);
    final progressLimit =
        active &&
            queueKnown &&
            !count.needsRefresh &&
            a['order_status'] == 'in_production' &&
            count.ready < count.remaining
        ? count.readyLabel(context, a['spec']['unit'])
        : null;
    final total = orderQuantity(context, count.total, a['spec']['unit']);
    final reported = t('workCount')
        .replaceAll('{count}', '${count.reported}')
        .replaceAll('{total}', '${count.total}');
    final canUpdate =
        active &&
        a['status'] == 'accepted' &&
        a['order_status'] == 'in_production' &&
        a['change_pending'] != true &&
        a['sample_issue'] == null &&
        count.ready > 0;
    final details = StackList([
      Text('${t(a['status'])} · v${a['revision']}'),
      for (final field in ['finish', 'criteria'])
        if (a['spec'][field]?.toString().isNotEmpty == true)
          Text(a['spec'][field].toString()),
      if (a['order_status'] == 'superseded') Notice(t('superseded')),
    ], gap: 5);
    return Panel(
      StackList([
        Row(
          children: [
            if (a['status'] == 'accepted' && count.total > 0) ...[
              SizedBox.square(
                dimension: 58,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: CircularProgressIndicator(
                        value: (count.reported / count.total).clamp(0.0, 1.0),
                        strokeWidth: 5,
                        backgroundColor: KoottuColors.leaf,
                        color: KoottuColors.green,
                        semanticsLabel: reported,
                      ),
                    ),
                    ExcludeSemantics(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${(count.reported * 100 ~/ count.total).clamp(0, 100)}%',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
            ],
            Expanded(
              child: StackList([
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                if (stage >= 0 && phases.length > 1)
                  Text(
                    t('flowStage')
                        .replaceAll('{current}', '${stage + 1}')
                        .replaceAll('{count}', '${phases.length}'),
                  ),
                if (a['batch_name']?.isNotEmpty == true) Text(a['batch_name']),
                Text(
                  '${urgent ? t(due == today ? "workDueToday" : "workOverdue") : t("due")} · $dueLabel',
                  style: TextStyle(
                    color: urgent ? KoottuColors.error : KoottuColors.muted,
                    fontWeight: urgent ? FontWeight.bold : FontWeight.normal,
                  ),
                ),
              ], gap: 3),
            ),
          ],
        ),
        if (a['status'] == 'accepted') ...[
          Text(
            a['spec']['unit'] == null
                ? reported
                : '$reported · ${orderUnit(context, a['spec']['unit'], plural: count.total != 1)}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (count.complete)
            Text(
              t('workFinish'),
              style: const TextStyle(
                color: KoottuColors.green,
                fontWeight: FontWeight.bold,
              ),
            )
          else if (active && queueKnown && !count.needsRefresh)
            Text(units('workLeft', count.remaining)),
          if (progressLimit != null) Notice(progressLimit),
          if (count.accepted != null && !count.complete)
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                if (count.accepted! > 0)
                  Text(units('workQuality', count.accepted!)),
                if (count.awaiting > 0)
                  Text(units('workAwaiting', count.awaiting)),
              ],
            ),
          if (count.rejected > 0) Text(units('workRejected', count.rejected)),
          if (count.awaiting > 0 && !count.hasQueue)
            Text(
              t('workSent'),
              style: const TextStyle(
                color: KoottuColors.green,
                fontWeight: FontWeight.bold,
              ),
            ),
        ] else
          Text(total, style: Theme.of(context).textTheme.titleMedium),
        Text(
          pay,
          style: const TextStyle(
            color: KoottuColors.green,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (count.hasQueue || !queueKnown)
          Panel(
            StackList([
              if (count.local > 0) ...[
                subheading(context, count.uploading ? 'uploading' : 'queued'),
                Text(t('workSavedHere')),
                Text(units('workLocalCount', count.local)),
              ],
              if (count.blocked > 0) Text(units('workRetry', count.blocked)),
              if (count.needsRefresh || !queueKnown) Text(t('workUnconfirmed')),
              Wrap(
                spacing: 6,
                children: [
                  if (count.canRetry || count.needsRefresh || !queueKnown)
                    TextButton.icon(
                      onPressed: busy
                          ? null
                          : () => act(() => api.synchronize(retryFailed: true)),
                      icon: const Icon(Icons.sync),
                      label: Text(t('syncNow')),
                    ),
                  TextButton(
                    onPressed: () => context.push('/sync'),
                    child: Text(t('sync')),
                  ),
                ],
              ),
            ], gap: 3),
            color: KoottuColors.honey,
            padding: const EdgeInsets.all(10),
          ),
        if (active && a['change_pending'] == true)
          Notice(t('change_requires_work_review')),
        if (a['order_status'] == 'in_production' && a['sample_issue'] != null)
          Notice("${t('sampleReview')} · ${t('needsAttention')}"),
        if (simple && a['status'] == 'accepted')
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(t('workDetails')),
            children: [details],
          )
        else
          details,
        if (a['status'] == 'proposed' && active)
          Wrap(
            spacing: 7,
            children: [
              if (a['change_pending'] != true && a['order_status'] != 'paused')
                FilledButton(
                  onPressed: busy ? null : () => response(a, 'accept'),
                  child: Text(t('accept')),
                ),
              for (final d in ['decline', 'counter'])
                OutlinedButton(
                  onPressed: busy ? null : () => response(a, d),
                  child: Text(t(d)),
                ),
            ],
          ),
        if (canUpdate)
          ActionButton(
            'updateProgress',
            Icons.add_task_rounded,
            busy || !queueKnown || count.needsRefresh
                ? null
                : () => update(a, count, jobs),
          ),
        if (simple && queueKnown && !count.needsRefresh && active)
          ReadAloud(
            '$title. $total. ${a['status'] == 'accepted' ? '$reported. ${units("workLeft", count.remaining)}. ${progressLimit ?? ""}' : t(a['status'])} ${t("due")} $dueLabel. $pay',
          ),
      ], gap: 9),
      key: ValueKey(a['id']),
    );
  }

  Widget earnings(bool detail) => Load('/members/me/accounts', (v) {
    final approved = money(v['approved_paise'], api.language),
        paid = money(v['paid_paise'], api.language),
        balance = money(v['outstanding_paise'], api.language);
    final speech =
        '${t("approvedEarnings")} $approved. ${t("confirmedPaid")} $paid. ${t("outstanding")} $balance.';
    return Panel(
      StackList([
        subheading(context, 'myEarnings'),
        if (detail && v['lines'].isEmpty)
          const WorkflowArt(ArtScene.earnings, height: 88),
        Text(
          t('outstanding'),
          style: const TextStyle(color: KoottuColors.muted),
        ),
        Text(balance, style: Theme.of(context).textTheme.headlineMedium),
        figure(context, t('approvedEarnings'), approved),
        figure(context, t('confirmedPaid'), paid),
        ReadAloud(speech, label: 'hearAccount'),
        if (!detail)
          TextButton.icon(
            onPressed: () => context.go('/member/earnings'),
            icon: const Icon(Icons.account_balance_wallet_outlined),
            label: Text(t('breakdown')),
          ),
        if (detail) ...[
          const Divider(),
          linkCard(
            context,
            t('paymentHistory'),
            '',
            Icons.payments_outlined,
            () => context.push('/member/payouts'),
          ),
          ActionButton(
            'askAgent',
            Icons.mic_none,
            () => act(() => assistantTool(context, api, null)),
          ),
          for (final policy in v['policies'] ?? [])
            figure(
              context,
              t('policy'),
              '${t(policy['kind'])} · v${policy['revision']}',
            ),
          for (final p in v['payments'] ?? [])
            StackList([
              figure(
                context,
                '${t(p['method'] ?? 'paymentMethod')} · ${t(p['status'])}',
                money(p['amount_paise'], api.language),
              ),
              if (canReviewPayment(p))
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => act(() => reviewPayment(context, api, p)),
                  child: Text(t('reviewEvidence'), textAlign: TextAlign.center),
                ),
            ], gap: 4),
          subheading(context, 'breakdown'),
          for (final line in v['lines'])
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                figure(
                  context,
                  line['description'],
                  money(line['amount_paise']),
                ),
                TextButton(
                  onPressed: () => act(() async {
                    final f = await edit(context, 'correction', [
                      const Input('reason', 'reason', kind: 'long'),
                    ]);
                    if (f != null) {
                      await api.request(
                        'POST',
                        '/corrections',
                        body: {
                          ...f,
                          'order_id': line['order_id'],
                          'source': line['id'],
                        },
                      );
                    }
                  }),
                  child: Text(t('correction')),
                ),
              ],
            ),
          for (final ca in v['corrections'])
            figure(context, ca['reason'], t(ca['status'])),
        ],
      ]),
    );
  }, epoch: epoch);
  Widget work(Json v, List<Json> queue, bool queueKnown) {
    final c = context;
    final home = widget.tab == 'home';
    final items = List<Json>.from(v['items']);
    final focus = home || GoRouter.maybeOf(c) == null
        ? null
        : GoRouterState.of(c).uri.queryParameters['order'];
    final today = DateTime.now()
        .toUtc()
        .add(const Duration(hours: 5, minutes: 30))
        .toIso8601String()
        .substring(0, 10);
    final counts = WorkCounts.forJobs(items, queue);
    bool open(Json a) => activeAssignment(a) && !counts[a['id']]!.complete;
    int priority(Json a) {
      final count = counts[a['id']]!;
      if (count.canRetry || count.needsRefresh) return 0;
      if (!open(a)) return 3;
      if ((a['status'] == 'accepted' && count.ready == 0) ||
          a['order_status'] == 'paused' ||
          a['change_pending'] == true ||
          a['sample_issue'] != null) {
        return 2;
      }
      return 1;
    }

    items.sort((a, b) {
      if (focus != null &&
          (a['order_id'] == focus) != (b['order_id'] == focus)) {
        return a['order_id'] == focus ? -1 : 1;
      }
      final rank = priority(a).compareTo(priority(b));
      if (rank != 0) return rank;
      final byDue = (a['due'] as String).compareTo(b['due']);
      if (byDue != 0) return priority(a) == 3 ? -byDue : byDue;
      return (a['id'] as String).compareTo(b['id']);
    });
    final visible = home
        ? items
              .where((a) => priority(a) != 3)
              .take(api.simpleMode ? 1 : 3)
              .toList()
        : items;
    final active = items.where(open);
    final summary = t('workDueSummary')
        .replaceAll(
          '{today}',
          '${active.where((a) => a["due"] == today).length}',
        )
        .replaceAll(
          '{late}',
          '${active.where((a) => (a["due"] as String).compareTo(today) < 0).length}',
        );
    return StackList([
      if (!home)
        linkCard(
          c,
          t('workProfile'),
          '',
          Icons.badge_outlined,
          () => c.push('/member/profile'),
        )
      else
        DashboardGreeting(api.me?['profile']['name'] ?? '', summary),
      if (!queueKnown && items.isNotEmpty)
        Notice(t('workUnconfirmed'), error: true),
      for (final ch
          in List<Json>.from(v['changes'])..sort((a, b) {
            if (focus != null &&
                (a['order_id'] == focus) != (b['order_id'] == focus)) {
              return a['order_id'] == focus ? -1 : 1;
            }
            return (a['own_decision'] == null ? 0 : 1).compareTo(
              b['own_decision'] == null ? 0 : 1,
            );
          }))
        if (!home || ch['own_decision'] == null)
          Panel(
            StackList([
              subheading(c, 'changeRipple'),
              if (ch['order_title'] != null)
                Text(
                  ch['order_title'],
                  style: Theme.of(c).textTheme.titleMedium,
                ),
              Text(ch['request']),
              figure(c, t('extraLabour'), money(ch['labour_per_unit_paise'])),
              if (ch['my_estimated_extra_paise'] != null)
                figure(
                  c,
                  t('myExtraEstimate'),
                  money(ch['my_estimated_extra_paise']),
                ),
              figure(c, t('due'), displayCalendarDay(c, ch['revised_due'])),
              if (ch['own_decision'] == null)
                Wrap(
                  spacing: 8,
                  children: [
                    for (final decision in ['approve', 'decline'])
                      OutlinedButton(
                        onPressed: () => act(() async {
                          final generation = api.generation;
                          if (await confirmDialog(
                                c,
                                decision,
                                [
                                  ch['order_title'],
                                  ch['request'],
                                ].whereType<String>().join('\n'),
                              ) &&
                              mounted &&
                              api.generation == generation) {
                            await api.request(
                              'POST',
                              '/changes/${ch['id']}/approve',
                              body: {
                                'revision': ch['revision'],
                                'decision': decision,
                              },
                            );
                          }
                        }),
                        child: Text(t(decision)),
                      ),
                  ],
                )
              else
                Text(t(ch['own_decision']['decision'])),
            ]),
            color: KoottuColors.honey,
          ),

      if (visible.isEmpty)
        Panel(
          StackList([
            const WorkflowArt(ArtScene.work, height: 88),
            Text(
              t(items.isEmpty ? 'emptyWork' : 'workNoCurrent'),
              textAlign: TextAlign.center,
            ),
          ]),
        ),
      for (final a in visible)
        assignment(a, counts[a['id']]!, today, queueKnown, items),
      if (home && items.length > visible.length)
        OutlinedButton.icon(
          onPressed: () => c.go('/member/work'),
          icon: const Icon(Icons.work_outline),
          label: Text(t('workAll')),
        ),
      if (home) earnings(false),
      if (!api.simpleMode || !home)
        ActionButton(
          'myAvailability',
          Icons.event_available,
          busy
              ? null
              : () async {
                  if (ModalRoute.of(c)?.isCurrent != true) return;
                  final generation = api.generation;
                  final tasks = <String>{
                    for (final a in items.where(activeAssignment))
                      a['operation'],
                    for (final a in items.where(activeAssignment))
                      ...List<String>.from(
                        a['spec']['production_steps'] ?? const [],
                      ),
                    ...List<String>.from(api.me?['steps'] ?? const []),
                  };
                  final v = await _availability(c, tasks, today);
                  if (v != null && mounted && generation == api.generation) {
                    await act(() async {
                      await api.request('POST', '/me/availability', body: v);
                    });
                  }
                },
          color: KoottuColors.plum,
        ),
    ]);
  }

  @override
  Widget build(BuildContext c) {
    final session = ref.watch(sessionProvider);
    final tab = widget.tab;
    final idx = ['home', 'work', 'earnings', 'support'].indexOf(tab);
    final content = tab == 'earnings'
        ? earnings(true)
        : tab == 'support'
        ? StackList([
            for (final e in [
              ('workProfile', '/member/profile'),
              ('assistance', '/consent'),
              ('settings', '/settings'),
              ('sync', '/sync'),
            ])
              linkCard(c, t(e.$1), '', Icons.chevron_right, () => c.push(e.$2)),
          ])
        : Load(
            '/me/work',
            (v) => v['items'].isEmpty
                ? work(v, const [], true)
                : FutureBuilder<List<Json>>(
                    key: ValueKey(session.generation),
                    future: session.queue(),
                    builder: (_, snapshot) {
                      if (!snapshot.hasData && !snapshot.hasError) {
                        return const LinearProgressIndicator();
                      }
                      return work(
                        v,
                        snapshot.data ?? const [],
                        snapshot.hasData,
                      );
                    },
                  ),
            epoch: epoch,
          );
    return PageFrame(
      tab == 'home' || tab == 'work' ? 'myWork' : tab,
      StackList([...feedback, content]),
      color: KoottuColors.plum,
      subtitle: t('shgMember'),
      nav: true,
      selected: idx,
    );
  }
}

Future<Json?> _availability(
  BuildContext context,
  Set<String> tasks,
  String today,
) {
  final selected = <String>{};
  String day = today;
  int? capacity;
  bool validate = false;
  return showModalBottomSheet<Json>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: KoottuColors.paper,
    constraints: const BoxConstraints(maxWidth: 520),
    builder: (_) => StatefulBuilder(
      builder: (c, change) {
        final valid =
            capacity != null && capacity! >= 0 && capacity! <= 1000000000000;
        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: StackList([
                heading(c, 'myAvailability'),
                OutlinedButton.icon(
                  onPressed: () async {
                    FocusScope.of(c).unfocus();
                    final date = await showDatePicker(
                      context: c,
                      initialDate: DateTime.parse(day),
                      firstDate: DateTime.parse(today),
                      lastDate: DateTime(9999, 12, 31),
                    );
                    if (c.mounted && date != null) {
                      change(
                        () => day = date.toIso8601String().split('T').first,
                      );
                    }
                  },
                  icon: const Icon(Icons.calendar_today_outlined),
                  label: Text(displayCalendarDay(c, day)),
                ),
                TextField(
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: tr(c, 'dailyCapacity'),
                    errorText: validate && !valid
                        ? tr(c, 'invalidValue')
                        : null,
                  ),
                  onChanged: (text) =>
                      change(() => capacity = parseWhole(text)),
                ),
                Text(tr(c, 'offerSkills')),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final task in tasks)
                      FilterChip(
                        label: Text(taskLabel(c, task)),
                        selected: selected.contains(task),
                        onSelected:
                            selected.length >= 5 && !selected.contains(task)
                            ? null
                            : (on) => change(() {
                                if (on) {
                                  selected.add(task);
                                } else {
                                  selected.remove(task);
                                }
                              }),
                      ),
                  ],
                ),
                if (validate && selected.isEmpty)
                  Notice(tr(c, 'required'), error: true),
                ActionButton('confirm', Icons.check_rounded, () {
                  if (!valid || selected.isEmpty) {
                    change(() => validate = true);
                    return;
                  }
                  Navigator.pop<Json>(c, {
                    'day': day,
                    'capacity': capacity,
                    'skills': selected.toList(),
                  });
                }),
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: Text(tr(c, 'cancel')),
                ),
              ]),
            ),
          ),
        );
      },
    ),
  );
}

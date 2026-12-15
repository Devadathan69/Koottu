import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'voice.dart';

/// Suggest a count from one unambiguous numeral. A second quantity, a
/// decimal amount or a negative count needs manual review instead.
String? progressCount(String speech) {
  final text = normalizeDigits(speech);
  if (RegExp(
    r'(?:\b(?:not|no|never|minus|remaining|left)\b|ഇല്ല|അല്ല|ബാക്കി|नहीं|बाकी|[.₹]\s*\d|\d\s*%)',
    caseSensitive: false,
  ).hasMatch(text)) {
    return null;
  }
  if (RegExp(r'[-−]\s*\d').hasMatch(text)) return null;
  final matches = RegExp(r'\d+').allMatches(text);
  if (matches.length != 1) return null;
  final count = parseWhole(matches.single[0]!);
  return count != null && count > 0 && count <= 10000000
      ? count.toString()
      : null;
}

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
      '${t(a['operation'])} · ${orderQuantity(context, a['quantity'], a['spec']['unit'])} · ${money(a['rate_paise'])}',
    )) {
      return;
    }
    if (!mounted || api.generation != generation) return;
    await api.request('POST', '/assignments/${a['id']}/respond', body: body);
  }

  Future<void> update(Json a) async {
    final generation = api.generation;
    final remaining = a['quantity'] - a['reported'];
    final field = GlobalKey<FormFieldState<String>>();
    int? draft;
    String? speech;
    String? suggested;
    final count = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(t('updateProgress')),
        content: SingleChildScrollView(
          child: StackList([
            if (a['batch_name']?.isNotEmpty == true) Text(a['batch_name']),
            Text('${a['title']} · ${t(a['operation'])} · v${a['revision']}'),
            VoiceCapture('progress:${a['id']}', (text, _) {
              speech = text;
              final suggestion = progressCount(text);
              if (count.text.isEmpty || count.text == suggested) {
                count.text = suggestion ?? '';
              }
              suggested = suggestion;
            }),
            Text(t('newUnitsHint')),
            TextFormField(
              key: field,
              controller: count,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: t('newUnits'),
                errorMaxLines: 4,
              ),
              validator: (raw) {
                final value = parseWhole(raw ?? '');
                if (value == null || value <= 0) return t('invalid_quantity');
                return value > remaining
                    ? t('assignment_quantity_exceeded')
                    : null;
              },
            ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text(t('cancel')),
          ),
          FilledButton(
            onPressed: () {
              if (field.currentState?.validate() != true) return;
              draft = parseWhole(count.text);
              Navigator.pop(d, true);
            },
            child: Text(t('reviewFields')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || generation != api.generation) return;
    final value = draft!;
    if (!await confirmDialog(
      context,
      'confirmProgress',
      '${speech ?? a['title']}\n${t(a['operation'])} · ${orderQuantity(context, value, a['spec']['unit'])} · v${a['revision']}',
    )) {
      return;
    }
    if (!mounted || generation != api.generation) return;
    final id = uuid.v4();
    await api.enqueueProgress(a['batch_id'], {
      'assignment_id': a['id'],
      'event_id': id,
      'delta': value,
      'revision': a['revision'],
      'occurred_at': DateTime.now().toUtc().toIso8601String(),
    });
    if (!mounted || generation != api.generation) return;
    await api.clearDraft('audio:progress:${a['id']}');
    await api.synchronize();
    if (mounted) context.push('/sync');
  }

  Widget assignment(Json a) => Panel(
    StackList([
      Row(
        children: [
          if (a['spec']['unit'] == 'bag')
            Image.asset('assets/bag_v2.png', width: 62, height: 75)
          else
            const Icon(Icons.inventory_2_outlined, size: 43),
          const SizedBox(width: 14),
          Expanded(
            child: StackList([
              Text(
                t(a['operation']),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(
                orderQuantity(context, a['quantity'], a['spec']['unit']),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Text('${t("due")} · ${a['due']}'),
              Text(
                t(a['status']),
                style: const TextStyle(
                  color: KoottuColors.plum,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ], gap: 3),
          ),
        ],
      ),
      Text('${a['title']} · v${a['revision']} · ${money(a['rate_paise'])}'),
      Text('${a['spec']['finish']} · ${a['spec']['criteria']}'),
      if (a['order_status'] != 'superseded' && a['change_pending'] == true)
        Notice(t('change_requires_work_review')),
      if (a['order_status'] == 'in_production' && a['sample_issue'] != null)
        Notice("${t('sampleReview')} · ${t('needsAttention')}"),
      if (a['status'] == 'proposed' && a['order_status'] != 'superseded')
        Wrap(
          spacing: 7,
          children: [
            for (final d in [
              if (a['change_pending'] != true && a['order_status'] != 'paused')
                'accept',
              'decline',
              'counter',
            ])
              OutlinedButton(
                onPressed: busy ? null : () => act(() => response(a, d)),
                child: Text(t(d)),
              ),
          ],
        ),
      if (a['status'] == 'accepted' &&
          a['order_status'] == 'in_production' &&
          a['change_pending'] != true &&
          a['sample_issue'] == null &&
          a['reported'] < a['quantity'])
        ActionButton(
          'updateProgress',
          Icons.check_circle_outline,
          busy ? null : () => act(() => update(a)),
          color: KoottuColors.plum,
        ),
    ]),
    color: KoottuColors.lavender,
  );
  Widget earnings(bool detail) => Load('/members/me/accounts', (v) {
    final approved = money(v['approved_paise'], api.language),
        paid = money(v['paid_paise'], api.language),
        balance = money(v['outstanding_paise'], api.language);
    final speech =
        '${t("approvedEarnings")} $approved. ${t("confirmedPaid")} $paid. ${t("outstanding")} $balance.';
    return Panel(
      StackList([
        subheading(context, 'myEarnings'),
        figure(context, t('approvedEarnings'), approved),
        figure(context, t('confirmedPaid'), paid),
        figure(context, t('outstanding'), balance),
        ReadAloud(speech, label: 'hearAccount'),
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
  @override
  Widget build(BuildContext c) {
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
            (v) => StackList([
              if (tab == 'work')
                linkCard(
                  c,
                  t('workProfile'),
                  '',
                  Icons.badge_outlined,
                  () => c.push('/member/profile'),
                ),
              if (tab == 'home')
                Panel(
                  StackList([
                    Text(
                      '${t("hello")}, ${api.me?['profile']['name']}',
                      style: Theme.of(c).textTheme.titleLarge,
                    ),
                    Text(t('todayWork')),
                  ], gap: 2),
                  color: KoottuColors.peach,
                ),
              if (v['items'].isEmpty) Notice(t('emptyWork')),
              for (final a in (v['items'] as List).reversed) assignment(a),
              for (final ch in v['changes'])
                Panel(
                  StackList([
                    subheading(c, 'changeRipple'),
                    Text(ch['request']),
                    figure(
                      c,
                      t('extraLabour'),
                      money(ch['labour_per_unit_paise']),
                    ),
                    if (ch['my_estimated_extra_paise'] != null)
                      figure(
                        c,
                        t('myExtraEstimate'),
                        money(ch['my_estimated_extra_paise']),
                      ),
                    figure(c, t('due'), ch['revised_due']),
                    if (ch['own_decision'] == null)
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final decision in ['approve', 'decline'])
                            OutlinedButton(
                              onPressed: () => act(() async {
                                if (await confirmDialog(
                                  c,
                                  decision,
                                  ch['request'],
                                )) {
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
              if (tab == 'home') earnings(false),
              ActionButton(
                'myAvailability',
                Icons.event_available,
                () => act(() async {
                  final v = await edit(c, 'myAvailability', [
                    const Input('day', 'date', kind: 'date'),
                    const Input(
                      'capacity',
                      'dailyCapacity',
                      kind: 'int',
                      max: 1000000000000,
                    ),
                    Input(
                      'skill',
                      'operation',
                      choices: {
                        for (final k in api.me?['steps'] as List? ?? [])
                          k: t(k),
                      },
                    ),
                  ]);
                  if (v != null) {
                    await api.request(
                      'POST',
                      '/me/availability',
                      body: {
                        'day': v['day'],
                        'capacity': v['capacity'],
                        'skills': [v['skill']],
                      },
                    );
                  }
                }),
                color: KoottuColors.plum,
              ),
            ]),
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

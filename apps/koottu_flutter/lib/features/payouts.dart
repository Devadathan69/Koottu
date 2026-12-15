import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';

class WorkerPayouts extends ConsumerWidget {
  const WorkerPayouts({super.key});

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final leader = session.role == 'leader';
    if (session.token == null || !leader && session.role != 'member') {
      return PageFrame(
        'workerPayouts',
        Notice(tr(c, 'role_forbidden'), error: true),
      );
    }
    // Keep the pending action and the reviewed lines outside PageFrame's
    // lazy list, which can dispose off-screen children during a refresh.
    return _Accounts(
      key: ValueKey((session.generation, session.role, session.person)),
    );
  }
}

class _Accounts extends ConsumerStatefulWidget {
  const _Accounts({super.key});
  @override
  ConsumerState<_Accounts> createState() => _AccountsState();
}

class _AccountsState extends ConsumerState<_Accounts> with ApiActions {
  Session get api => ref.read(sessionProvider);
  bool get leader => api.role == 'leader';
  String t(String key) => tr(context, key);
  String amount(dynamic value) => money(value, api.language);
  Future<Json>? snapshot;
  bool showBatches = false;
  final excluded = <String>{};

  void refresh() {
    setState(() {
      snapshot = null;
    });
  }

  Future<void> change(Future<void> Function() operation) async {
    if (busy) return;
    await act(operation);
    // A network error may follow a successful write. Recheck balances even
    // on failure, without persisting a payment in the offline retry queue.
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error!)));
    }
    refresh();
  }

  Future<void> manual(Json worker, Json order, bool sandbox) async {
    final generation = api.generation;
    final fields = await edit(context, 'manualPayment', [
      Input(
        'method',
        'paymentMethod',
        choices: {
          for (final method in ['cash', 'bank', 'upi']) method: t(method),
        },
      ),
      Input(
        'amount_paise',
        'amount',
        kind: 'money',
        min: 1,
        max: order['payable_paise'],
      ),
      const Input('paid_on', 'paymentDate', kind: 'date'),
      const Input('evidence', 'paymentReference', maxLength: 400),
    ]);
    if (fields == null || !mounted || generation != api.generation) return;
    final value = fields['amount_paise'] as int;
    if (value <= 0 || value > order['payable_paise']) {
      throw const ApiIssue('payment_exceeds_due', 422);
    }
    final demo = sandbox && api.demo;
    final accepted = await confirmDialog(
      context,
      'reviewEvidence',
      [
        worker['name'],
        order['title'],
        '${t(fields['method'])} · ${amount(value)}',
        fields['paid_on'],
        fields['evidence'],
        demo ? t('fySandbox') : t('independentPayment'),
        t('reviewEvidenceHint'),
      ].join('\n'),
    );
    if (!accepted || !mounted || generation != api.generation) return;
    await api.request(
      'POST',
      '/orders/${order['order_id']}/payments',
      body: {
        ...fields,
        'direction': 'member_payment',
        'member_id': worker['member_id'],
        'expected_version': order['version'],
        'reviewed': true,
        'status': demo ? 'confirmed' : 'initiated',
      },
    );
  }

  String? paymentDay(String? value) => DateTime.tryParse(value ?? '')
      ?.toUtc()
      .add(const Duration(hours: 5, minutes: 30))
      .toIso8601String()
      .split('T')
      .first;

  Widget payment(Json row) {
    final method = row['method'] as String?;
    final paidOn = row['paid_on'] ?? paymentDay(row['confirmed_at']);
    return StackList([
      const Divider(),
      figure(
        context,
        '${method == null ? t("unknown") : t(method)} · ${t(row["status"])}',
        amount(row['amount_paise']),
      ),
      figure(context, t('paymentDate'), displayCalendarDay(context, paidOn)),
      if (row['reversed_at'] != null)
        figure(
          context,
          t('reversed'),
          displayCalendarDay(context, paymentDay(row['reversed_at'])),
        ),
      if (row['evidence'] != null)
        figure(context, t('evidence'), row['evidence']),
      if (canReviewPayment(row))
        OutlinedButton(
          onPressed: busy
              ? null
              : () => change(() => reviewPayment(context, api, row)),
          child: Text(t('reviewEvidence')),
        ),
    ], gap: 3);
  }

  Widget workerCard(Json worker, List payments, bool sandbox) {
    final history = payments.where(
      (p) => p['member_id'] == worker['member_id'],
    );
    final orders = worker['orders'] as List;
    return Panel(
      StackList([
        Text(worker['name'], style: Theme.of(context).textTheme.titleLarge),
        for (final (label, key) in const [
          ('approvedEarnings', 'approved_paise'),
          ('confirmedPaid', 'paid_paise'),
          ('outstanding', 'outstanding_paise'),
          ('payoutReserved', 'reserved_paise'),
          ('payableNow', 'payable_paise'),
        ])
          figure(context, t(label), amount(worker[key])),
        for (final order in orders)
          Panel(
            StackList([
              Text(
                order['title'],
                style: Theme.of(context).textTheme.titleMedium,
              ),
              figure(
                context,
                t('outstanding'),
                amount(order['outstanding_paise']),
              ),
              if (order['reserved_paise'] > 0)
                figure(
                  context,
                  t('payoutReserved'),
                  amount(order['reserved_paise']),
                ),
              figure(context, t('payableNow'), amount(order['payable_paise'])),
              if (!order['settled'] && order['outstanding_paise'] > 0)
                Text(t('approved_settlement_required')),
              if (leader && order['settled'] && order['payable_paise'] > 0)
                ActionButton(
                  'manualPayment',
                  Icons.receipt_long_outlined,
                  busy
                      ? null
                      : () => change(() => manual(worker, order, sandbox)),
                ),
              for (final row in history)
                if (row['order_id'] == order['order_id']) payment(row),
            ], gap: 4),
            color: KoottuColors.leaf,
          ),
        for (final row in history)
          if (!orders.any((o) => o['order_id'] == row['order_id']))
            payment(row),
        if (history.isEmpty) Text(t('noPayments')),
      ], gap: 6),
    );
  }

  Future<void> draft(Map<String, String> choices) async {
    final generation = api.generation;
    final form = await edit(context, 'payoutDraft', [
      Input(
        'order_id',
        'orderTitle',
        choices: choices,
        initial: choices.length == 1 ? choices.keys.single : '',
      ),
    ], submit: 'confirm');
    if (form == null || !mounted || generation != api.generation) return;
    await api.request('POST', '/payouts/batches', body: form);
  }

  Future<void> cancel(Json batch) async {
    final generation = api.generation;
    final form = await edit(context, 'payoutCancel', [
      const Input('reason', 'reason', kind: 'long'),
    ], submit: 'confirm');
    if (form == null || !mounted || generation != api.generation) return;
    await api.request(
      'POST',
      '/payouts/batches/${batch['id']}/cancel',
      body: {'expected_version': batch['version'], ...form},
    );
  }

  int total(List<Json> selected) =>
      selected.fold<int>(0, (sum, line) => sum + (line['amount_paise'] as int));

  Future<void> reviewBatch(
    Json batch,
    String order,
    List<Json> selected,
    bool draft,
  ) async {
    final generation = api.generation;
    if (selected.isEmpty) throw const ApiIssue('payout_lines_required', 422);
    final excludedIds = [
      for (final line in batch['lines'])
        if (excluded.contains(line['id'])) line['id'],
    ];
    final accepted = await confirmDialog(
      context,
      draft ? 'payoutApprove' : 'payoutSubmit',
      [
        t('fySandbox'),
        order,
        for (final line in selected)
          '${line['name']} · ${amount(line['amount_paise'])}',
        '${t('payoutTotal')} · ${amount(total(selected))}',
        draft ? t('payoutExcludeHint') : t('payoutSubmitHint'),
      ].join('\n'),
    );
    if (!accepted || !mounted || generation != api.generation) return;
    final action = draft ? 'approve' : 'submit';
    await api.request(
      'POST',
      '/payouts/batches/${batch['id']}/$action',
      body: {
        'expected_version': batch['version'],
        'reviewed': true,
        if (draft) 'excluded': excludedIds,
      },
    );
    excluded.removeAll(excludedIds);
  }

  Widget batchCard(Json batch, String order, bool enabled) {
    final lines = (batch['lines'] as List)
        .cast<Json>()
        .where((line) => leader || line['member_id'] == api.person)
        .toList();
    if (lines.isEmpty) return const SizedBox.shrink();
    final status = leader ? batch['status'] : lines.first['status'];
    final draft = status == 'draft';
    final review = leader && (draft || status == 'approved');
    final selected = lines
        .where(
          (line) => draft
              ? !excluded.contains(line['id'])
              : line['status'] == 'approved',
        )
        .toList();
    final sandbox = batch['sandbox'] == true;
    return Panel(
      StackList([
        Text(order, style: Theme.of(context).textTheme.titleMedium),
        Text(
          'ID · ${batch['id']}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        figure(context, sandbox ? t('sandbox') : t('status'), t(status)),
        if (leader && draft) Text(t('payoutExcludeHint')),
        for (final line in lines) ...[
          if (leader && draft)
            CheckboxListTile(
              value: !excluded.contains(line['id']),
              contentPadding: EdgeInsets.zero,
              title: Text(line['name']),
              subtitle: Text(amount(line['amount_paise'])),
              onChanged: busy
                  ? null
                  : (include) => setState(() {
                      if (include == true) {
                        excluded.remove(line['id']);
                      } else {
                        excluded.add(line['id']);
                      }
                    }),
            )
          else
            figure(
              context,
              line['name'],
              '${amount(line['amount_paise'])} · ${t(line['status'])}',
            ),
          if (line['provider_id'] != null)
            figure(context, t('payoutProviderId'), line['provider_id']),
        ],
        if (review) ...[
          figure(context, t('payoutTotal'), amount(total(selected))),
          if (selected.isEmpty) Text(t('payout_lines_required')),
          if (enabled && sandbox)
            ActionButton(
              draft ? 'payoutApprove' : 'payoutSubmit',
              draft ? Icons.fact_check_outlined : Icons.outbox_outlined,
              busy || selected.isEmpty
                  ? null
                  : () => change(
                      () => reviewBatch(batch, order, selected, draft),
                    ),
            ),
          OutlinedButton(
            onPressed: busy ? null : () => change(() => cancel(batch)),
            child: Text(t('payoutCancel')),
          ),
        ],
      ], gap: 6),
    );
  }

  Widget batchList(Json data, List<Json> workers, bool sandbox) {
    final enabled = data['enabled'] == true && sandbox && api.demo;
    final batches = (data['batches'] as List).cast<Json>();
    final open = {
      for (final b in batches)
        if (b['status'] == 'draft') b['order_id'],
    };
    final orders = <String, Json>{
      for (final worker in workers)
        for (final order in worker['orders']) order['order_id']: order,
    };
    final choices = <String, String>{
      for (final worker in workers)
        for (final order in worker['orders'])
          if (order['settled'] &&
              order['payable_paise'] > 0 &&
              !open.contains(order['order_id']))
            order['order_id']: order['title'],
    };
    return StackList([
      if (leader) ...[
        if (!enabled) Notice(t('payout_unavailable')),
        Text(t('payoutDraftHint')),
        if (choices.isNotEmpty)
          ActionButton(
            'payoutDraft',
            Icons.playlist_add,
            busy ? null : () => change(() => draft(choices)),
          ),
      ],
      if (batches.isEmpty) Text(t('noPayoutBatches')),
      if (sandbox && batches.isNotEmpty) Text(t('payoutSubmitHint')),
      for (final batch in batches)
        batchCard(
          batch,
          orders[batch['order_id']]?['title'] ?? batch['order_id'],
          enabled,
        ),
    ]);
  }

  Widget render(Json data) {
    final sandbox = data['sandbox'] == true;
    final workers = (data['workers'] as List)
        .cast<Json>()
        .where((w) => leader || w['member_id'] == api.person)
        .toList();
    return StackList([
      if (sandbox) Notice(t('fySandbox')),
      if (leader && !sandbox) Text(t('recordOnly')),
      if (!sandbox) Text(t('independentPayment')),
      Text(t('payoutReservedNote')),
      OutlinedButton.icon(
        onPressed: busy ? null : refresh,
        icon: const Icon(Icons.refresh),
        label: Text(t('refreshPayouts')),
      ),
      ...feedback,
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final tab in [false, true])
            ChoiceChip(
              label: Text(t(tab ? 'payoutBatches' : 'payoutBalances')),
              selected: showBatches == tab,
              onSelected: busy
                  ? null
                  : (_) => setState(() => showBatches = tab),
            ),
        ],
      ),
      if (showBatches)
        batchList(data, workers, sandbox)
      else ...[
        if (workers.isEmpty) Notice(t('no_payable_dues')),
        for (final worker in workers)
          workerCard(worker, data['payments'], sandbox),
      ],
    ]);
  }

  @override
  Widget build(BuildContext c) => PageFrame(
    leader ? 'workerPayouts' : 'paymentHistory',
    FutureBuilder<Json>(
      future: snapshot ??= api.request('GET', '/payouts'),
      builder: (c, s) {
        if (s.connectionState != ConnectionState.done) {
          return const LinearProgressIndicator();
        }
        if (s.hasError) {
          return StackList([
            Notice(humanError(c, s.error), error: true),
            ActionButton('retry', Icons.refresh, refresh),
          ]);
        }
        return render(s.requireData);
      },
    ),
    subtitle: api.me?['group']?['name'],
    color: leader ? KoottuColors.green : KoottuColors.plum,
  );
}

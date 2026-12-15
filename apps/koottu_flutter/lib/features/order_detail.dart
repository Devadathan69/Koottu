import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'experience.dart';
import 'order_flow.dart';
import 'voice.dart';

// 0.1 × 3 must be sent as 0.3. A floating-point product with extra
// decimal places is rejected before the API can check the sample.
String sampleConsumption(String measurement, int quantity) {
  if (!validConsumption(measurement) || quantity <= 0) {
    throw const ApiIssue('invalidValue', 422);
  }
  final parts = normalizeDigits(measurement).split('.');
  final scaled =
      BigInt.parse(parts.first.isEmpty ? '0' : parts.first) *
          BigInt.from(10000) +
      BigInt.parse((parts.length > 1 ? parts.last : '').padRight(4, '0'));
  final digits = (scaled * BigInt.from(quantity)).toString().padLeft(5, '0');
  final point = digits.length - 4;
  final fraction = digits.substring(point).replaceFirst(RegExp(r'0+$'), '');
  if (point > 8) throw const ApiIssue('invalidValue', 422);
  return digits.substring(0, point) + (fraction.isEmpty ? '' : '.$fraction');
}

class OrderDetail extends ConsumerStatefulWidget {
  final String id, section;
  const OrderDetail(this.id, {this.section = 'overview', super.key});
  @override
  ConsumerState<OrderDetail> createState() => _OrderState();
}

class _OrderState extends ConsumerState<OrderDetail> with ApiActions {
  Session get api => ref.read(sessionProvider);
  String get path => '/orders/${widget.id}';
  Json result = {};
  String t(String k) => tr(context, k);
  Future<Json> mutate(Json o, String suffix, Json body) => api.request(
    'POST',
    suffix.startsWith('/') ? suffix : '$path/$suffix',
    body: {'expected_version': o['version'], ...body},
  );
  Future<void> form(Json o, String op, String name, List<Input> fields) async {
    final generation = api.generation;
    final f = await edit(context, name, fields, submit: 'confirm');
    if (f == null || !mounted || api.generation != generation) return;
    await mutate(o, op, f);
  }

  Future<void> costs(Json o) async {
    final lines = <Json>[];
    while (true) {
      if (!mounted) return;
      final f = await edit(context, 'addCost', [
        Input(
          'category',
          'category',
          choices: {
            for (final k in [
              'material',
              'labour',
              'setup',
              'inspection',
              'packing',
              'transport',
              'coordination',
              'other',
            ])
              k: t(k),
          },
        ),
        const Input('label', 'description'),
        const Input(
          'quantity',
          'consumption',
          kind: 'consumption',
          initial: '1',
        ),
        const Input('unit', 'unit'),
        const Input('unit_price_paise', 'rate', kind: 'money'),
        const Input('waste_percent', 'waste', kind: 'percent', initial: '0'),
        Input(
          'provenance',
          'source',
          choices: {'measured': t('measured'), 'estimated': t('estimated')},
        ),
      ]);
      if (f == null) return;
      final choices = <String, Map<String, dynamic>>{};
      for (final sample in o['samples']) {
        if (sample['decision'] == 'accepted' &&
            sample['revision'] == o['revision']) {
          for (final metric in (sample['observations'] as Map).entries) {
            choices['${sample['id']}/${metric.key}'] = {
              'sample_id': sample['id'],
              'measurement': metric.key,
              'value': metric.value,
            };
          }
        }
      }
      if (choices.isNotEmpty && f['provenance'] == 'measured') {
        if (!mounted) return;
        final v = await edit(context, 'sampleReview', [
          Input(
            'metric',
            'sampleBasis',
            required: false,
            choices: {
              for (final e in choices.entries)
                e.key: '${e.value['measurement']} · ${e.value['value']}',
            },
          ),
        ]);
        if (v == null) return;
        final source = choices[v['metric']];
        if (source != null) {
          f['sample_id'] = source['sample_id'];
          f['measurement'] = source['measurement'];
          f['quantity'] = sampleConsumption(
            source['value'].toString(),
            o['spec']['fields']['quantity'],
          );
        }
      }
      lines.add(f);
      if (!mounted) return;
      final more = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(t('costInputs')),
          content: SingleChildScrollView(
            child: StackList([
              for (final l in lines)
                Text(
                  "${l['label']} · ${l['quantity']} ${l['unit']} × ${money(l['unit_price_paise'])}",
                ),
            ]),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, 'more'),
              child: Text(t('addCost')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, 'quote'),
              child: Text(t('calculateQuote')),
            ),
          ],
        ),
      );
      if (more == null) return;
      if (more == 'quote') break;
    }
    Json price = {};
    if (o['quote'] != null) {
      if (!mounted) return;
      final revision = await edit(context, 'reviseQuote', [
        Input(
          'offered_price_paise',
          'unitPrice',
          kind: 'money',
          min: 1,
          initial:
              ((o['quote']['snapshot']['offered_price_paise'] ??
                          o['spec']['fields']['unit_price_paise']) /
                      100)
                  .toString(),
        ),
      ]);
      if (revision == null) return;
      price = {...revision, 'replaces': o['quote']['id']};
    }
    await mutate(o, 'quotes', {'lines': lines, ...price});
  }

  Future<void> sample(Json o) async {
    if (!mounted) return;
    final f = await edit(context, 'sampleReview', [
      Input(
        'decision',
        'decision',
        choices: {'accepted': t('accept'), 'rejected': t('reject')},
      ),
      const Input('criteria', 'criteria'),
      const Input(
        'measurement',
        'sampleMetric',
        maxLength: 80,
        required: false,
      ),
      const Input('value', 'sampleValue', kind: 'consumption', required: false),
      const Input('photo', 'samplePhoto', kind: 'bool'),
    ]);
    if (f == null) return;
    final label = f.remove('measurement'), value = f.remove('value');
    if (label != null || value != null) {
      if (label == null || value == null) {
        throw const ApiIssue('invalidValue', 422);
      }
      f['observations'] = {label: value};
    }
    if (f.remove('photo') == true) {
      final pick = await FilePicker.pickFiles(
        withData: true,
        type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png'],
      );
      if (pick == null) return;
      final file = pick.files.single;
      if (file.bytes == null) throw const ApiIssue('invalid_media', 422);
      f['media_id'] = (await api.upload(
        file.bytes!,
        file.extension?.toLowerCase() == 'png' ? 'image/png' : 'image/jpeg',
      ))['id'];
    }
    await mutate(o, 'samples', f);
  }

  Future<void> offer(Json o) async {
    final team = await api.read('/team');
    if (!mounted) return;
    if (!(team['items'] as List).any((m) => m['role'] == 'member')) {
      throw const ApiIssue('needMember', 422);
    }
    await form(o, 'assignments', 'allocate', [
      if (o['batches'].length > 1)
        Input('batch_id', 'batchName', choices: lotNames(o)),
      Input(
        'member_id',
        'member',
        choices: {
          for (final m in team['items'])
            if (m['role'] == 'member') m['id']: m['name'],
        },
      ),
      Input(
        'operation',
        'operation',
        choices: {
          for (final v
              in (o['spec']['fields']['production_steps'] ??
                  api.me?['steps'] ??
                  []))
            v: t(v),
        },
      ),
      const Input('quantity', 'quantity', kind: 'int', min: 1, max: 10000000),
      Input('due', 'due', kind: 'date', initial: o['spec']['fields']['due']),
      const Input('rate_paise', 'rate', kind: 'money'),
    ]);
  }

  Future<void> share(Json o, String subject, [String? id]) async {
    final r = await mutate(o, 'review-links', {
      'subject': subject,
      'change_id': id,
    });
    if (!mounted) return;
    final spec = o['spec']['fields'];
    final currentQuote = o['quote']?['snapshot'];
    final change = (o['changes'] as List)
        .where((ch) => ch['id'] == id)
        .firstOrNull;
    final unitPrice = money(
      currentQuote?['offered_price_paise'] ?? spec['unit_price_paise'],
    );
    final amended = change?['impact'];
    final message = [
      o['title'],
      "${orderQuantity(context, spec['quantity'], spec['unit'])} · ${spec['finish']} · $unitPrice / ${orderUnit(context, spec['unit'])} · ${displayCalendarDay(context, spec['due'])}",
      if (amended != null)
        "${amended['proposed_finish']} · ${money(amended['revised_value_paise'])} · ${displayCalendarDay(context, amended['revised_due'])}",
      t('reviewTerms'),
      r['url'],
    ].join('\n');
    await showDialog(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(t('buyerLink')),
        content: SingleChildScrollView(
          child: StackList([
            Text(t('shareHint')),
            SelectableText(message),
            OutlinedButton.icon(
              onPressed: () => launchUrl(
                Uri.https('wa.me', '/', {'text': message}),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(Icons.open_in_new),
              label: Text(t('openWhatsApp')),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(t('done'))),
          TextButton(
            onPressed: () async {
              await mutate(o, 'share-confirmation', {});
              if (d.mounted) Navigator.pop(d);
            },
            child: Text(t('sentManually')),
          ),
        ],
      ),
    );
  }

  Widget button(
    String k,
    IconData icon,
    Future<void> Function() fn, {
    Color color = KoottuColors.green,
  }) => ActionButton(k, icon, busy ? null : () => act(fn), color: color);
  Widget costsView(Json o) {
    final q = o['quote']?['snapshot'];
    final plan = o['plan']?['result'];
    final f = o['spec']['fields'];
    return StackList([
      if (q == null)
        button('calculateQuote', Icons.calculate_outlined, () => costs(o))
      else
        Panel(
          StackList([
            subheading(context, 'quote'),
            for (final e in (q['categories'] as Map).entries)
              figure(context, t(e.key), money(e.value)),
            const Divider(),
            figure(context, t('totalCost'), money(q['cost_paise'])),
            figure(context, t('orderValue'), money(q['revenue_paise'])),
            figure(context, t('expectedSurplus'), money(q['surplus_paise'])),
            figure(context, t('margin'), '${q['margin_percent']}%'),
          ], gap: 3),
        ),
      if (q != null &&
          o['quote']?['status'] != 'approved' &&
          ['quoted', 'paused'].contains(o['status']))
        button('reviseQuote', Icons.edit_note, () => costs(o)),
      if (plan != null)
        Panel(
          StackList([
            subheading(
              context,
              plan['status'] == 'confirmed' ? 'confirmed' : 'needsAttention',
            ),
            figure(
              context,
              t('cashAvailable'),
              money(plan['available_cash_paise']),
            ),
            figure(context, t('currentGap'), money(plan['current_gap_paise'])),
            figure(
              context,
              t('projectedGap'),
              money(plan['projected_gap_paise']),
            ),
            figure(
              context,
              t('capacity'),
              orderQuantity(context, plan['confirmed_capacity'], f['unit']),
            ),
            figure(
              context,
              t('unconfirmed'),
              orderQuantity(context, plan['unconfirmed_capacity'], f['unit']),
            ),
            for (final option in plan['options']) Text('• ${t(option)}'),
          ], gap: 3),
          color: plan['status'] == 'confirmed'
              ? KoottuColors.leaf
              : KoottuColors.honey,
        ),
      if (o['experience'] case final Json experience)
        ExperienceCapacity(experience),
      if (q != null &&
          !['closed', 'settlement_pending', 'delivered'].contains(o['status']))
        button(
          'checkPlan',
          Icons.fact_check_outlined,
          () => form(o, 'plans', 'checkPlan', [
            const Input(
              'opening_cash_paise',
              'openingCash',
              kind: 'money',
              required: false,
            ),
            Input(
              'promised_advance_paise',
              'offeredAdvance',
              kind: 'money',
              required: false,
              initial: f['advance_paise'] == null
                  ? ''
                  : (f['advance_paise'] / 100).toString(),
            ),
            const Input(
              'material_due_paise',
              'materialDue',
              kind: 'money',
              required: false,
            ),
            const Input(
              'material_ready',
              'materialReady',
              kind: 'bool',
              required: false,
            ),
            const Input(
              'equipment_ready',
              'equipmentReady',
              kind: 'bool',
              required: false,
            ),
            const Input(
              'deadline_checked',
              'deadlineChecked',
              kind: 'bool',
              required: false,
            ),
          ]),
        ),
      if (o['quote']?['status'] == 'awaiting_approval')
        button('buyerLink', Icons.link, () => share(o, 'quote')),
    ]);
  }

  Map<String, String> lotNames(Json o) => {
    for (final b in o['batches'])
      b['id']:
          '${b['counts']['name'] ?? b['id'].toString().substring(0, 8)} · ${orderQuantity(context, b['quantity'], o['spec']['fields']['unit'])}',
  };
  Widget production(Json o) {
    final held = hasOpenChange(o);
    final allocatable =
        !held &&
        const [
          'proposed',
          'quoted',
          'agreed',
          'in_production',
        ].contains(o['status']);
    final canSample = !const [
      'delivered',
      'settlement_pending',
      'closed',
    ].contains(o['status']);
    return StackList([
      if (held) Notice(t('change_requires_work_review')),
      for (final p in o['progress'])
        if (p['revision'] == o['revision'] &&
            o['status'] == 'in_production' &&
            p['delta'] > p['accepted'] + p['rejected'])
          inspection(o, p),
      subheading(context, 'allocate'),
      if (allocatable)
        button('proposeWork', Icons.group_add_outlined, () => offer(o)),
      if (allocatable)
        button(
          'splitBatch',
          Icons.call_split,
          () => form(o, 'split-batch', 'splitBatch', [
            Input('batch_id', 'batchName', choices: lotNames(o)),
            const Input('name', 'newBatchName'),
            const Input(
              'quantity',
              'quantity',
              kind: 'int',
              min: 1,
              max: 10000000,
            ),
            const Input('remaining_name', 'remainingBatchName'),
          ]),
        ),
      for (final a in o['assignments'])
        Panel(
          StackList([
            if (o['member_names']?[a['member_id']] != null)
              Text(o['member_names'][a['member_id']]),
            Text(
              '${t(a['operation'])} · ${orderQuantity(context, a['quantity'], o['spec']['fields']['unit'])}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              '${t(a['status'])} · ${displayCalendarDay(context, a['due'])} · ${money(a['rate_paise'])}',
            ),
          ], gap: 2),
        ),
      if (canSample && o['sample_issue'] == 'buyer_rejected_sample')
        Notice("${t('sampleReview')} · ${t('buyer')} · ${t('declined')}"),
      if (canSample)
        button('sampleReview', Icons.fact_check_outlined, () => sample(o)),
      if (canSample &&
          (o['samples'] as List).any(
            (sample) => sample['revision'] == o['revision'],
          ))
        button('shareSample', Icons.link, () => share(o, 'sample')),
      for (final r in o['samples'])
        figure(context, t('sampleReview'), t(r['decision'])),
      if (o['status'] == 'agreed' && !held)
        ActionButton(
          'release',
          Icons.play_circle_outline,
          o['plan']?['result']?['status'] == 'confirmed' &&
                  o['sample_issue'] == null &&
                  !busy
              ? () => act(() async {
                  if (await confirmDialog(
                    context,
                    'release',
                    t('releaseHint'),
                  )) {
                    await mutate(o, 'release', {});
                  }
                })
              : null,
        ),
      for (final batch in o['batches'])
        Panel(
          StackList([
            subheading(context, 'production'),
            Text(lotNames(o)[batch['id']]!),
            if (batch['counts']['terms'] != null)
              Text(batch['counts']['terms']['finish']),
            for (final step
                in (o['spec']['fields']['production_steps'] ??
                    api.me?['steps'] ??
                    []))
              figure(
                context,
                t(step),
                '${batch['counts']?['accepted']?[step] ?? 0} / ${batch['quantity']}',
              ),
          ], gap: 3),
        ),
    ]);
  }

  Widget inspection(Json o, Json report) {
    final remaining =
        (report['delta'] - report['accepted'] - report['rejected']) as int;
    final assignment = (o['assignments'] as List)
        .where((a) => a['id'] == report['assignment_id'])
        .firstOrNull;
    final summary = [
      o['member_names']?[report['actor_id']] ?? report['actor_id'],
      if (assignment != null) t(assignment['operation']),
      lotNames(o)[report['batch_id']],
      '${t('inspect')} · ${orderQuantity(context, remaining, o['spec']['fields']['unit'])}',
    ].whereType<String>().join('\n');
    return Panel(
      StackList([
        Text(summary),
        button('inspect', Icons.checklist, () async {
          final generation = api.generation;
          final f = await edit(
            context,
            'inspect',
            [
              Input('accepted', 'acceptedQty', kind: 'int', max: remaining),
              Input(
                'rejected',
                'rejectedQty',
                kind: 'int',
                max: remaining,
                check: (fields) {
                  final accepted = parseWhole(fields['accepted']!);
                  final rejected = parseWhole(fields['rejected']!);
                  if (accepted == null || rejected == null) return null;
                  final total = accepted + rejected;
                  return total == 0 || total > remaining
                      ? 'inspection_exceeds_report'
                      : null;
                },
              ),
              const Input('criteria', 'criteria'),
            ],
            detail: summary,
            submit: 'confirm',
          );
          if (!mounted || generation != api.generation || f == null) return;
          await mutate(o, '/batches/${report['batch_id']}/inspect', {
            ...f,
            'progress_id': report['id'],
          });
        }),
      ]),
    );
  }

  Widget finances(Json o) => StackList([
    for (final p in o['payments'])
      Panel(
        StackList([
          if (p['member_id'] != null)
            Text(o['member_names']?[p['member_id']] ?? p['member_id']),
          figure(
            context,
            [
              if (p['method'] != null) t(p['method']),
              t(p['direction']),
              t(p['status']),
            ].join(' · '),
            money(p['amount_paise'], api.language),
          ),
          if (p['paid_on'] != null)
            figure(
              context,
              t('paymentDate'),
              displayCalendarDay(context, p['paid_on']),
            ),
          if (p['evidence'] != null)
            figure(context, t('evidence'), p['evidence']),
          if (canReviewPayment(p))
            button(
              'reviewEvidence',
              Icons.fact_check_outlined,
              () => reviewPayment(context, api, p),
            ),
        ]),
      ),
    button('recordPayment', Icons.receipt_long_outlined, () async {
      final generation = api.generation;
      final team = await api.read('/team');
      if (!mounted || api.generation != generation) return;
      final members = <String, String>{
        for (final m in team['items'])
          if (m['role'] == 'member') m['id']: m['name'],
      };
      final direction = await edit(context, 'recordPayment', [
        Input(
          'direction',
          'direction',
          choices: {
            'buyer_receipt': t('buyer_receipt'),
            if (members.isNotEmpty) 'member_payment': t('member_payment'),
          },
        ),
      ]);
      if (direction == null || !mounted || api.generation != generation) return;
      final outgoing = direction['direction'] == 'member_payment';
      final f = await edit(context, direction['direction'], [
        if (outgoing) Input('member_id', 'memberIfPaid', choices: members),
        Input(
          'method',
          'paymentMethod',
          choices: {
            for (final k in [
              'cash',
              'bank',
              'upi',
              if (api.demo || outgoing) 'other',
            ])
              k: t(k),
          },
        ),
        const Input('amount_paise', 'amount', kind: 'money', min: 1),
        Input(
          'status',
          'status',
          choices: {
            for (final k in [
              'proposed',
              'approved',
              'initiated',
              if (api.demo) 'confirmed',
              'failed',
              'unknown',
            ])
              k: t(k),
          },
        ),
        const Input('paid_on', 'paymentDate', kind: 'date', required: false),
        Input(
          'evidence',
          'paymentReference',
          required: false,
          maxLength: 400,
          check: (fields) =>
              fields['evidence']!.isEmpty &&
                  (outgoing && !api.demo ||
                      fields['paid_on']!.isNotEmpty ||
                      fields['status'] == 'confirmed')
              ? 'payment_reference_required'
              : null,
        ),
      ]);
      if (f == null || !mounted || generation != api.generation) return;
      f.addAll(direction);
      final needsReview = f['status'] == 'confirmed' || f['paid_on'] != null;
      final reviewed = needsReview
          ? await confirmDialog(
              context,
              'reviewEvidence',
              [
                if (api.demo) t('fySandbox'),
                for (final m in team['items'])
                  if (m['id'] == f['member_id']) m['name'],
                money(f['amount_paise'], api.language),
                if (f['paid_on'] != null) f['paid_on'],
                if (f['evidence'] != null) f['evidence'],
                t('reviewEvidenceHint'),
              ].join('\n'),
            )
          : false;
      if (!mounted ||
          generation != api.generation ||
          needsReview && !reviewed) {
        return;
      }
      await mutate(o, 'payments', {...f, 'reviewed': reviewed});
    }),
    if ((o['status'] == 'delivered' ||
            o['status'] == 'paused' &&
                (o['approvals'] as List).any(
                  (a) =>
                      a['subject'] == 'delivery' &&
                      a['version'] == o['revision'] &&
                      a['decision'] == 'decline',
                )) &&
        !(o['approvals'] as List).any(
          (a) =>
              a['subject'] == 'delivery' &&
              a['version'] == o['revision'] &&
              a['decision'] == 'approve',
        ))
      button('shareDelivery', Icons.link, () async {
        if (o['status'] == 'delivered') return share(o, 'delivery');
        final generation = api.generation;
        final review = await edit(context, 'shareDelivery', [
          const Input('reason', 'reason'),
          const Input('safety_reviewed', 'reviewSafeWork', kind: 'bool'),
        ]);
        if (review == null || !mounted || generation != api.generation) return;
        final reopened = await mutate(o, 'resubmit-delivery', review);
        if (!mounted || generation != api.generation) return;
        await share({...o, 'version': reopened['version']}, 'delivery');
      }),
    if (['delivered', 'settlement_pending'].contains(o['status']) &&
        o['approvals'].any(
          (a) =>
              a['subject'] == 'delivery' &&
              a['version'] == o['revision'] &&
              a['decision'] == 'approve',
        ))
      button(
        o['status'] == 'settlement_pending' ? 'reviseSettlement' : 'settlement',
        Icons.calculate_outlined,
        () async {
          final fields = await edit(context, 'settlement', [
            const Input(
              'actual_cost_paise',
              'actualCosts',
              kind: 'money',
              required: false,
            ),
          ]);
          if (fields == null || !mounted) return;
          final amount = fields['actual_cost_paise'];
          if (amount != null &&
              !await confirmDialog(
                context,
                'settlement',
                '${t("actualCosts")} · ${money(amount)}',
              )) {
            return;
          }
          await mutate(o, 'settlements', {
            'actual_cost_paise': ?amount,
            'reviewed_costs': amount != null,
          });
        },
      ),
    for (final st in o['settlements'])
      Panel(
        StackList([
          figure(context, t('settlement'), t(st['status'])),
          for (final a in (st['snapshot']['members'] ?? {}).entries)
            figure(context, o['member_names']?[a.key] ?? a.key, money(a.value)),
          if (st['status'] == 'proposed')
            button('approveSettlement', Icons.check, () async {
              if (await confirmDialog(
                context,
                'approveSettlement',
                t('recordOnly'),
              )) {
                await mutate(o, '/settlements/${st['id']}/approve', {});
              }
            }),
        ]),
      ),
    for (final ca in o['corrections'])
      if (ca['status'] == 'pending')
        Panel(
          StackList([
            Text(o['member_names']?[ca['member_id']] ?? ca['member_id']),
            Text(ca['reason']),
            button('resolve', Icons.edit_note, () async {
              final f = await edit(context, 'resolve', [
                const Input(
                  'adjustment_paise',
                  'adjustmentPaise',
                  kind: 'int',
                  min: -1000000000000,
                  max: 1000000000000,
                ),
                const Input('reason', 'reason'),
              ]);
              if (f != null) {
                await api.request(
                  'POST',
                  '/corrections/${ca['id']}/resolve',
                  body: f,
                );
              }
            }),
          ]),
        ),
    Notice(t('recordOnly')),
  ]);
  String revisionRange(Json receipt) => t('revisionRange')
      .replaceFirst('{from}', receipt['from_revision'].toString())
      .replaceFirst('{to}', receipt['to_revision'].toString());

  bool reviewedChange(Json o, Json change) => (o['approvals'] as List).any(
    (row) =>
        row['subject'] == 'change' &&
        row['subject_id'] == change['id'] &&
        row['version'] == change['proposal_version'] &&
        row['actor_id'] == api.person,
  );

  Widget changes(Json o) => StackList([
    for (final ch in (o['changes'] as List).reversed)
      Panel(
        StackList([
          subheading(context, 'changeRipple'),
          Text(ch['request']),
          Text(t(ch['status'])),
          if (ch['impact']['additional_paise'] != null) ...[
            figure(
              context,
              t('material'),
              money(ch['impact']['material_paise']),
            ),
            figure(context, t('labour'), money(ch['impact']['labour_paise'])),
            figure(context, t('extraMinutes'), ch['impact']['extra_minutes']),
            figure(
              context,
              t('extraCost'),
              money(ch['impact']['additional_paise']),
            ),
            figure(
              context,
              t('revisedValue'),
              money(ch['impact']['revised_value_paise']),
            ),
            figure(
              context,
              t('due'),
              displayCalendarDay(context, ch['impact']['revised_due']),
            ),
            for (final option in ch['impact']['options'] ?? []) Text(t(option)),
            if (ch['impact']['cash_gap_paise'] != null)
              figure(
                context,
                t('currentGap'),
                money(ch['impact']['cash_gap_paise']),
              ),
            if (ch['impact']['capacity_gap_minutes'] != null)
              figure(
                context,
                t('missingMinutes'),
                ch['impact']['capacity_gap_minutes'],
              ),
            for (final lot in ch['impact']['batches'] ?? [])
              if (lot['affected'])
                figure(context, lot['name'], lot['remaining']),
            for (final a in o['approvals'])
              if (a['subject_id'] == ch['id'] &&
                  a['version'] == ch['proposal_version'])
                figure(
                  context,
                  o['member_names']?[a['actor_id']] ??
                      t(
                        (ch['required'] as List? ?? []).contains(a['actor_id'])
                            ? 'leader'
                            : 'buyer',
                      ),
                  t(a['decision'] == 'approve' ? 'approved' : 'declined'),
                ),
          ],
          if (ch['status'] == 'declined_pending_review')
            button(
              'retainTerms',
              Icons.fact_check_outlined,
              () =>
                  form(o, '/changes/${ch['id']}/retain-terms', 'retainTerms', [
                    const Input('reason', 'reason'),
                    const Input(
                      'safety_reviewed',
                      'reviewSafeWork',
                      kind: 'bool',
                    ),
                  ]),
            ),
          if ([
            'investigating',
            'awaiting_approval',
            'declined_pending_review',
          ].contains(ch['status']))
            button(
              'analyze',
              Icons.calculate_outlined,
              () => form(o, '/changes/${ch['id']}/analyze', 'analyze', [
                if (o['batches'].length > 1)
                  Input(
                    'batch_ids',
                    'changeScope',
                    kind: 'multi',
                    choices: lotNames(o),
                  ),
                const Input('proposed_finish', 'newFinish'),
                const Input('proposed_material', 'material', required: false),
                const Input(
                  'proposed_dimensions',
                  'dimensions',
                  required: false,
                ),
                const Input('proposed_criteria', 'criteria', required: false),
                const Input('proposed_payment_terms', 'terms', required: false),
                Input(
                  'available_extra_minutes',
                  'availableMinutes',
                  kind: 'int',
                  required: !api.demo,
                ),
                Input(
                  'cash_available_paise',
                  'cashForChange',
                  kind: 'money',
                  required: !api.demo,
                ),
                const Input(
                  'affected_quantity',
                  'affectedQty',
                  kind: 'int',
                  min: 1,
                  max: 10000000,
                ),
                const Input(
                  'material_per_unit_paise',
                  'extraMaterial',
                  kind: 'money',
                ),
                const Input(
                  'labour_per_unit_paise',
                  'extraLabour',
                  kind: 'money',
                ),
                const Input(
                  'minutes_per_unit',
                  'minutesPerUnit',
                  kind: 'int',
                  max: 10000000,
                ),
                const Input('revised_due', 'revisedDue', kind: 'date'),
                Input(
                  'handling',
                  'handling',
                  choices: {
                    for (final k in ['alter', 'reuse', 'remake']) k: t(k),
                  },
                ),
                const Input('counts_confirmed', 'countsChecked', kind: 'bool'),
                const Input('rates_confirmed', 'ratesChecked', kind: 'bool'),
              ]),
            ),
          if (ch['status'] == 'awaiting_approval') ...[
            if (reviewedChange(o, ch))
              Notice(t('flowChangeWaiting'))
            else if ((ch['required'] as List?)?.contains(api.person) ?? true)
              button('approveGroup', Icons.check, () async {
                final generation = api.generation;
                if (await confirmDialog(
                      context,
                      'approveGroup',
                      ch['request'],
                    ) &&
                    mounted &&
                    api.generation == generation) {
                  await api.request(
                    'POST',
                    '/changes/${ch['id']}/approve',
                    body: {
                      'revision': ch['proposal_version'],
                      'decision': 'approve',
                    },
                  );
                }
              }),
            button(
              'buyerLink',
              Icons.link,
              () => share(o, 'change', ch['id']),
              color: KoottuColors.voice,
            ),
          ],
          if (ch['status'] == 'approved')
            button('applyChange', Icons.fact_check_outlined, () async {
              if (await confirmDialog(context, 'applyChange', ch['request'])) {
                await mutate(o, '/changes/${ch['id']}/apply', {});
              }
            }),
          if (ch['receipt'] != null) ...[
            SelectableText(
              '${t("receipt")} · ${revisionRange(ch['receipt'])}\n'
              '${ch['receipt']['applied_at']}\n'
              '${money(ch['receipt']['impact']['revised_value_paise'])}',
            ),
            button('shareReceipt', Icons.share_outlined, () async {
              final receipt = await api.request(
                'GET',
                '/changes/${ch['id']}/receipt.txt',
              );
              final link = await mutate(o, 'review-links', {
                'subject': 'status',
              });
              final message = "${receipt['text']}\n${link['url']}";
              if (!mounted) return;
              if (await confirmDialog(context, 'shareReceipt', message)) {
                final opened = await launchUrl(
                  Uri.https('wa.me', '/', {'text': message}),
                  mode: LaunchMode.externalApplication,
                );
                if (!opened) {
                  throw const ApiIssue('request_failed', 503);
                }
              }
            }),
            button('saveReceipt', Icons.file_download_outlined, () async {
              final title = t('saveReceipt');
              final receipt = await api.request(
                'GET',
                '/changes/${ch['id']}/receipt.txt',
              );
              await FilePicker.saveFile(
                dialogTitle: title,
                fileName: 'Koottu-change-v${ch['receipt']['to_revision']}.txt',
                type: FileType.custom,
                allowedExtensions: ['txt'],
                bytes: Uint8List.fromList(
                  utf8.encode(receipt['text'] as String),
                ),
              );
            }),
          ],
        ]),
        color: KoottuColors.honey,
      ),
    if (const ['agreed', 'in_production'].contains(o['status']) &&
        !hasOpenChange(o))
      button(
        'requestChange',
        Icons.edit_note,
        () => form(o, 'changes', 'requestChange', [
          const Input('request', 'requestedChange', kind: 'long'),
        ]),
      ),
  ]);
  bool hasOpenChange(Json order) => OrderFlow.hasOpenChange(order);

  Future<void> startDraft(Json o) async {
    final generation = api.generation;
    final id = widget.id;
    final current = await api.draft('order');
    if (!mounted || api.generation != generation || widget.id != id) return;
    // Do not replace an unfinished or queued draft belonging to another order.
    if (current.isEmpty) {
      await api.saveDraft('order', {
        'title': o['title'],
        'source': o['source'],
        'order': id,
        'version': o['version'],
      });
    } else if (current['order'] != id) {
      throw const ApiIssue('flowSavedDraft', 409);
    }
    if (mounted && api.generation == generation && widget.id == id) {
      context.push('/orders/new');
    }
  }

  void proceed(Json o, OrderDestination destination) {
    if (busy) return;
    switch (destination) {
      case OrderDestination.draft:
        act(() => startDraft(o));
      case OrderDestination.repeat:
        context.push(
          Uri(
            path: '/orders/new',
            queryParameters: {'repeat': widget.id},
          ).toString(),
        );
      default:
        context.push('$path/${destination.name}');
    }
  }

  Widget tools(Json o, OrderFlow? flow) {
    final c = context;
    final hasSpec = o['spec']?['fields'] != null;
    return StackList([
      if (hasSpec) ...[
        for (final item in [
          ('feasibility', 'costFeasibility', Icons.calculate_outlined),
          ('plan', 'allocate', Icons.groups_outlined),
          ('production', 'track', Icons.fact_check_outlined),
          ('changes', 'changeRipple', Icons.change_circle_outlined),
          ('accounts', 'payments', Icons.account_balance_wallet_outlined),
        ])
          linkCard(
            c,
            t(item.$2),
            '',
            item.$3,
            () => c.push('$path/${item.$1}'),
          ),
        if (flow?.destination != OrderDestination.repeat)
          OutlinedButton.icon(
            onPressed: busy ? null : () => proceed(o, OrderDestination.repeat),
            icon: const Icon(Icons.copy_rounded),
            label: Text(t('flowRepeat'), textAlign: TextAlign.center),
          ),
        OutlinedButton.icon(
          onPressed: busy ? null : () => act(() => share(o, 'status')),
          icon: const Icon(Icons.link),
          label: Text(t('shareStatus'), textAlign: TextAlign.center),
        ),
      ],
      for (final link in o['review_links'] ?? [])
        if (link['revoked'] != true)
          TextButton(
            onPressed: busy
                ? null
                : () => act(() async {
                    final generation = api.generation;
                    if (await confirmDialog(c, 'revoke', t(link['subject'])) &&
                        mounted &&
                        api.generation == generation) {
                      await api.request(
                        'POST',
                        '/review-links/${link['id']}/revoke',
                        body: {},
                      );
                    }
                  }),
            child: Text(
              '${t("revoke")} · ${t(link["subject"])} · v${link["revision"]}',
            ),
          ),
      OutlinedButton.icon(
        onPressed: busy
            ? null
            : () => act(() => assistantTool(c, api, widget.id)),
        icon: const Icon(Icons.mic_none),
        label: Text(t('askAgent'), textAlign: TextAlign.center),
      ),
    ]);
  }

  Widget summary(Json order, Json fields, OrderFlow? flow) {
    final c = context;
    final quantity = orderQuantity(c, fields['quantity'], fields['unit']);
    final due = displayCalendarDay(c, fields['due']);
    final price = money(
      order['quote']?['snapshot']?['offered_price_paise'] ??
          fields['unit_price_paise'],
      api.language,
    );
    final spoken = [
      order['title'],
      quantity,
      '${t('unitPrice')} $price',
      '${t('due')} $due',
      if (flow != null) '${t('flowNext')} ${t(flow.label)}',
    ].join('. ');
    return Panel(
      StackList([
        Row(
          children: [
            if (fields['unit'] == 'bag')
              Image.asset(
                'assets/bag_v2.png',
                width: 62,
                height: 77,
                excludeFromSemantics: true,
              )
            else
              const Icon(
                Icons.inventory_2_outlined,
                size: 38,
                color: KoottuColors.green,
              ),
            const SizedBox(width: 12),
            Expanded(
              child: StackList([
                Text(
                  fields['product'],
                  style: Theme.of(c).textTheme.titleMedium,
                ),
                Text(quantity),
                if (fields['finish'] != null) Text(fields['finish']),
              ], gap: 3),
            ),
          ],
        ),
        const Divider(height: 1),
        figure(c, t('unitPrice'), price),
        figure(c, t('due'), due),
        ReadAloud(
          spoken,
          key: ValueKey((widget.id, order['version'], api.language)),
        ),
      ], gap: 5),
    );
  }

  @override
  Widget build(BuildContext c) {
    final simple = ref.watch(sessionProvider.select((s) => s.simpleMode));
    return PageFrame(
      'orderDetail',
      Load(path, (o) {
        final section = widget.section;
        final fields = o['spec']?['fields'];
        final flow = OrderFlow.forOrder(o);
        return StackList([
          Text(o['title'], style: Theme.of(c).textTheme.headlineMedium),
          Text(
            [
              t(o['status']),
              if (o['revision'] != null) '${t("specVersion")} ${o['revision']}',
            ].join(' · '),
          ),
          ...feedback,
          if (flow != null &&
              (section == 'overview' || section == 'accounts' && flow.complete))
            OrderMilestones(
              key: ValueKey((widget.id, flow.stage, flow.complete)),
              flow: flow,
              simple: simple,
              onNext: busy ? null : () => proceed(o, flow.destination),
            ),
          if (section == 'overview') ...[
            if (fields != null) summary(o, fields, flow),
            if (simple)
              ExpansionTile(
                title: Text(t('flowOther')),
                children: [tools(o, flow)],
              )
            else
              tools(o, flow),
            if ((o['timeline'] as List? ?? []).isNotEmpty) ...[
              subheading(c, 'timeline'),
              for (final event in o['timeline'].reversed) ...[
                figure(
                  c,
                  t(event['kind']),
                  displayCalendarDay(
                    c,
                    event['created_at']?.toString().split('T').first,
                  ),
                ),
                if (event['kind'] == 'buyer_message' &&
                    event['payload']?['text'] is String)
                  SelectableText(event['payload']['text']),
              ],
            ],
          ] else ...[
            if (section == 'feasibility')
              costsView(o)
            else if (section == 'accounts')
              finances(o)
            else if (section == 'changes')
              changes(o)
            else
              production(o),
          ],
        ]);
      }, epoch: epoch),
    );
  }
}

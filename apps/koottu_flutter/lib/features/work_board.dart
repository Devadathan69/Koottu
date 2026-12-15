import 'package:flutter/material.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/ui.dart';
import '../shared/product_art.dart';
import 'task_offer.dart';

List<List<String>> taskPhases(Json fields, List<dynamic> fallback) {
  final phases = fields['work_phases'] as List?;
  if (phases != null && phases.isNotEmpty) {
    return [for (final phase in phases) List<String>.from(phase)];
  }
  return [
    for (final op in fields['production_steps'] ?? fallback) [op as String],
  ];
}

List<Json> _rows(Object? data) => (data as List? ?? []).cast<Json>();

bool offerForBatch(Json offer, Json order, Json batch) =>
    offer['revision'] == order['revision'] &&
    (offer['batch_id'] == null || offer['batch_id'] == batch['id']);

bool canDivideBatch(Json order, Json batch) {
  if (batch['quantity'] < 2) return false;
  if (_rows(order['assignments']).any((a) => offerForBatch(a, order, batch))) {
    return false;
  }
  return [
    'reported',
    'accepted',
    'carried',
  ].every((key) => (batch['counts']?[key] as Map?)?.isNotEmpty != true);
}

String workBatchName(BuildContext c, Json batch, int index) {
  final String name = batch['counts']?['name'] ?? '';
  return tr(
    c,
    name.trim().isEmpty ? 'offerBatch' : 'boardName',
  ).replaceFirst('{n}', '${index + 1}').replaceFirst('{name}', name);
}

/// Each task in a batch covers the same quantity. Adding quantities across
/// tasks or counting offers as finished would overstate actual output.
class TaskProgress {
  final int total, approved, pending, remaining;
  final List<Json> offers;
  const TaskProgress(
    this.total,
    this.approved,
    this.pending,
    this.remaining,
    this.offers,
  );

  factory TaskProgress.forTask(Json order, Json batch, String task) {
    final offers = _rows(order['assignments'])
        .where(
          (a) =>
              offerForBatch(a, order, batch) &&
              a['operation'] == task &&
              const {'accepted', 'proposed'}.contains(a['status']),
        )
        .toList();
    final total = batch['quantity'] as int;
    int units(String key) => batch['counts']?[key]?[task] as int? ?? 0;
    final accepted = units('accepted');
    return TaskProgress(
      total,
      accepted,
      (units('reported') - units('rejected') - accepted)
          .clamp(0, total)
          .toInt(),
      remainingForTask(order, batch, task),
      offers,
    );
  }
  bool get complete => total > 0 && approved >= total;
}

class WorkBoard extends StatelessWidget {
  final Json order;
  final List<List<String>> phases;
  final VoidCallback? edit, suggest, split, openPolicy;
  final void Function(String task, String batch)? assign;
  final bool busy;

  const WorkBoard(
    this.order,
    this.phases, {
    super.key,
    this.edit,
    this.suggest,
    this.split,
    this.openPolicy,
    this.assign,
    this.busy = false,
  });

  @override
  Widget build(BuildContext c) {
    final f = order['spec']['fields'] as Json;
    final batches = _rows(order['batches']);
    final template = f['work_phases'] == null;
    final history = _rows(order['assignments'])
        .where(
          (item) =>
              item['revision'] != order['revision'] ||
              !const {'accepted', 'proposed'}.contains(item['status']),
        )
        .toList();
    final counts = [
      for (final task in phases.expand((p) => p))
        for (final batch in batches) TaskProgress.forTask(order, batch, task),
    ];
    final waiting = counts
        .expand((r) => r.offers)
        .where((a) => a['status'] == 'proposed')
        .length;
    final size = counts.length;
    final showChoice =
        template &&
        edit != null &&
        history.isEmpty &&
        counts.every(
          (row) => row.offers.isEmpty && row.approved == 0 && row.pending == 0,
        );
    final complete = counts.where((r) => r.complete).length;
    String t(String k) => tr(c, k);
    return StackList([
      Panel(
        StackList([
          Row(
            children: [
              ProductArt(
                product: f['product'],
                title: order['title'],
                unit: f['unit'],
                size: 62,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: StackList([
                  Text(
                    f['product'] ?? order['title'],
                    style: Theme.of(c).textTheme.titleMedium,
                  ),
                  Text(orderQuantity(c, f['quantity'], f['unit'])),
                  Text(
                    '${t('due')} · ${displayCalendarDay(c, f['due'])}',
                    style: const TextStyle(color: KoottuColors.muted),
                  ),
                ], gap: 2),
              ),
            ],
          ),
          if (size > 0 && !showChoice) ...[
            const Divider(height: 1),
            Text(
              t('boardProgress')
                  .replaceFirst('{done}', '$complete')
                  .replaceFirst('{total}', '$size'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            ExcludeSemantics(
              child: LinearProgressIndicator(
                value: complete / size,
                minHeight: 7,
                borderRadius: BorderRadius.circular(8),
                color: KoottuColors.green,
                backgroundColor: KoottuColors.line,
              ),
            ),
            if (waiting > 0)
              Text(
                t('boardApprovals').replaceFirst('{n}', '$waiting'),
                style: const TextStyle(color: KoottuColors.amber),
              ),
          ],
          if (edit != null) ...[
            Text(t(template ? 'boardNotSet' : 'boardSaved')),
            if (template)
              ActionButton(
                'flowEditSuggest',
                Icons.auto_awesome_outlined,
                busy ? null : suggest,
              ),
            OutlinedButton.icon(
              onPressed: busy ? null : edit,
              icon: const Icon(Icons.edit_outlined),
              label: Text(t('boardEdit')),
            ),
            if (!template)
              TextButton.icon(
                onPressed: busy ? null : suggest,
                icon: const Icon(Icons.auto_awesome_outlined),
                label: Text(t('flowEditSuggest')),
              ),
          ],
        ], gap: 10),
      ),
      if (openPolicy != null)
        Panel(
          StackList([
            Text(t('boardSetPay')),
            ActionButton(
              'policy',
              Icons.payments_outlined,
              busy ? null : openPolicy,
            ),
          ]),
          color: KoottuColors.honey,
        ),
      _GroupSteps(
        key: ValueKey((order['id'], order['revision'], showChoice)),
        optional: showChoice,
        count: phases.expand((p) => p).length,
        children: [
          if (batches.length > 1) Text(t('boardGroupHint')),
          for (final (index, batch) in batches.indexed) ...[
            if (batches.length > 1 || batch['counts']?['name'] != null)
              Text(
                '${workBatchName(c, batch, index)} · ${orderQuantity(c, batch['quantity'], f['unit'])}',
                style: Theme.of(c).textTheme.titleLarge,
              ),
            if (batch['counts']?['terms']?['finish'] != null)
              Text(batch['counts']['terms']['finish']),
            for (final (position, phase) in phases.indexed)
              _phase(c, batch, position, phase, f),
          ],
        ],
      ),
      if (split != null)
        Panel(
          StackList([
            Text(t('boardSplitHint'), style: Theme.of(c).textTheme.bodyMedium),
            OutlinedButton.icon(
              onPressed: busy ? null : split,
              icon: const Icon(Icons.call_split),
              label: Text(t('boardSplit')),
            ),
          ], gap: 8),
          color: KoottuColors.cream,
        ),
      if (history.isNotEmpty)
        ExpansionTile(
          title: Text(t('boardHistory')),
          children: [
            for (final a in history)
              Panel(
                StackList([
                  Text(
                    taskLabel(c, a['operation']),
                    style: Theme.of(c).textTheme.titleMedium,
                  ),
                  _offer(c, a, f),
                ]),
              ),
          ],
        ),
    ]);
  }

  Widget _phase(
    BuildContext c,
    Json batch,
    int position,
    List<String> tasks,
    Json fields,
  ) {
    final parallel = tasks.length > 1;
    return Panel(
      StackList([
        Row(
          children: [
            Icon(
              parallel ? Icons.call_split_rounded : Icons.task_alt_rounded,
              size: 19,
              color: parallel ? KoottuColors.plum : KoottuColors.green,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                [
                  tr(c, 'boardStep').replaceFirst('{n}', '${position + 1}'),
                  if (parallel) tr(c, 'flowEditParallel'),
                ].join(' · '),
                style: TextStyle(
                  color: parallel ? KoottuColors.plum : KoottuColors.green,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        if (parallel)
          Text(tr(c, 'boardParallel'), style: Theme.of(c).textTheme.bodySmall),
        if (position > 0 && phases[position - 1].length > 1)
          Text(
            tr(c, 'boardAfter').replaceFirst(
              '{tasks}',
              phases[position - 1].map((v) => taskLabel(c, v)).join(' + '),
            ),
            style: Theme.of(c).textTheme.bodySmall,
          ),
        for (final task in tasks) ...[
          if (task != tasks.first) const Divider(),
          Semantics(container: true, child: _task(c, batch, task, fields)),
        ],
      ], gap: 8),
    );
  }

  Widget _task(BuildContext c, Json batch, String task, Json fields) {
    final row = TaskProgress.forTask(order, batch, task);
    final name = taskLabel(c, task);
    final unit = fields['unit'];
    final tint = row.complete ? KoottuColors.green : KoottuColors.blue;
    String t(String k) => tr(c, k);
    final progress = t('boardOne')
        .replaceFirst('{done}', '${row.approved}')
        .replaceFirst('{total}', '${row.total}');
    return StackList([
      Text(name, style: Theme.of(c).textTheme.titleLarge),
      if (task == fields['bottleneck'] && edit != null)
        Text(
          t('boardLimit'),
          style: const TextStyle(color: KoottuColors.muted, fontSize: 13),
        ),
      if (row.approved > 0 ||
          row.pending > 0 ||
          order['status'] == 'in_production') ...[
        ExcludeSemantics(
          child: LinearProgressIndicator(
            value: row.total == 0
                ? 0
                : (row.approved / row.total).clamp(0.0, 1.0).toDouble(),
            minHeight: 6,
            borderRadius: BorderRadius.circular(6),
            color: tint,
            backgroundColor: KoottuColors.line,
          ),
        ),
        Text(progress, style: TextStyle(color: tint)),
        if (row.pending > 0)
          Text(
            t('workAwaiting').replaceFirst('{n}', '${row.pending}'),
            style: const TextStyle(color: KoottuColors.amber),
          ),
      ],
      for (final offer in row.offers) _offer(c, offer, fields),
      if (row.remaining > 0 && !row.complete && assign != null) ...[
        Text(
          row.offers.isEmpty && row.remaining == row.total
              ? '${t('boardUnassigned')} · ${orderQuantity(c, row.remaining, unit)}'
              : t('offerRemaining').replaceFirst(
                  '{quantity}',
                  orderQuantity(c, row.remaining, unit),
                ),
          style: const TextStyle(color: KoottuColors.muted),
        ),
        OutlinedButton.icon(
          onPressed: busy ? null : () => assign!(task, batch['id']),
          icon: const Icon(Icons.person_add_alt_outlined, size: 20),
          label: Semantics(
            label: [
              '${t('boardAssign')} · $name',
              if (_rows(order['batches']).length > 1)
                workBatchName(c, batch, _rows(order['batches']).indexOf(batch)),
            ].join(' · '),
            excludeSemantics: true,
            child: Text(t('boardAssign')),
          ),
        ),
      ],
    ], gap: 8);
  }

  Widget _offer(BuildContext c, Json a, Json f) {
    final name = order['member_names']?[a['member_id']] ?? tr(c, 'member');
    final pending = a['status'] == 'proposed';
    final state = switch (a['status']) {
      'proposed' => 'boardWaiting',
      'accepted' => 'boardOfferDone',
      _ => a['status'] as String,
    };
    return Panel(
      StackList([
        Text(
          '$name · ${orderQuantity(c, a['quantity'], f['unit'])}',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        Text(
          tr(c, state),
          style: TextStyle(
            color: pending ? KoottuColors.amber : KoottuColors.green,
            fontWeight: FontWeight.w600,
          ),
        ),
        Text('${tr(c, 'due')} · ${displayCalendarDay(c, a['due'])}'),
        Text(taskPayLabel(c, a)),
      ], gap: 3),
      color: pending ? KoottuColors.honey : KoottuColors.sky,
      padding: const EdgeInsets.all(12),
    );
  }
}

/// A general group template may have no connection to a new product.
/// Make it an explicit choice until a member has received an offer.
class _GroupSteps extends StatefulWidget {
  final bool optional;
  final int count;
  final List<Widget> children;
  const _GroupSteps({
    super.key,
    required this.optional,
    required this.count,
    required this.children,
  });
  @override
  State<_GroupSteps> createState() => _GroupStepsState();
}

class _GroupStepsState extends State<_GroupSteps> {
  bool expanded = false;
  @override
  Widget build(BuildContext c) => StackList([
    if (widget.optional)
      Panel(
        StackList([
          Text(
            tr(c, 'boardDefaultCount').replaceFirst('{n}', '${widget.count}'),
            style: Theme.of(c).textTheme.bodyMedium,
          ),
          TextButton.icon(
            onPressed: () => setState(() => expanded = !expanded),
            icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
            label: Text(tr(c, expanded ? 'boardHide' : 'boardShow')),
          ),
        ], gap: 4),
      ),
    if (!widget.optional || expanded) ...widget.children,
  ]);
}

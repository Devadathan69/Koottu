import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/ui.dart';
import '../shared/product_art.dart';

/// This editor works on an isolated copy. Only a reviewed plan is submitted.
Future<bool> editOrderTasks(
  BuildContext context,
  Session session,
  Json order, {
  bool suggest = false,
}) async {
  final generation = session.generation, owner = session.person;
  final group = order['group_id'] ?? session.me?['group']?['id'];
  final version = order['version'];
  final id = order['id'];
  bool current() =>
      group != null &&
      session.token != null &&
      session.generation == generation &&
      session.person == owner &&
      session.role == 'leader' &&
      session.me?['group']?['id'] == group &&
      (session.selectedGroup == null || session.selectedGroup == group);

  if (!current() ||
      id is! String ||
      !RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(id) ||
      version is! int ||
      order['spec']?['fields'] is! Map ||
      order['work_plan_editable'] == false) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          tr(context, current() ? 'work_plan_locked' : 'session_changed'),
        ),
      ),
    );
    return false;
  }
  final fields = Json.from(order['spec']['fields']);
  final locked = <String>{
    for (final item
        in (order['assignments'] as List? ?? const []).whereType<Json>())
      if ((item['revision'] == null || item['revision'] == order['revision']) &&
          (item['status'] == null ||
              const {'proposed', 'accepted'}.contains(item['status'])) &&
          item['operation'] is String)
        item['operation'] as String,
  };
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (c) => ListenableBuilder(
      listenable: session,
      builder: (c, _) => current()
          ? _TaskEditor(
              api: session,
              id: id,
              version: version,
              fields: fields,
              locked: locked,
              initialSuggestion: suggest,
              current: current,
            )
          : AlertDialog(
              content: Text(tr(c, 'session_changed')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(tr(c, 'done')),
                ),
              ],
            ),
    ),
  );
  return saved == true && current();
}

typedef _Plan = ({
  List<List<String>> phases,
  String limit,
  String source,
  Map<String, String> notes,
});

List<List<String>> _copy(List<List<String>> phases) => [
  for (final group in phases) List<String>.of(group),
];

String _canonical(String raw) =>
    raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
bool _valid(String raw) =>
    raw.trim().isNotEmpty &&
    raw.runes.length <= 60 &&
    !RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]').hasMatch(raw);

/// Malformed suggestions should never overwrite the leader's current draft.
_Plan _proposal(Json data, Set<String> locked) {
  final raw = data['phases'];
  final source = data['source'];
  final limit = data['bottleneck'];
  if (raw is! List ||
      raw.isEmpty ||
      raw.length > 16 ||
      limit is! String ||
      !const {'ai', 'template'}.contains(source)) {
    throw const ApiIssue('flowEditUnavailable', 422);
  }
  final labels = <String>{};
  final phases = <List<String>>[];
  for (final phase in raw) {
    if (phase is! List || phase.isEmpty || phase.length > 16) {
      throw const ApiIssue('flowEditUnavailable', 422);
    }
    final tasks = <String>[];
    for (final task in phase) {
      if (task is! String ||
          !_valid(task) ||
          task != task.trim() ||
          !labels.add(_canonical(task)) ||
          labels.length > 16) {
        throw const ApiIssue('flowEditUnavailable', 422);
      }
      tasks.add(task);
    }
    phases.add(tasks);
  }
  if (phases.last.length != 1 || !phases.expand((p) => p).contains(limit)) {
    throw const ApiIssue('flowEditUnavailable', 422);
  }
  if (!phases.expand((p) => p).toSet().containsAll(locked)) {
    throw const ApiIssue('work_plan_commitments', 409);
  }
  final notes = data['retained_tasks'];
  return (
    phases: phases,
    limit: limit,
    notes: {
      if (notes is Map)
        for (final task in locked)
          if (notes[task] is String && _valid(notes[task]))
            task: notes[task] as String,
    },
    source: source == 'ai' ? 'flowEditAi' : 'flowEditTemplate',
  );
}

class _TaskEditor extends StatefulWidget {
  final Session api;
  final Json fields;
  final String id;
  final int version;
  final Set<String> locked;
  final bool initialSuggestion;
  final bool Function() current;
  const _TaskEditor({
    required this.api,
    required this.id,
    required this.version,
    required this.fields,
    required this.locked,
    required this.initialSuggestion,
    required this.current,
  });
  @override
  State<_TaskEditor> createState() => _TaskEditorState();
}

class _TaskEditorState extends State<_TaskEditor> {
  final history = <_Plan>[];
  final scroll = ScrollController();
  final attempts = <String, String>{};
  late _Plan plan;
  bool review = false, saving = false, suggesting = false;
  int request = 0;
  String? error;
  bool get current => mounted && widget.current();
  List<List<String>> get phases => plan.phases;
  List<String> get steps => phases.expand((p) => p).toList();
  String t(String key) => tr(context, key);
  String label(String operation) => taskLabel(context, operation);

  @override
  void initState() {
    super.initState();
    final fields = widget.fields;
    final existing = fields['work_phases'];
    final ordered = (fields['production_steps'] as List? ?? widget.api.steps)
        .whereType<String>();
    final groups = existing is List && existing.isNotEmpty
        ? [
            for (final p in existing)
              if (p is List && p.isNotEmpty) List<String>.from(p),
          ]
        : [
            for (final task in ordered) [task],
          ];
    for (final task in widget.locked) {
      if (!groups.expand((p) => p).contains(task)) groups.add([task]);
    }
    final all = groups.expand((p) => p);
    final slowest = fields['bottleneck'];
    plan = (
      phases: groups,
      limit: slowest is String && all.contains(slowest)
          ? slowest
          : (all.contains('stitch') ? 'stitch' : all.firstOrNull ?? ''),
      notes: const <String, String>{},
      source: 'flowEditSaved',
    );
    if (widget.initialSuggestion) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (current) unawaited(suggest());
      });
    }
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void top() {
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  void replace(_Plan next) {
    if (!current || saving) return;
    setState(() {
      history.add(plan);
      plan = next;
      // Editing the current plan wins even if a suggestion arrives later.
      request++;
      suggesting = false;
      error = null;
    });
  }

  void change(void Function(List<List<String>>) edit, {String? limit}) {
    final next = _copy(phases);
    edit(next);
    next.removeWhere((phase) => phase.isEmpty);
    final slowest = limit ?? plan.limit;
    replace((
      phases: next,
      limit: next.expand((p) => p).contains(slowest) ? slowest : '',
      notes: plan.notes,
      source: 'flowEditManual',
    ));
  }

  Future<void> suggest() async {
    if (!current || suggesting || saving || review) return;
    if (history.isNotEmpty &&
        (!await confirmDialog(context, 'flowEditReplace', t('flowEditHelp')) ||
            !current)) {
      return;
    }
    final turn = ++request;
    setState(() {
      suggesting = true;
      error = null;
    });
    try {
      final response = await widget.api.request(
        'POST',
        '/orders/${widget.id}/suggest-tasks',
        body: {
          'expected_version': widget.version,
          'language': widget.api.language,
        },
      );
      if (!current || turn != request) return;
      final proposed = _proposal(response, widget.locked);
      if (proposed.phases
              .expand((p) => p)
              .map((task) => _canonical(label(task)))
              .toSet()
              .length !=
          proposed.phases.expand((p) => p).length) {
        throw const ApiIssue('flowEditUnavailable', 422);
      }
      replace(proposed);
    } catch (e) {
      if (!current || turn != request) return;
      setState(() {
        suggesting = false;
        error = e is ApiIssue && e.status == 409
            ? humanError(context, e)
            : t('flowEditUnavailable');
      });
    }
  }

  void cancelSuggestion() {
    if (!current || !suggesting) return;
    setState(() {
      request++;
      suggesting = false;
    });
  }

  Future<void> nameTask({int? phase, String? old}) async {
    if (!current || saving || widget.locked.contains(old)) return;
    cancelSuggestion();
    final result = await showDialog<String>(
      context: context,
      builder: (c) => ListenableBuilder(
        listenable: widget.api,
        builder: (c, _) => !current
            ? AlertDialog(
                content: Text(tr(c, 'session_changed')),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: Text(tr(c, 'done')),
                  ),
                ],
              )
            : _NameDialog(
                initial: old == null ? '' : label(old),
                taken: {
                  for (final task in steps)
                    if (task != old) ...[
                      _canonical(task),
                      _canonical(label(task)),
                    ],
                },
              ),
      ),
    );
    if (!current ||
        result == null ||
        result == old ||
        (old != null && label(old) == result)) {
      return;
    }
    if (old != null) {
      change((next) {
        final row = next[phase!];
        row[row.indexOf(old)] = result;
      }, limit: plan.limit == old ? result : null);
    } else if (phase == null) {
      change(
        (next) => next.add([result]),
        limit: steps.isEmpty ? result : null,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (current && scroll.hasClients) {
          scroll.jumpTo(scroll.position.maxScrollExtent);
        }
      });
    } else {
      change((next) => next[phase].add(result));
    }
  }

  String? get problem {
    if (phases.isEmpty ||
        steps.length > 16 ||
        !steps.every(_valid) ||
        steps.map(_canonical).toSet().length != steps.length ||
        steps.map((s) => _canonical(label(s))).toSet().length != steps.length) {
      return 'work_plan_invalid';
    }
    if (phases.last.length != 1) return 'flowEditFinish';
    if (!steps.toSet().containsAll(widget.locked)) {
      return 'work_plan_commitments';
    }
    if (!steps.contains(plan.limit)) return 'flowEditChoose';
    return null;
  }

  Future<void> save() async {
    if (!current || saving || suggesting || !review || problem != null) return;
    final payload = {
      'expected_version': widget.version,
      'phases': _copy(phases),
      'bottleneck': plan.limit,
    };
    final key = attempts.putIfAbsent(jsonEncode(payload), () => uuid.v4());
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final result = await widget.api.request(
        'POST',
        '/orders/${widget.id}/work-plan',
        body: payload,
        key: key,
      );
      if (!mounted || !current) return;
      if (result['id'] != widget.id ||
          result['version'] is! int ||
          result['version'] < widget.version ||
          result['bottleneck'] != plan.limit ||
          jsonEncode(result['work_phases']) != jsonEncode(phases)) {
        throw const ApiIssue('flowEditReceipt', 502);
      }
      Navigator.pop(context, true);
    } catch (e) {
      if (!current) return;
      setState(() {
        saving = false;
        error = e is ApiIssue && e.status > 0 && e.status < 500
            ? (e.status == 422
                  ? t('work_plan_invalid')
                  : humanError(context, e))
            : t('flowEditReceipt');
      });
      top();
    }
  }

  Future<void> back() async {
    if (!current || saving) return;
    if (review) {
      setState(() {
        review = false;
        error = null;
      });
      top();
      return;
    }
    if (history.isNotEmpty &&
        !await confirmDialog(
          context,
          'flowEditDiscard',
          widget.fields['product'] ?? '',
        )) {
      return;
    }
    if (mounted && current) Navigator.pop(context, false);
  }

  Widget taskRow(int index, String task) {
    final row = phases[index];
    final locked = widget.locked.contains(task);
    final actions = <String, VoidCallback>{
      if (!locked) 'flowEditRename': () => nameTask(phase: index, old: task),
      if (index > 0)
        'flowEditMerge': () => change((next) {
          next[index].remove(task);
          next[index - 1].add(task);
        }),
      if (row.length > 1)
        'flowEditSplit': () => change((next) {
          next[index].remove(task);
          next.insert(index + 1, [task]);
        }),
      if (!locked && steps.length > 1)
        'flowEditRemove': () => change((next) => next[index].remove(task)),
    };
    return Row(
      children: [
        if (locked) ...[
          Icon(
            Icons.lock_outline_rounded,
            size: 18,
            color: KoottuColors.muted,
            semanticLabel: t('flowEditLock'),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label(task),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (plan.notes[task] case final note?)
                  Text(note, style: const TextStyle(color: KoottuColors.muted)),
                if (task == plan.limit)
                  Text(
                    t('flowEditLimit'),
                    style: const TextStyle(
                      color: KoottuColors.green,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (!review && actions.isNotEmpty)
          PopupMenuButton<String>(
            key: ValueKey(task),
            onOpened: cancelSuggestion,
            tooltip: '${t('more')} · ${label(task)}',
            onSelected: (item) {
              if (current) actions[item]?.call();
            },
            itemBuilder: (c) => [
              for (final item in actions.keys)
                PopupMenuItem(
                  value: item,
                  child: Text(
                    tr(c, item),
                    style: item == 'flowEditRemove'
                        ? const TextStyle(color: KoottuColors.error)
                        : null,
                  ),
                ),
            ],
          ),
      ],
    );
  }

  Widget phaseCard(int index) {
    final row = phases[index];
    final title = t('flowEditStage').replaceAll('{n}', '${index + 1}');
    return Panel(
      StackList([
        Row(
          children: [
            Expanded(
              child: Text(
                [
                  title,
                  if (row.length > 1)
                    t('flowEditParallel')
                  else if (index == phases.length - 1)
                    t('flowEditFinal'),
                ].join(' · '),
                style: const TextStyle(
                  color: KoottuColors.green,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            if (!review && phases.length > 1) ...[
              if (index > 0)
                IconButton(
                  tooltip: '${t('flowEditEarlier')} · $title',
                  onPressed: () => change(
                    (next) => next.insert(index - 1, next.removeAt(index)),
                  ),
                  icon: const Icon(Icons.arrow_upward_rounded, size: 21),
                ),
              if (index < phases.length - 1)
                IconButton(
                  tooltip: '${t('flowEditLater')} · $title',
                  onPressed: () => change(
                    (next) => next.insert(index + 1, next.removeAt(index)),
                  ),
                  icon: const Icon(Icons.arrow_downward_rounded, size: 21),
                ),
            ],
          ],
        ),
        for (final task in row) ...[
          const Divider(height: 1),
          taskRow(index, task),
        ],
        if (!review && steps.length < 16)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => nameTask(phase: index),
              icon: const Icon(Icons.add_rounded, size: 20),
              label: Text(t('flowEditSide')),
            ),
          ),
      ], gap: 4),
      color: row.length > 1 ? KoottuColors.sky : KoottuColors.paper,
      padding: EdgeInsets.fromLTRB(14, review ? 12 : 6, 10, review ? 10 : 5),
    );
  }

  Widget content() {
    final fields = widget.fields;
    return SingleChildScrollView(
      controller: scroll,
      padding: const EdgeInsets.all(16),
      child: StackList([
        if (review && error != null) Notice(error!, error: true),
        Panel(
          Row(
            children: [
              ProductArt(
                product: fields['product'],
                unit: fields['unit'],
                size: 52,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: StackList([
                  Text(
                    fields['product'] ?? '',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(
                    orderQuantity(context, fields['quantity'], fields['unit']),
                  ),
                ], gap: 3),
              ),
            ],
          ),
          color: KoottuColors.leaf,
        ),
        Text(t(review ? 'flowEditConfirm' : 'flowEditHelp')),
        if (widget.locked.isNotEmpty)
          Text(
            t('flowEditLock'),
            style: const TextStyle(color: KoottuColors.muted),
          ),
        if (!review) ...[
          OutlinedButton.icon(
            onPressed: suggesting ? cancelSuggestion : suggest,
            icon: Icon(suggesting ? Icons.close : Icons.auto_awesome_outlined),
            label: Text(t(suggesting ? 'cancel' : 'flowEditSuggest')),
          ),
          if (suggesting) ...[
            Semantics(liveRegion: true, child: Text(t('boardPreparing'))),
            const ExcludeSemantics(child: LinearProgressIndicator()),
          ],
          if (error != null) Notice(error!, error: true),
        ],
        Row(
          children: [
            Expanded(
              child: Text(
                t(plan.source),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (!review && history.isNotEmpty)
              IconButton(
                tooltip: t('flowEditUndo'),
                icon: const Icon(Icons.undo_rounded),
                onPressed: () => setState(() {
                  plan = history.removeLast();
                  request++;
                  suggesting = false;
                  error = null;
                }),
              ),
          ],
        ),
        for (var i = 0; i < phases.length; i++) phaseCard(i),
        if (!review) ...[
          if (steps.length < 16)
            OutlinedButton.icon(
              icon: const Icon(Icons.add_rounded),
              label: Text(t('flowEditAdd')),
              onPressed: () => nameTask(),
            )
          else
            Text(t('flowEditMax')),
          if (steps.isNotEmpty) ...[
            subheading(context, 'flowEditLimit'),
            Text(t('flowEditLimitHint')),
            DropdownButtonFormField<String>(
              key: ValueKey(plan.limit),
              onTap: cancelSuggestion,
              isExpanded: true,
              itemHeight: null,
              initialValue: steps.contains(plan.limit) ? plan.limit : null,
              hint: Text(t('flowEditChoose')),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.speed_rounded),
              ),
              items: [
                for (final task in steps)
                  DropdownMenuItem(value: task, child: Text(label(task))),
              ],
              onChanged: (value) {
                if (value != null && value != plan.limit) {
                  change((_) {}, limit: value);
                }
              },
            ),
          ],
          if (problem case final message?) Notice(t(message)),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = review ? 'flowEditReview' : 'flowEditTitle';
    final width = MediaQuery.sizeOf(context).width;
    return PopScope<bool>(
      canPop: !review && history.isEmpty && !saving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) unawaited(back());
      },
      child: Dialog(
        backgroundColor: KoottuColors.cream,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(width < 550 ? 0 : 24),
        ),
        insetPadding: EdgeInsets.all(width < 550 ? 0 : 24),
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 900),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 8, 16, 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: t(review ? 'edit' : 'cancel'),
                    onPressed: saving ? null : back,
                    icon: Icon(
                      review ? Icons.arrow_back_rounded : Icons.close_rounded,
                    ),
                  ),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: heading(context, title),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(child: content()),
            if (saving) const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.all(14),
              child: SizedBox(
                width: double.infinity,
                child: ActionButton(
                  review ? 'flowEditSubmit' : 'flowEditReview',
                  review ? Icons.check_rounded : Icons.checklist_rounded,
                  saving || suggesting || problem != null
                      ? null
                      : review
                      ? save
                      : () {
                          setState(() {
                            review = true;
                            error = null;
                          });
                          top();
                        },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NameDialog extends StatefulWidget {
  final String initial;
  final Set<String> taken;
  const _NameDialog({required this.initial, required this.taken});
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final name = TextEditingController(text: widget.initial);
  bool invalid = false;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void submit() {
    final value = name.text.trim();
    if (!_valid(value) ||
        widget.taken.contains(_canonical(value)) ||
        widget.taken.contains(_canonical(taskLabel(context, value)))) {
      setState(() => invalid = true);
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    scrollable: true,
    title: Text(
      tr(context, widget.initial.isEmpty ? 'flowEditAdd' : 'flowEditRename'),
    ),
    content: TextField(
      controller: name,
      autofocus: true,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => submit(),
      onChanged: (_) {
        if (invalid) setState(() => invalid = false);
      },
      decoration: InputDecoration(
        labelText: tr(context, 'flowEditName'),
        errorText: invalid ? tr(context, 'flowEditUnique') : null,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr(context, 'cancel')),
      ),
      FilledButton(onPressed: submit, child: Text(tr(context, 'confirm'))),
    ],
  );
}

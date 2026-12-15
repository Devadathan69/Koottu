import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';

/// Calculate without rounding even on web where a large product may exceed
/// the precision of a JavaScript number. The API stores signed 64-bit paise.
BigInt? offerTotal(String kind, int quantity, int rate) {
  if (quantity < 1 || quantity > 10000000 || rate < 0 || rate > 1000000000000) {
    return null;
  }
  final amount = switch (kind) {
    'piece' => BigInt.from(quantity) * BigInt.from(rate),
    'task' => BigInt.from(rate),
    'surplus' when rate == 0 => BigInt.zero,
    _ => null,
  };
  return amount != null && amount.bitLength <= 63 ? amount : null;
}

String _rupees(BigInt amount) {
  final digits = amount.toString().padLeft(3, '0');
  final fractional = digits.substring(digits.length - 2);
  final whole = digits.substring(0, digits.length - 2);
  final parts = <String>[];
  for (int end = whole.length; end > 0;) {
    final start = math.max(0, end - (parts.isEmpty ? 3 : 2));
    parts.add(whole.substring(start, end));
    end = start;
  }
  return '₹${parts.reversed.join(",")}${fractional == "00" ? "" : ".$fractional"}';
}

String taskPayLabel(BuildContext c, Json assignment) {
  final kind = assignment['pay_kind'];
  if (kind == 'surplus') return tr(c, 'offerSharePay');
  final rate = assignment['rate_paise'], qty = assignment['quantity'];
  if (rate is! int || rate < 0) return tr(c, 'unknown');
  final amount = _rupees(BigInt.from(rate));
  String pay(String key) => tr(c, key).replaceAll('{amount}', amount);
  if (kind == 'task') return pay('offerFixedPay');
  if (kind != 'piece' || qty is! int) return pay('offerUnpriced');
  final total = offerTotal(kind, qty, rate);
  if (total == null) return tr(c, 'amount_out_of_range');
  return '${pay("offerUnitPay")}\n${tr(c, "offerUnitTotal")} · $amount × $qty = ${_rupees(total)}';
}

/// Quantity is reserved independently by task and by batch. Carried work is
/// already complete. Legacy offers with no batch consume the original lot.
int remainingForTask(Json order, Json batch, String operation) {
  final carry = batch['counts']?['carried']?[operation] as int? ?? 0;
  int left = (batch['quantity'] as int) - carry;
  for (final a in order['assignments'] as List? ?? const []) {
    if (a['revision'] == order['revision'] &&
        a['operation'] == operation &&
        (a['batch_id'] == null || a['batch_id'] == batch['id']) &&
        const {'proposed', 'accepted'}.contains(a['status'])) {
      left -= a['quantity'] as int;
    }
  }
  return math.max(0, left);
}

Future<bool> offerOrderTask(
  BuildContext context,
  Session session,
  Json order, {
  String? operation,
  String? batchId,
}) async {
  final epoch = session.generation,
      person = session.person,
      group = session.me?['group']?['id'];
  bool current() =>
      session.generation == epoch &&
      session.token != null &&
      session.role == 'leader' &&
      session.person == person &&
      person.isNotEmpty &&
      group != null &&
      session.me?['group']?['id'] == group &&
      (session.selectedGroup == null || session.selectedGroup == group) &&
      (order['group_id'] == null || order['group_id'] == group);
  if (!current()) throw const ApiIssue('session_changed', 409);
  if (!const {'piece', 'task', 'surplus'}.contains(order['pay_kind'])) {
    throw const ApiIssue('compensation_policy_required', 409);
  }
  final tasks = List<String>.from(
    order['spec']?['fields']?['production_steps'] ??
        session.me?['steps'] ??
        const [],
  );
  final batches = List<Json>.from(order['batches'] ?? const []);
  if (tasks.isEmpty ||
      batches.isEmpty ||
      order['version'] is! int ||
      (operation != null && !tasks.contains(operation)) ||
      (batchId != null && !batches.any((b) => b['id'] == batchId))) {
    throw const ApiIssue('stale_version', 409);
  }
  final team = await session.read('/team');
  if (!context.mounted ||
      ModalRoute.of(context)?.isCurrent == false ||
      !current()) {
    return false;
  }
  final members = <String, String>{
    for (final m in team['items'])
      if (m['role'] == 'member') m['id']: m['name'],
  };
  if (members.isEmpty) throw const ApiIssue('needMember', 422);
  final names = <String>{}, ambiguous = <String>{};
  for (final name in members.values) {
    final key = name.trim().toLowerCase();
    if (!names.add(key)) ambiguous.add(key);
  }
  members.updateAll(
    (id, name) => ambiguous.contains(name.trim().toLowerCase())
        ? '$name · ${id.substring(math.max(0, id.length - 6))}'
        : name,
  );
  return await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: KoottuColors.paper,
        constraints: const BoxConstraints(maxWidth: 560),
        builder: (_) => ListenableBuilder(
          listenable: session,
          builder: (c, _) => SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(c).bottom,
              ),
              child: current()
                  ? _OfferSheet(
                      session: session,
                      order: order,
                      batches: batches,
                      tasks: tasks,
                      members: members,
                      initialTask: operation,
                      initialBatch: batchId,
                      current: current,
                    )
                  : Padding(
                      padding: const EdgeInsets.all(20),
                      child: Notice(tr(c, 'session_changed'), error: true),
                    ),
            ),
          ),
        ),
      ) ??
      false;
}

class _OfferSheet extends StatefulWidget {
  final Session session;
  final Json order;
  final List<Json> batches;
  final List<String> tasks;
  final Map<String, String> members;
  final String? initialTask, initialBatch;
  final bool Function() current;
  const _OfferSheet({
    required this.session,
    required this.order,
    required this.batches,
    required this.tasks,
    required this.members,
    required this.initialTask,
    required this.initialBatch,
    required this.current,
  });
  @override
  State<_OfferSheet> createState() => _OfferState();
}

class _OfferState extends State<_OfferSheet> {
  final qty = TextEditingController(), rate = TextEditingController();
  final scroll = ScrollController();
  late Json batch;
  late String operation;
  String? member, error;
  late String day;
  bool review = false, sending = false, validate = false;

  String get kind => widget.order['pay_kind'];
  Json get fields => widget.order['spec']['fields'];
  String get deadline => batch['counts']?['terms']?['due'] ?? fields['due'];
  int get left => remainingForTask(widget.order, batch, operation);
  int? get quantity => parseWhole(qty.text);
  int? get paise => kind == 'surplus' ? 0 : parsePaise(rate.text);
  String t(String key) => tr(context, key);
  String units(int n) => orderQuantity(context, n, fields['unit']);

  @override
  void initState() {
    super.initState();
    // Select an available pair when opening the generic offer button. Preserve
    // an explicit task or lot from the work plan, even if it just filled up.
    final choices = [
      for (final b in widget.batches)
        if (widget.initialBatch == null || b['id'] == widget.initialBatch)
          for (final task in widget.tasks)
            if (widget.initialTask == null || task == widget.initialTask)
              (b, task),
    ];
    final pair = choices.firstWhere(
      (pair) => remainingForTask(widget.order, pair.$1, pair.$2) > 0,
      orElse: () => choices.first,
    );
    batch = pair.$1;
    operation = pair.$2;
    day = deadline;
  }

  @override
  void dispose() {
    qty.dispose();
    rate.dispose();
    scroll.dispose();
    super.dispose();
  }

  String get batchLabel {
    final name = batch['counts']?['name']?.toString().trim() ?? '';
    return name.isNotEmpty
        ? name
        : t(
            'offerBatch',
          ).replaceAll('{n}', '${widget.batches.indexOf(batch) + 1}');
  }

  String get today => DateTime.now()
      .toUtc()
      .add(const Duration(hours: 5, minutes: 30))
      .toIso8601String()
      .split('T')
      .first;
  bool get expired => day.compareTo(today) < 0;
  String? get qtyError {
    if (quantity == null || quantity! < 1 || quantity! > 10000000) {
      return 'invalid_quantity';
    }
    if (quantity! > left) return 'overallocated';
    return null;
  }

  String? get rateError {
    if (paise == null) return 'invalidValue';
    if (qtyError == null && offerTotal(kind, quantity!, paise!) == null) {
      return 'amount_out_of_range';
    }
    return null;
  }

  bool get valid =>
      member != null &&
      left > 0 &&
      qtyError == null &&
      rateError == null &&
      validCalendarDay(day) &&
      day.compareTo(deadline) <= 0 &&
      !expired;

  void top() {
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  void change(bool toReview) {
    FocusScope.of(context).unfocus();
    setState(() {
      validate = toReview;
      review = toReview && valid;
      error = null;
    });
    if (review || !toReview || member == null) top();
  }

  void resetTask() {
    day = deadline;
    validate = false;
    qty.clear();
    rate.clear();
  }

  Future<void> pickDay() async {
    FocusScope.of(context).unfocus();
    final latest = DateTime.parse(deadline);
    final earliest = DateTime.parse(today);
    if (earliest.isAfter(latest)) return;
    final chosen = await showDatePicker(
      context: context,
      helpText: t('offerDeadline'),
      initialDate: expired ? latest : DateTime.parse(day),
      firstDate: earliest,
      lastDate: latest,
    );
    if (mounted && chosen != null && widget.current()) {
      setState(() => day = chosen.toIso8601String().split('T').first);
    }
  }

  Future<void> send() async {
    if (sending || !review || !widget.current()) return;
    if (!valid) {
      change(false);
      return;
    }
    final o = widget.order;
    final body = {
      'expected_version': o['version'],
      'expected_pay_kind': kind,
      'batch_id': batch['id'],
      'operation': operation,
      'member_id': member,
      'quantity': quantity,
      'due': day,
      'rate_paise': paise,
    };
    // The same order version and payload represent the same intended offer
    // after a lost response, including when this sheet is reopened.
    final key = uuid.v5(
      Namespace.url.value,
      jsonEncode([
        'koottu/work-offer',
        widget.session.person,
        widget.session.me?['group']?['id'],
        o['id'],
        body,
      ]),
    );
    setState(() {
      sending = true;
      error = null;
    });
    try {
      final result = await widget.session.request(
        'POST',
        '/orders/${o["id"]}/assignments',
        body: body,
        key: key,
      );
      if (!mounted || !widget.current()) return;
      if (result['assignment_id'] is! String ||
          (result['assignment_id'] as String).isEmpty) {
        throw const ApiIssue('request_failed', 502);
      }
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted && widget.current()) {
        setState(() {
          sending = false;
          error = humanError(context, e);
        });
      }
    }
  }

  Widget choose(
    String label,
    String selected,
    Map<String, String> options,
    ValueChanged<String> changed,
  ) {
    return DropdownButtonFormField<String>(
      key: ValueKey((label, selected)),
      initialValue: options.containsKey(selected) ? selected : null,
      menuMaxHeight: 320,
      itemHeight: null,
      isDense: false,
      isExpanded: true,
      selectedItemBuilder: (_) => [
        for (final e in options.entries)
          if (e.key == selected) Text(e.value) else const SizedBox.shrink(),
      ],
      decoration: InputDecoration(
        labelText: t(label),
        errorText: validate && !options.containsKey(selected)
            ? t('required')
            : null,
      ),
      items: [
        for (final e in options.entries)
          DropdownMenuItem(
            value: e.key,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(e.value),
            ),
          ),
      ],
      onChanged: (value) {
        if (value != null && value != selected) setState(() => changed(value));
      },
    );
  }

  Widget paySummary() {
    final pay = taskPayLabel(context, {
      'pay_kind': kind,
      'quantity': quantity,
      'rate_paise': paise,
    });
    return Semantics(
      liveRegion: true,
      child: Panel(
        Text(pay, style: Theme.of(context).textTheme.titleMedium),
        color: KoottuColors.leaf,
      ),
    );
  }

  List<Widget> fieldsForTask() => [
    if (widget.batches.length > 1) ...[
      choose(
        'offerChooseBatch',
        batch['id'],
        {
          for (final (i, b) in widget.batches.indexed)
            b['id']:
                '${b['counts']?['name'] ?? t("offerBatch").replaceAll("{n}", "${i + 1}")} · ${units(b["quantity"])}',
        },
        (id) {
          batch = widget.batches.firstWhere((b) => b['id'] == id);
          resetTask();
        },
      ),
      Text(
        t('offerBatchHint'),
        style: const TextStyle(color: KoottuColors.muted),
      ),
    ],
    if (widget.tasks.length == 1)
      figure(context, t('offerWork'), taskLabel(context, operation))
    else
      choose(
        'offerChooseTask',
        operation,
        {for (final step in widget.tasks) step: taskLabel(context, step)},
        (step) {
          operation = step;
          resetTask();
        },
      ),
    if (left == 0)
      Notice(t('offerFull'))
    else if (deadline.compareTo(today) < 0)
      Notice(t('offerTooLate'), error: true)
    else ...[
      choose(
        'offerChooseMember',
        member ?? '',
        widget.members,
        (value) => member = value,
      ),
      TextField(
        key: const ValueKey('offer-quantity'),
        controller: qty,
        keyboardType: TextInputType.number,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: t('quantity'),
          errorText: validate && qtyError != null ? t(qtyError!) : null,
          errorMaxLines: 5,
        ),
      ),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(t('offerRemaining').replaceAll('{quantity}', units(left))),
          TextButton(
            onPressed: () => setState(() => qty.text = '$left'),
            child: Text(t('offerUseAll')),
          ),
        ],
      ),
      OutlinedButton.icon(
        onPressed: pickDay,
        icon: const Icon(Icons.calendar_today_outlined),
        label: Text(
          '${t("offerDeadline")} · ${displayCalendarDay(context, day)}',
          textAlign: TextAlign.center,
        ),
      ),
      Text(
        t(
          'offerDeadlineHint',
        ).replaceAll('{date}', displayCalendarDay(context, deadline)),
        style: const TextStyle(color: KoottuColors.muted),
      ),
      if (kind != 'surplus')
        TextField(
          key: const ValueKey('offer-rate'),
          controller: rate,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: t(kind == 'task' ? 'offerFixed' : 'offerPerUnit'),
            errorText: validate && rateError != null ? t(rateError!) : null,
            errorMaxLines: 5,
          ),
        ),
      if (kind == 'surplus' ||
          (rateError == null && (kind == 'task' || qtyError == null)))
        paySummary(),
      ActionButton(
        'offerReview',
        Icons.fact_check_outlined,
        () => change(true),
      ),
    ],
  ];

  List<Widget> reviewOffer() => [
    if (widget.batches.length > 1) figure(context, t('batchName'), batchLabel),
    figure(context, t('member'), widget.members[member]),
    figure(context, t('offerWork'), taskLabel(context, operation)),
    figure(context, t('quantity'), units(quantity!)),
    figure(context, t('offerDeadline'), displayCalendarDay(context, day)),
    paySummary(),
    Text(t('offerCheck'), style: const TextStyle(color: KoottuColors.muted)),
    if (error != null) Notice(error!, error: true),
    if (sending) const LinearProgressIndicator(),
    ActionButton('offerSend', Icons.send_outlined, sending ? null : send),
    OutlinedButton(
      onPressed: sending ? null : () => change(false),
      child: Text(t('edit')),
    ),
  ];

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !sending,
    child: SingleChildScrollView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
      child: StackList([
        heading(context, review ? 'offerReview' : 'offerTask'),
        Text(
          widget.order['title'],
          style: Theme.of(context).textTheme.titleMedium,
        ),
        ...review ? reviewOffer() : fieldsForTask(),
        TextButton(
          onPressed: sending ? null : () => Navigator.pop(context, false),
          child: Text(t('cancel')),
        ),
      ], gap: 14),
    ),
  );
}

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'guided_questions.dart';
import 'intake_attachment.dart';
import 'voice.dart';

class GuidedIntake extends ConsumerStatefulWidget {
  final Json saved;
  final ValueChanged<Json> openManual;
  final VoidCallback openVoice;
  const GuidedIntake(
    this.saved, {
    required this.openManual,
    required this.openVoice,
    super.key,
  });

  @override
  ConsumerState<GuidedIntake> createState() => _GuidedIntakeState();
}

class _GuidedIntakeState extends ConsumerState<GuidedIntake> with ApiActions {
  late final Session api;
  late final int generation;
  late final GuidedDraft draft;
  late final String draftId;
  late final TextEditingController reply;
  late final Business? groupDefault;
  Business? selected;
  String? media;
  Json? submitted;
  String? notice, saveError;
  final transcript = ScrollController();

  bool get active => mounted && api.generation == generation;
  IntakeQuestion? get question =>
      draft.definition(AnswerField.fromKey(draft.editing)) ??
      draft.nextQuestion;
  String text(String key) => tr(context, key);

  @override
  void initState() {
    super.initState();
    api = ref.read(sessionProvider);
    generation = api.generation;
    final data = widget.saved['guided'];
    draft = GuidedDraft.fromJson(
      data is Map && data['version'] == GuidedDraft.version
          ? Map<String, dynamic>.from(data)
          : {},
    );
    draftId = widget.saved['key'] as String? ?? uuid.v4();
    media = widget.saved['media'] as String?;
    submitted = (widget.saved['guided_submission'] as Map?)
        ?.cast<String, dynamic>();
    groupDefault = businessDefault(api.me?['group']?['business_type']);
    selected = draft.business ?? groupDefault;
    reply = TextEditingController(text: draft.composer);
    if (draft.business != null && !draft.reviewing) scrollToQuestion();
  }

  @override
  void dispose() {
    reply.dispose();
    transcript.dispose();
    super.dispose();
  }

  Future<void> save() {
    if (!active) return Future.value();
    draft.composer = reply.text;
    return api.saveDraft('order', {
      'key': draftId,
      'mode': 'guided',
      'media': media,
      'guided': draft.toJson(),
      if (submitted != null) 'guided_submission': submitted,
    });
  }

  void saveComposer() {
    unawaited(
      save().catchError((Object e) {
        if (active) setState(() => saveError = humanError(context, e));
      }),
    );
  }

  void scrollToQuestion() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (active && transcript.hasClients) {
        transcript.jumpTo(transcript.position.maxScrollExtent);
      }
    });
  }

  Future<void> manual() async {
    final data = {
      'mode': 'manual',
      'key': draftId,
      'title': draft.answers['title'] ?? '',
      'source': [
        draft.source,
        reply.text.trim(),
      ].where((s) => s.isNotEmpty).join('\n'),
      'media': media,
      'extracted': draft.forManual(),
      'guided': draft.toJson(),
    };
    await api.saveDraft('order', data);
    if (active) widget.openManual(data);
  }

  Future<void> attachment() async {
    final newMedia = await attachOrderFile(api);
    if (newMedia == null || !active) return;
    setState(() => media = newMedia);
    await save();
  }

  Future<void> chooseBusiness(Business business) async {
    if (business == draft.business) return;
    final stale = draft.staleDetails(business);
    if (!await reviewStale(stale) || !active) return;
    final previous = question;
    setState(() {
      draft.changeBusiness(business, stale);
      changeComposer(previous);
      draft.composerChoice = null;
      selected = business;
      notice = null;
    });
    await save();
  }

  Future<bool> reviewStale(Set<AnswerField> fields) async {
    if (fields.isEmpty) return true;
    final result = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr(c, 'intakeStaleTitle')),
        content: SingleChildScrollView(
          child: StackList([
            Text(tr(c, 'intakeStaleHint')),
            for (final field in fields)
              figure(
                c,
                tr(c, questionByField[field]!.label),
                display(field, draft.answers[field.key]),
              ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(tr(c, 'intakeKeepReviewing')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(tr(c, 'intakeClearDetails')),
          ),
        ],
      ),
    );
    if (result == false && active) await review(true);
    return result == true;
  }

  void writeAnswer(AnswerField field, Object value) {
    draft.answers[field.key] = value;
    draft.skipped.remove(field.key);
    draft.ambiguities.remove(field.key);
  }

  // An unfinished answer stays with its question, even when the user opens
  // review, edits a different field, or resumes the edit after a restart.
  void changeComposer(IntakeQuestion? previous) {
    final next = question?.field;
    if (previous?.field == next) return;
    if (previous != null && reply.text.isNotEmpty) {
      draft.unfinished[previous.field.key] = {
        'text': reply.text,
        'choice': draft.composerChoice,
      };
    }
    final saved = draft.unfinished.remove(next?.key) as Map?;
    reply.text = saved?['text'] as String? ?? '';
    draft.composerChoice = saved?['choice'];
  }

  Future<void> send({Object? shortcut}) async {
    final q = question;
    final business = draft.business;
    if (q == null || business == null || draft.corrections.isNotEmpty) return;
    final raw = shortcut == null
        ? reply.text.trim()
        : display(q.field, shortcut);
    if (raw.isEmpty) return;
    if (raw.runes.length > 1600 ||
        draft.source.runes.length + raw.runes.length + 1 > 12000) {
      throw const ApiIssue('intakeSourceLimit', 422);
    }
    final structuredReply = compoundReply.hasMatch(normalizeDigits(raw));
    final mayBeCompound =
        structuredReply ||
        q.field == AnswerField.product &&
            switch (business) {
              Business.food => foodDetails.hasMatch(raw),
              Business.bags => bagDetails.hasMatch(raw),
              Business.other => false,
            };
    final direct = shortcut ?? q.direct(raw, mayBeCompound: mayBeCompound);
    var facts = <Json>[];
    var ambiguities = <String, dynamic>{};
    var fallback = false;
    if (direct != null && q.accepts(direct)) {
      facts = [
        {'field': q.field.key, 'value': direct},
      ];
    } else {
      if (q.field == AnswerField.title) {
        throw const ApiIssue('invalidValue', 422);
      }
      await save();
      Json parsed;
      try {
        parsed = await api.request(
          'POST',
          '/orders/intake/interpret',
          body: {
            'business_type': business.name,
            'question': q.field.key,
            'reply': raw,
            'language': api.language,
            'answers': {
              for (final item in draft.applicable)
                if (item.field != AnswerField.title && draft.answered(item))
                  item.field.key: draft.answers[item.field.key],
            },
          },
        );
      } on ApiIssue catch (e) {
        if (e.status != 0 && e.status < 500) rethrow;
        parsed = {'provider': 'local_fallback'};
      }
      if (!active) return;
      fallback = parsed['provider'] == 'local_fallback';
      facts = [
        for (final value in [
          ...(parsed['candidates'] as List? ?? []),
          ...(parsed['corrections'] as List? ?? []),
        ])
          if (value is Map) Map<String, dynamic>.from(value),
      ];
      ambiguities = Map<String, dynamic>.from(
        parsed['ambiguities'] as Map? ?? {},
      );
      if (fallback &&
          !structuredReply &&
          q.field == AnswerField.product &&
          !facts.any((fact) => fact['field'] == q.field.key) &&
          q.accepts(raw)) {
        facts.add({'field': q.field.key, 'value': raw});
        ambiguities.remove(q.field.key);
      }
    }
    if (!active) return;
    final recognized = <String, Json>{};
    for (final fact in facts) {
      final key = fact['field'];
      final def = draft.definition(AnswerField.fromKey(key));
      if (def == null || !def.accepts(fact['value'])) {
        continue;
      }
      recognized[def.field.key] = fact;
    }
    final readback = Map<String, Json>.of(recognized);
    final conflicts = <Json>[];
    for (final fact in [
      ?recognized['product'],
      ...recognized.values.where((fact) => fact['field'] != 'product'),
    ]) {
      final key = fact['field'] as String;
      if (!readback.containsKey(key) ||
          draft.answers[key] == null ||
          draft.answers[key] == fact['value']) {
        continue;
      }
      final fields = switch (AnswerField.fromKey(key)) {
        AnswerField.quantity ||
        AnswerField.unit => {AnswerField.quantity, AnswerField.unit},
        AnswerField.price ||
        AnswerField.basis => {AnswerField.price, AnswerField.basis},
        AnswerField.product => {
          AnswerField.product,
          AnswerField.specs,
          AnswerField.sample,
          for (final item in draft.applicable)
            if (item.businesses.isNotEmpty) item.field,
        },
        final field? => {field},
        null => <AnswerField>{},
      };
      conflicts.add({
        ...fact,
        'changes': [for (final field in fields) ?readback.remove(field.key)],
      });
    }
    setState(() {
      notice = fallback ? 'intakeFallback' : null;
      for (final entry in ambiguities.entries) {
        final def = draft.definition(AnswerField.fromKey(entry.key));
        if (def != null && !draft.answered(def)) {
          draft.ambiguities[entry.key] = entry.value;
          draft.skipped.remove(entry.key);
        }
      }
      for (final fact in readback.values) {
        writeAnswer(AnswerField.fromKey(fact['field'])!, fact['value']);
      }
      draft.corrections.addAll(conflicts);
      if (readback.isNotEmpty || conflicts.isNotEmpty) {
        draft.turns.add({
          'prompt': q.message(business),
          'reply': raw,
          if (readback.length > 1 ||
              readback.containsKey('buyer_email') &&
                  readback['buyer_email']!['value'] != raw)
            'readback': readback.values.toList(),
        });
        reply.clear();
        draft.composerChoice = null;
        draft.editing = null;
        changeComposer(q);
      }
      if (!recognized.containsKey(q.field.key)) {
        draft.ambiguities.putIfAbsent(
          q.field.key,
          () => q.field == AnswerField.date ? 'exact_date' : 'invalid',
        );
      }
    });
    await save();
    scrollToQuestion();
  }

  Future<void> skip(IntakeQuestion q) async {
    if (q.required) return;
    setState(() {
      draft.answers.remove(q.field.key);
      draft.skipped.add(q.field.key);
      draft.ambiguities.remove(q.field.key);
      draft.turns.add({'prompt': q.message(draft.business!), 'skipped': true});
      draft.editing = null;
      reply.clear();
      draft.composerChoice = null;
      changeComposer(q);
      notice = null;
    });
    await save();
    scrollToQuestion();
  }

  Future<void> chooseBuyer(IntakeQuestion q) async {
    // Fetch only after a leader requests this list. It is not stored in
    // Session.read's offline cache. No searches or phone numbers enter a URL.
    final response = await api.request('GET', '/orders/intake/customers');
    bool current() => active && api.role == 'leader' && q == question;
    if (!mounted || !current() || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final records = (response['items'] as List? ?? [])
        .whereType<Json>()
        .where(
          (b) =>
              questionByField[AnswerField.buyer]!.accepts(b['name']) &&
              questionByField[AnswerField.contact]!.accepts(b['email']),
        )
        .toList();
    var query = '';
    final selected = await showModalBottomSheet<Json>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 540),
      builder: (c) => ListenableBuilder(
        listenable: api,
        builder: (c, _) => !current()
            ? const SizedBox.shrink()
            : StatefulBuilder(
                builder: (c, update) {
                  final matches = records.where(
                    (b) => '${b['name']} ${b['email']}'.toLowerCase().contains(
                      query,
                    ),
                  );
                  return SafeArea(
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.viewInsetsOf(c).bottom,
                      ),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.sizeOf(c).height * .72,
                        ),
                        child: ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                          children: [
                            heading(c, 'startRecentBuyers'),
                            const SizedBox(height: 16),
                            if (records.isEmpty)
                              Text(tr(c, 'startNoBuyers'))
                            else ...[
                              TextField(
                                decoration: InputDecoration(
                                  prefixIcon: const Icon(Icons.search),
                                  labelText: tr(c, 'startBuyerSearch'),
                                ),
                                onChanged: (s) => update(
                                  () => query = normalizeDigits(
                                    s.trim().toLowerCase(),
                                  ),
                                ),
                              ),
                              if (matches.isEmpty)
                                Text(tr(c, 'startBuyerEmpty')),
                              for (final b in matches)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(b['name']),
                                  subtitle: Text(b['email']),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () => Navigator.pop(c, b),
                                ),
                            ],
                            TextButton(
                              onPressed: () => Navigator.pop(c),
                              child: Text(tr(c, 'cancel')),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
    );
    if (selected == null || !mounted || !current()) return;
    final name = selected['name'] as String,
        contact = selected['email'] as String;
    if (!await confirmDialog(context, 'startChooseBuyer', '$name\n$contact') ||
        !current()) {
      return;
    }
    setState(() {
      writeAnswer(AnswerField.buyer, name);
      writeAnswer(AnswerField.contact, contact);
      draft.unfinished.remove('buyer_email');
      draft.turns.add({
        'readback': [
          {'field': 'buyer_name', 'value': name},
          {'field': 'buyer_email', 'value': contact},
        ],
      });
      draft.editing = null;
      draft.composerChoice = null;
      reply.clear();
      changeComposer(q);
    });
    await save();
    scrollToQuestion();
  }

  Future<void> correction(bool accept) async {
    final item = draft.corrections.first;
    final field = AnswerField.fromKey(item['field'])!;
    final stale = field == AnswerField.product && accept
        ? draft.staleDetails(draft.business!, productChanged: true)
        : <AnswerField>{};
    if (!await reviewStale(stale) || !active) return;
    final previous = question;
    setState(() {
      draft.corrections.removeAt(0);
      if (accept) {
        for (final other in stale) {
          draft.answers.remove(other.key);
          draft.skipped.remove(other.key);
        }
        final changes = item['changes'] as List? ?? [item];
        for (final change in changes) {
          writeAnswer(AnswerField.fromKey(change['field'])!, change['value']);
        }
        draft.turns.add({'readback': changes});
      }
      changeComposer(previous);
    });
    await save();
    scrollToQuestion();
  }

  Future<void> dateInput() async {
    final now = DateTime.now();
    final value = draft.answers['due'];
    final current = value is String ? DateTime.tryParse(value) : null;
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(
        current != null && current.year < 2000 ? current.year : 2000,
      ),
      lastDate: DateTime(
        current != null && current.year > now.year + 20
            ? current.year
            : now.year + 20,
        12,
        31,
      ),
    );
    if (picked == null || !active) return;
    reply.text = picked.toIso8601String().split('T').first;
    draft.composerChoice = null;
    await save();
  }

  Future<void> editSection(IntakeSection section) async {
    final def = await showDialog<IntakeQuestion>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(tr(c, _sections[section]!)),
        children: [
          for (final q in reviewQuestions.where((q) => q.section == section))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, q),
              child: Text(tr(c, q.label)),
            ),
        ],
      ),
    );
    if (def == null || !active) return;
    final previous = question;
    setState(() {
      draft.editing = def.field.key;
      changeComposer(previous);
      draft.reviewing = false;
      notice = null;
    });
    await save();
    scrollToQuestion();
  }

  Future<void> review(bool enabled) async {
    setState(() => draft.reviewing = enabled);
    await save();
    if (!enabled) scrollToQuestion();
  }

  String? get specError =>
      draft.priceError ??
      (draft.criteria.runes.length > 600 ? 'intake_spec_length' : null);

  Future<void> confirm() async {
    if (submitted == null) {
      if (!draft.canReview) throw const ApiIssue('intake_required_fields', 422);
      if (specError case final problem?) throw ApiIssue(problem, 422);
      setState(
        () => submitted = {
          'title': draft.answers['title'],
          'source': draft.source,
          'media_id': media,
          'reviewed': {
            'critical_fields_reviewed': true,
            'guided': {
              'business_type': draft.business!.name,
              'answers': {
                for (final q in draft.applicable)
                  if (q.field != AnswerField.title && draft.answered(q))
                    q.field.key: draft.answers[q.field.key],
              },
            },
          },
        },
      );
    }
    await save();
    if (!active) return;
    late Json result;
    try {
      result = await api.request(
        'POST',
        '/orders',
        key: draftId,
        body: submitted,
      );
    } on ApiIssue catch (e) {
      if (active && e.status == 422) {
        setState(() => submitted = null);
        await save();
      }
      rethrow;
    }
    if (api.generation != generation) return;
    final current = await api.draft('order');
    if (api.generation != generation) return;
    if (current['key'] == draftId) await api.clearDraft('order');
    if (mounted && api.generation == generation) {
      context.go('/orders/${result['id']}');
    }
  }

  String display(AnswerField field, Object? value) {
    if (value == null) return text('intakeNotSpecified');
    final q = questionByField[field]!;
    final label = q.quickReplies(draft.business ?? Business.other)[value];
    if (kindUsesLabel(q, value) && label != null) return text(label);
    if (q.kind == AnswerKind.money && value is int) {
      return exactMoney(BigInt.from(value));
    }
    if (q.kind == AnswerKind.date && value is String) {
      final date = DateTime.tryParse(value);
      if (date != null) {
        return MaterialLocalizations.of(context).formatFullDate(date);
      }
    }
    if (q.kind == AnswerKind.time &&
        value is String &&
        exactTime(value) == value) {
      final parts = value.split(':').map(int.parse).toList();
      return MaterialLocalizations.of(
        context,
      ).formatTimeOfDay(TimeOfDay(hour: parts[0], minute: parts[1]));
    }
    return value.toString();
  }

  bool kindUsesLabel(IntakeQuestion q, Object value) =>
      q.kind == AnswerKind.choice || q.kind == AnswerKind.unit || value == 0;

  Iterable<IntakeQuestion> get reviewQuestions => draft.applicable;

  static const _sections = {
    IntakeSection.buyer: 'intakeBuyerSection',
    IntakeSection.items: 'intakeItemsSection',
    IntakeSection.price: 'intakePriceSection',
    IntakeSection.delivery: 'intakeDeliverySection',
  };

  String? get calculation {
    final total = draft.total, price = draft.unitPrice;
    if (total == null || price == null || specError != null) return null;
    final qty = draft.answers['quantity'];
    final unit = display(AnswerField.unit, draft.answers['unit']);
    return '$qty $unit × ${exactMoney(BigInt.from(price))} = ${exactMoney(total)}';
  }

  Widget reviewPage() => PageFrame(
    'intakeReview',
    StackList([
      if (submitted == null)
        TextButton.icon(
          onPressed: busy ? null : () => act(() => review(false)),
          icon: const Icon(Icons.chat_bubble_outline),
          label: Text(text('intakeBackChat')),
        ),
      for (final entry in _sections.entries)
        Panel(
          StackList([
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                subheading(context, entry.value),
                if (submitted == null)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => act(() => editSection(entry.key)),
                    child: Text('${text('edit')} ${text(entry.value)}'),
                  ),
              ],
            ),
            for (final q in reviewQuestions.where(
              (q) => q.section == entry.key,
            ))
              figure(
                context,
                text(q.label),
                display(q.field, draft.answers[q.field.key]),
              ),
            if (entry.key == IntakeSection.items &&
                draft.business != Business.bags &&
                draft.answers['sample_required'] == null)
              Text(text('intakeSampleDefault')),
            if (entry.key == IntakeSection.price) ...[
              if (calculation case final value?)
                Text(value, style: Theme.of(context).textTheme.titleMedium),
              if (specError case final problem?)
                Notice(text(problem), error: true),
            ],
          ], gap: 5),
        ),
      if (media != null) Text(text('intakeSupportingAttached')),
      ...feedback,
      Text(
        text(submitted == null ? 'intakeApprovalHint' : 'intakePendingCreate'),
      ),
      ActionButton(
        submitted == null ? 'intakeConfirmCreate' : 'retry',
        Icons.check_circle_outline,
        busy || submitted == null && (!draft.canReview || specError != null)
            ? null
            : () => act(confirm),
      ),
    ]),
  );

  Widget businessPicker() => StackList([
    const WorkflowArt(ArtScene.orders, height: 80),
    heading(context, 'businessType'),
    if (groupDefault != null)
      Text(
        '${text("intakeGroupDefault")} · ${text(businessLabels[groupDefault]!)}',
      ),
    Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final b in Business.values)
          ChoiceChip(
            label: Text(text(businessLabels[b]!)),
            selected: b == selected,
            onSelected: busy ? null : (_) => setState(() => selected = b),
          ),
      ],
    ),
    ActionButton(
      'continueLabel',
      Icons.arrow_forward,
      busy || selected == null
          ? null
          : () => act(() => chooseBusiness(selected!)),
    ),
    ...feedback,
    OutlinedButton.icon(
      onPressed: busy ? null : widget.openVoice,
      icon: const Icon(Icons.mic_none_rounded),
      label: Text(text('voiceOrder')),
    ),
    TextButton(
      onPressed: busy ? null : () => act(manual),
      child: Text(text('intakeEnterManually')),
    ),
  ]);

  Widget summary({required bool compact}) => Panel(
    StackList([
      Wrap(
        spacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            draft.answers['title']?.toString() ?? text('intakeSummary'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          PopupMenuButton<Business>(
            tooltip: text('intakeChangeBusiness'),
            enabled: !busy,
            onSelected: (business) => act(() => chooseBusiness(business)),
            itemBuilder: (_) => [
              for (final b in Business.values)
                PopupMenuItem(value: b, child: Text(text(businessLabels[b]!))),
            ],
            child: Chip(
              label: Text(text(businessLabels[draft.business]!)),
              avatar: const Icon(Icons.expand_more, size: 16),
            ),
          ),
        ],
      ),
      if (!compact && draft.answers['product'] is String)
        Text(
          [
            draft.answers['product'],
            if (draft.answers['quantity'] case final int qty)
              '$qty ${display(AnswerField.unit, draft.answers['unit'])}',
            if (draft.total case final total?) exactMoney(total),
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      if (!compact)
        Wrap(
          spacing: 6,
          children: [
            TextButton(
              onPressed: busy || draft.corrections.isNotEmpty
                  ? null
                  : () => act(() => review(true)),
              child: Text(text('intakeEditSummary')),
            ),
            TextButton(
              onPressed: busy ? null : () => act(manual),
              child: Text(text('intakeEnterManually')),
            ),
          ],
        ),
    ], gap: 2),
    padding: const EdgeInsets.fromLTRB(12, 7, 12, 0),
  );

  Widget bubble(String value, {bool user = false}) => Align(
    alignment: user ? Alignment.centerRight : Alignment.centerLeft,
    child: Container(
      margin: EdgeInsets.only(
        left: user ? 32 : 0,
        right: user ? 0 : 32,
        bottom: 6,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: user ? KoottuColors.leaf : Colors.white,
        border: Border.all(color: KoottuColors.line),
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(15),
          topRight: const Radius.circular(15),
          bottomLeft: Radius.circular(user ? 15 : 3),
          bottomRight: Radius.circular(user ? 3 : 15),
        ),
      ),
      child: Text(value, softWrap: true),
    ),
  );

  Widget readback(List values) => bubble(
    [
      text('intakeReadback'),
      for (final item in values)
        if (questionByField[AnswerField.fromKey(item['field'])] case final def?)
          '${text(def.label)} · ${display(def.field, item['value'])}',
    ].join('\n'),
  );

  String clarification(IntakeQuestion q) =>
      text(switch (draft.ambiguities[q.field.key]) {
        'exact_date' => 'intakeExactDate',
        'price_basis' => 'intakeAskBasis',
        'ambiguous' => 'intakeOneValue',
        _ => switch (q.kind) {
          AnswerKind.quantity => 'intakeWholeQuantity',
          AnswerKind.money => 'intakeAmountHint',
          AnswerKind.contact => 'intakeInvalidContact',
          AnswerKind.time => 'intakeTimeHint',
          _ => 'intakeClarify',
        },
      });

  Widget correctionBar() {
    final item = draft.corrections.first;
    final field = AnswerField.fromKey(item['field'])!;
    final def = questionByField[field]!;
    final changes = item['changes'] as List? ?? [item];
    Object? value(AnswerField key, bool proposed) {
      final change = proposed
          ? changes.where((change) => change['field'] == key.key).firstOrNull
          : null;
      return change == null ? draft.answers[key.key] : change['value'];
    }

    String description(bool proposed) {
      final main = display(field, value(field, proposed));
      final related = switch (field) {
        AnswerField.quantity => AnswerField.unit,
        AnswerField.price => AnswerField.basis,
        _ => null,
      };
      return related == null || value(related, proposed) == null
          ? main
          : '$main ${display(related, value(related, proposed))}';
    }

    final questionText = text('intakeCorrection')
        .replaceAll('{field}', text(def.label))
        .replaceAll('{old}', description(false))
        .replaceAll('{new}', description(true));
    return StackList([
      Text(questionText),
      if (field == AnswerField.product && changes.length > 1)
        for (final change in changes.where(
          (change) => change['field'] != 'product',
        ))
          if (draft.definition(AnswerField.fromKey(change['field']))
              case final def?)
            Text('${text(def.label)} · ${display(def.field, change['value'])}'),
      Wrap(
        spacing: 8,
        children: [
          FilledButton(
            onPressed: busy ? null : () => act(() => correction(true)),
            child: Text(text('intakeApplyChange')),
          ),
          TextButton(
            onPressed: busy ? null : () => act(() => correction(false)),
            child: Text(text('intakeKeepAnswer')),
          ),
        ],
      ),
    ], gap: 4);
  }

  Widget compose(IntakeQuestion q) => VoiceCapture(
    'guided:$draftId:${q.field.key}',
    (value, _) async {
      if (!active || q != question) return;
      final current = reply.text.trim();
      if (current != value && !current.endsWith(' $value')) {
        reply.text = current.isEmpty ? value : '$current $value';
      }
      reply.selection = TextSelection.collapsed(offset: reply.text.length);
      draft.composerChoice = null;
      await save();
    },
    key: ValueKey(q.field),
    inline: (microphone, status, capturing) => StackList([
      if (q.field == AnswerField.buyer && draft.answers['buyer_email'] == null)
        OutlinedButton.icon(
          onPressed: busy || capturing ? null : () => act(() => chooseBuyer(q)),
          icon: const Icon(Icons.history_rounded),
          label: Text(text('startRecentBuyers')),
        ),
      if (q.quickReplies(draft.business!).isNotEmpty ||
          !q.required ||
          q.kind == AnswerKind.date)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final choice in q.quickReplies(draft.business!).entries)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ActionChip(
                    onPressed: busy || capturing
                        ? null
                        : () {
                            draft.composerChoice = choice.key;
                            reply.text = text(choice.value);
                            reply.selection = TextSelection.collapsed(
                              offset: reply.text.length,
                            );
                            saveComposer();
                          },
                    label: Text(text(choice.value)),
                  ),
                ),
              if (q.kind == AnswerKind.date)
                ActionChip(
                  onPressed: busy || capturing ? null : () => act(dateInput),
                  label: Text(text('intakePickDate')),
                ),
              if (!q.required)
                ActionChip(
                  onPressed: busy || capturing
                      ? null
                      : () => act(() => skip(q)),
                  label: Text(text('intakeSkip')),
                ),
            ],
          ),
        ),
      ...status,
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('guided-composer'),
              controller: reply,
              keyboardType: q.kind == AnswerKind.contact
                  ? TextInputType.emailAddress
                  : TextInputType.multiline,
              enabled: !busy,
              onChanged: (_) {
                draft.composerChoice = null;
                saveComposer();
              },
              minLines: 1,
              maxLines: q.kind == AnswerKind.contact ? 1 : 2,
              decoration: InputDecoration(labelText: text('intakeReply')),
            ),
          ),
          if (!busy) microphone,
          IconButton.filled(
            tooltip: text('intakeSend'),
            onPressed: busy || capturing
                ? null
                : () => act(() => send(shortcut: draft.composerChoice)),
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            icon: const Icon(Icons.send),
          ),
        ],
      ),
    ], gap: 4),
  );

  Widget chat() {
    return PageFrame(
      'newOrder',
      LayoutBuilder(builder: (_, bounds) => chatContent(bounds.maxHeight)),
      scroll: false,
    );
  }

  Widget chatContent(double height) {
    final q = question;
    final compact = MediaQuery.viewInsetsOf(context).bottom > 0;
    // Keep the transcript and actions reachable with long corrections, large
    // text or a keyboard taking up most of a small display.
    Widget bounded(double fraction, Widget content) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height * fraction),
      child: SingleChildScrollView(primary: false, child: content),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (height >= 300 || !compact)
          bounded(
            .35,
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: summary(compact: compact),
            ),
          ),
        Expanded(
          child: ListView(
            key: const ValueKey('guided-transcript'),
            controller: transcript,
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            children: [
              for (final turn in draft.turns) ...[
                if (turn['prompt'] case final String key) bubble(text(key)),
                if (turn['reply'] case final String answer)
                  bubble(answer, user: true),
                if (turn['skipped'] == true)
                  bubble(text('intakeSkip'), user: true),
                if (turn['readback'] case final List values) readback(values),
              ],
              if (q != null && draft.corrections.isEmpty) ...[
                bubble(text(q.message(draft.business!))),
                if (api.simpleMode)
                  ReadAloud(
                    text(q.message(draft.business!)),
                    key: ValueKey(q.field),
                  ),
                if (draft.editing != null && draft.answered(q))
                  bubble(
                    '${text("intakeCurrentAnswer")} · ${display(q.field, draft.answers[q.field.key])}',
                  ),
                if (draft.ambiguities.containsKey(q.field.key))
                  bubble(clarification(q)),
              ],
              if (notice != null) bubble(text(notice!)),
              if (error != null || saveError != null)
                Notice(error ?? saveError!, error: true),
            ],
          ),
        ),
        bounded(
          height < 300 && compact ? .72 : .52,
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 1, 10, 7),
            child: StackList([
              if (busy) const LinearProgressIndicator(),
              if (draft.corrections.isNotEmpty)
                correctionBar()
              else if (q != null)
                compose(q)
              else
                ActionButton(
                  'intakeReview',
                  Icons.fact_check_outlined,
                  busy ? null : () => act(() => review(true)),
                ),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed: busy ? null : () => act(attachment),
                    icon: const Icon(Icons.attach_file, size: 18),
                    label: Text(
                      text(
                        media == null
                            ? 'intakeSupportingFile'
                            : 'intakeSupportingAttached',
                      ),
                    ),
                  ),
                  if (draft.canReview && q != null)
                    TextButton(
                      onPressed: busy ? null : () => act(() => review(true)),
                      child: Text(text('intakeReview')),
                    ),
                ],
              ),
            ], gap: 3),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => draft.business == null
      ? PageFrame('newOrder', businessPicker())
      : draft.reviewing || submitted != null
      ? reviewPage()
      : chat();
}

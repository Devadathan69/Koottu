import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/product_art.dart';
import '../shared/ui.dart';
import 'guided_questions.dart';
import 'voice.dart';

/// Copy a small allowlist from the latest confirmed revision. Never reuse
/// promises, financial terms, deadlines, links, evidence or a previous title.
Json repeatFields(Json order, String group, String id) {
  final spec = order['spec'];
  if (order['id'] != id ||
      order['group_id'] != group ||
      spec is! Map ||
      spec['order_id'] != id ||
      spec['group_id'] != group ||
      spec['revision'] != order['revision'] ||
      spec['fields'] is! Map) {
    throw const ApiIssue('startMissingOrder', 422);
  }
  final fields = spec['fields'] as Map;
  final answers = <String, dynamic>{};
  for (final field in const [
    AnswerField.buyer,
    AnswerField.contact,
    AnswerField.product,
    AnswerField.quantity,
    AnswerField.unit,
  ]) {
    final raw = fields[field.key];
    final value = field == AnswerField.contact && raw is String
        ? normalizeBuyerContact(raw)
        : raw;
    if (!questionByField[field]!.accepts(value)) {
      throw const ApiIssue('startMissingOrder', 422);
    }
    answers[field.key] = value;
  }
  return answers;
}

/// The shortcut only creates a local draft. GuidedIntake still requires the
/// normal review and explicit final confirmation before saving an order.
class OrderStarter extends ConsumerStatefulWidget {
  final String? repeat;
  final Json saved;
  final ValueChanged<Json> onStart;
  const OrderStarter({
    this.repeat,
    required this.saved,
    required this.onStart,
    super.key,
  });

  @override
  ConsumerState<OrderStarter> createState() => _OrderStarterState();
}

class _OrderStarterState extends ConsumerState<OrderStarter> with ApiActions {
  late final Session session;
  late final int generation;
  late final String key;
  late final String group;
  late final TextEditingController input;
  late Business? selected;
  Json? repeat;
  GuidedDraft? preview;
  String? draftError;
  Future<void> saving = Future.value();
  bool get active =>
      mounted &&
      session.generation == generation &&
      session.role == 'leader' &&
      session.me?['group']?['id'] == group;
  String t(String code) => tr(context, code);

  @override
  void initState() {
    super.initState();
    session = ref.read(sessionProvider);
    generation = session.generation;
    group = session.me!['group']['id'];
    key = widget.saved['key'] as String? ?? uuid.v4();
    input = TextEditingController(
      text: widget.saved['message'] as String? ?? '',
    );
    selected =
        Business.values
            .where((item) => item.name == widget.saved['business'])
            .firstOrNull ??
        businessDefault(session.me?['group']?['business_type']);
    if (widget.repeat != null) unawaited(act(loadRepeat));
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> loadRepeat() async {
    final id = widget.repeat!;
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(id)) {
      throw const ApiIssue('startMissingOrder', 422);
    }
    final order = await session.request('GET', '/orders/$id');
    if (!active) return;
    final fields = repeatFields(order, group, id);
    final source = order['draft']?['intake']?['business_type'];
    selected =
        Business.values.where((item) => item.name == source).firstOrNull ??
        selected;
    input.text = fields['quantity'].toString();
    repeat = fields;
  }

  Future<void> store(Json value) async {
    final saved = await session.draft('order');
    if (!active) return;
    if (saved.isNotEmpty &&
        (saved['key'] != key || saved['mode'] != 'opening')) {
      throw const ApiIssue('startDraftFound', 409);
    }
    await session.saveDraft('order', value);
  }

  // Serialize repeated edits so a delayed transcript cannot overwrite a later
  // correction or the guided draft selected by Continue.
  Future<void> saveMessage() {
    final value = {
      'mode': 'opening',
      'key': key,
      'business': selected?.name,
      'message': input.text,
    };
    final next = saving.then(
      (_) => active ? store(value) : Future<void>.value(),
    );
    saving = next.then<void>(
      (_) {
        if (active && draftError != null) setState(() => draftError = null);
      },
      onError: (Object e) {
        if (active) setState(() => draftError = humanError(context, e));
      },
    );
    return saving;
  }

  Future<void> interpret() async {
    final business = selected;
    final raw = input.text.trim();
    if (business == null || raw.isEmpty) throw const ApiIssue('required', 422);
    if (raw.runes.length > 1600) throw const ApiIssue('intakeSourceLimit', 422);
    await saving;
    if (!active) return;
    Json parsed;
    try {
      parsed = await session.request(
        'POST',
        '/orders/intake/interpret',
        body: {
          'business_type': business.name,
          'question': 'product',
          'reply': raw,
          'language': session.language,
          'answers': <String, dynamic>{},
        },
      );
    } on ApiIssue catch (e) {
      if (e.status != 0 && e.status < 500) rethrow;
      // Preserve the original text as a conversation turn even when the
      // interpretation service cannot be reached. Ask each field explicitly.
      parsed = {};
    }
    if (!active || raw != input.text.trim() || selected != business) return;
    final draft = GuidedDraft.fromJson({'business': business.name});
    final uncertain = parsed['ambiguities'] as Map? ?? {};
    for (final item in uncertain.entries) {
      if (draft.definition(AnswerField.fromKey(item.key)) != null) {
        draft.ambiguities[item.key] = item.value;
      }
    }
    for (final fact in parsed['candidates'] as List? ?? []) {
      if (fact is! Map) continue;
      final q = draft.definition(AnswerField.fromKey(fact['field']));
      if (q == null ||
          q.field == AnswerField.title ||
          draft.ambiguities.containsKey(q.field.key) ||
          !q.accepts(fact['value'])) {
        continue;
      }
      draft.answers[q.field.key] = fact['value'];
    }
    draft.turns.add({'reply': raw});
    setState(() => preview = draft);
  }

  Future<void> start() async {
    final business = selected;
    if (business == null) return;
    final draft =
        preview ??
        GuidedDraft.fromJson({'business': business.name, 'answers': repeat});
    if (repeat != null) {
      final quantity = questionByField[AnswerField.quantity]!.direct(
        input.text,
        mayBeCompound: false,
      );
      if (quantity == null) throw const ApiIssue('intakeWholeQuantity', 422);
      draft.answers['quantity'] = quantity;
    }
    final answers = draft.answers;
    if (answers['product'] != null) {
      final proposed = [answers['product'], ?answers['buyer_name']].join(' · ');
      answers['title'] = proposed.runes.length <= 600
          ? proposed
          : answers['product'];
    }
    if (answers.isNotEmpty &&
        !draft.turns.any((turn) => turn['readback'] != null)) {
      draft.turns.add({
        'readback': [
          for (final item in answers.entries)
            {'field': item.key, 'value': item.value},
        ],
      });
    }
    final value = {'key': key, 'mode': 'guided', 'guided': draft.toJson()};
    await saving;
    if (!active) return;
    await store(value);
    if (active) widget.onStart(value);
  }

  Widget category() => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final b in Business.values)
        ChoiceChip(
          label: Text(t(businessLabels[b]!)),
          selected: selected == b,
          onSelected: busy
              ? null
              : (_) {
                  setState(() => selected = b);
                  if (widget.repeat == null) unawaited(saveMessage());
                },
        ),
    ],
  );

  Widget repeatPage() {
    final fields = repeat;
    return PageFrame(
      'startRepeat',
      StackList([
        if (fields != null) ...[
          Panel(
            StackList([
              subheading(context, 'intakeBuyerSection'),
              Text(
                fields['buyer_name'],
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(fields['buyer_email']),
              const Divider(),
              Row(
                children: [
                  ProductArt(
                    product: fields['product'],
                    unit: fields['unit'],
                    business: selected?.name,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: StackList([
                      subheading(context, 'product'),
                      Text(
                        fields['product'],
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ], gap: 4),
                  ),
                ],
              ),
            ], gap: 5),
          ),
          subheading(context, 'businessType'),
          category(),
          Semantics(
            container: true,
            child: TextField(
              controller: input,
              enabled: !busy,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: t('quantity'),
                suffixText: orderUnit(context, fields['unit'], plural: true),
              ),
            ),
          ),
          Text(t('startRepeatHint')),
          ...feedback,
          ActionButton(
            'startRepeatApply',
            Icons.arrow_forward,
            busy || selected == null ? null : () => act(start),
          ),
        ] else ...[
          ...feedback,
          if (!busy)
            ActionButton('retry', Icons.refresh, () => act(loadRepeat)),
        ],
      ]),
    );
  }

  Widget previewPage(GuidedDraft draft) => PageFrame(
    'voiceOrder',
    StackList([
      heading(context, 'intakeReadback'),
      Panel(
        StackList([
          Text(input.text.trim()),
          TextButton.icon(
            onPressed: busy
                ? null
                : () => setState(() {
                    preview = null;
                    error = null;
                  }),
            icon: const Icon(Icons.edit_outlined),
            label: Text(t('startVoiceEdit')),
          ),
        ]),
        color: KoottuColors.sky,
      ),
      if (draft.answers.isEmpty)
        Text(t('startVoiceNone'))
      else
        Panel(
          StackList([
            for (final q in draft.applicable.where(draft.answered))
              figure(
                context,
                t(q.label),
                formatValue(q, draft.answers[q.field.key]),
              ),
            if (draft.total case final total?)
              figure(context, t('intakeOrderTotal'), exactMoney(total)),
          ], gap: 2),
        ),
      ...feedback,
      ActionButton(
        'continueLabel',
        Icons.arrow_forward,
        busy ? null : () => act(start),
      ),
    ]),
  );

  String formatValue(IntakeQuestion q, Object value) {
    if (q.kind == AnswerKind.money && value is int) {
      return exactMoney(BigInt.from(value));
    }
    final label = q.quickReplies(selected!)[value];
    return label == null ? value.toString() : t(label);
  }

  Widget voicePage() => PageFrame(
    'voiceOrder',
    VoiceCapture(
      'order-opening',
      (spoken, _) async {
        if (!active || busy || preview != null) return;
        final raw = spoken.trim();
        final previous = input.text.trimRight();
        if (raw.isEmpty || previous == raw || previous.endsWith('\n$raw')) {
          return;
        }
        input.text = previous.isEmpty ? raw : '$previous\n$raw';
        input.selection = TextSelection.collapsed(offset: input.text.length);
        await saveMessage();
      },
      inline: (microphone, status, capturing) => StackList([
        heading(context, 'buyerRequest'),
        Text(
          t('startVoiceGuide'),
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        Panel(
          StackList([
            Text(
              '“${t(switch (selected) {
                Business.bags => 'startVoiceBag',
                Business.other => 'startVoiceOther',
                _ => 'startVoiceExample',
              })}”',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Center(
              child: IconButtonTheme(
                data: IconButtonThemeData(
                  style: IconButton.styleFrom(
                    iconSize: 38,
                    backgroundColor: Colors.white,
                    minimumSize: const Size.square(78),
                  ),
                ),
                child: IgnorePointer(ignoring: busy, child: microphone),
              ),
            ),
            if (!capturing) Text(t('recordVoice'), textAlign: TextAlign.center),
            ...status,
          ]),
          color: KoottuColors.sky,
        ),
        TextField(
          controller: input,
          maxLines: 5,
          minLines: 2,
          enabled: !busy && !capturing,
          onChanged: (_) => saveMessage(),
          decoration: InputDecoration(labelText: t('startVoiceMessage')),
        ),
        subheading(context, 'businessType'),
        category(),
        if (draftError != null) Notice(draftError!, error: true),
        ...feedback,
        ActionButton(
          'startVoiceFind',
          Icons.manage_search_rounded,
          busy || capturing || selected == null ? null : () => act(interpret),
        ),
      ]),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.repeat != null) return repeatPage();
    if (preview case final draft?) return previewPage(draft);
    return voicePage();
  }
}

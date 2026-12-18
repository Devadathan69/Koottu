import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/ui.dart';
import '../shared/forms.dart';
import 'voice.dart';
import 'guided_intake.dart';
import 'guided_questions.dart';
import 'intake_attachment.dart';
import 'order_starter.dart';

class Intake extends ConsumerWidget {
  final bool voiceFirst;
  final String? repeatOrder;
  const Intake({this.voiceFirst = false, this.repeatOrder, super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => _IntakeEntry(
    key: ValueKey((
      ref.watch(sessionProvider.select((s) => s.generation)),
      voiceFirst,
      repeatOrder,
    )),
    voiceFirst: voiceFirst,
    repeatOrder: repeatOrder,
  );
}

class _IntakeEntry extends ConsumerStatefulWidget {
  final bool voiceFirst;
  final String? repeatOrder;
  const _IntakeEntry({required this.voiceFirst, this.repeatOrder, super.key});
  @override
  ConsumerState<_IntakeEntry> createState() => _IntakeEntryState();
}

class _IntakeEntryState extends ConsumerState<_IntakeEntry> {
  late Future<Json> draft = ref.read(sessionProvider).draft('order');
  Json? manual;
  Json? started;
  bool resume = false;
  bool voicePicked = false;

  @override
  Widget build(BuildContext context) => FutureBuilder<Json>(
    future: draft,
    builder: (c, snapshot) {
      if (snapshot.hasError) {
        return PageFrame(
          'newOrder',
          StackList([
            Notice(humanError(c, snapshot.error), error: true),
            ActionButton(
              'retry',
              Icons.refresh,
              () => setState(
                () => draft = ref.read(sessionProvider).draft('order'),
              ),
            ),
          ]),
        );
      }
      if (!snapshot.hasData) {
        return const PageFrame('newOrder', LinearProgressIndicator());
      }
      final saved = manual ?? started ?? snapshot.requireData;
      final opening = saved['mode'] == 'opening';
      final repeat = widget.repeatOrder;
      final shortcut =
          voicePicked || !resume && (widget.voiceFirst || repeat != null);
      if (manual == null && started == null && (shortcut || opening)) {
        if (saved.isNotEmpty && (!opening || (repeat != null && !resume))) {
          // This includes submissions whose server acknowledgement was lost.
          // A shortcut must never replace an existing draft or its retry key.
          return PageFrame(
            'newOrder',
            StackList([
              heading(c, 'startDraftFound'),
              Text(tr(c, 'startDraftHint')),
              ActionButton(
                'startResume',
                Icons.edit_note_rounded,
                () => setState(() => resume = true),
              ),
            ]),
          );
        }
        return OrderStarter(
          repeat: resume ? null : repeat,
          saved: saved,
          onStart: (value) => setState(() => started = value),
        );
      }
      final useManual =
          saved['mode'] == 'manual' ||
          saved['order'] != null ||
          saved.isNotEmpty && saved['guided'] == null;
      return useManual
          ? _ManualIntake(saved)
          : GuidedIntake(
              saved,
              openManual: (value) => setState(() => manual = value),
              openVoice: () => setState(() => voicePicked = true),
            );
    },
  );
}

class _ManualIntake extends ConsumerStatefulWidget {
  final Json saved;
  const _ManualIntake(this.saved);
  @override
  ConsumerState<_ManualIntake> createState() => _ManualIntakeState();
}

class _ManualIntakeState extends ConsumerState<_ManualIntake> with ApiActions {
  final title = TextEditingController(), source = TextEditingController();
  String? media, order, appliedVoice;
  int version = 1;
  Json extracted = {};
  String key = uuid.v4();
  Json? pending, previewBase;
  late final Session api;
  late final int generation;
  bool get current => api.generation == generation;
  @override
  void initState() {
    super.initState();
    api = ref.read(sessionProvider);
    generation = api.generation;
    final s = widget.saved;
    title.text = s['title'] ?? '';
    source.text = s['source'] ?? '';
    media = s['media'];
    appliedVoice = s['applied_voice'];
    order = s['order'];
    version = s['version'] ?? 1;
    key = s['key'] ?? key;
    extracted = Map<String, dynamic>.from(s['extracted'] ?? {});
    previewBase = (s['preview_base'] as Map?)?.cast<String, dynamic>();
    pending = (s['manual_submission'] as Map?)?.cast<String, dynamic>();
  }

  Future<void> save() async {
    if (!current) return;
    final inputs = {
      'title': title.text,
      'source': source.text,
      'media': media,
      if (appliedVoice != null) 'applied_voice': appliedVoice,
      'key': key,
      'extracted': extracted,
      if (previewBase != null) 'preview_base': previewBase,
      'mode': 'manual',
      'manual_submission': pending,
    };
    final saved = await api.draft('order');
    if (!current) return;
    if (saved['key'] == key && order == null && saved['order'] != null) {
      order = saved['order'];
      version = saved['version'] ?? version;
    }
    await api.saveDraft('order', {
      ...inputs,
      'order': order,
      'version': version,
      if (widget.saved['guided'] != null) 'guided': widget.saved['guided'],
    });
  }

  @override
  void dispose() {
    title.dispose();
    source.dispose();
    super.dispose();
  }

  Future<void> create() async {
    final requestText = source.text;
    if (requestText.trim().isEmpty) throw const ApiIssue('required', 422);
    if (requestText.runes.length > 12000) {
      throw const ApiIssue('intakeSourceLimit', 422);
    }
    final r = await api.request(
      'POST',
      '/orders/intake/preview',
      body: {'source': requestText, 'language': api.language},
    );
    if (!mounted || !current || source.text != requestText) return;
    previewBase ??= extracted;
    extracted = {
      ...previewBase!,
      for (final entry in r.entries)
        if (entry.value != null) entry.key: entry.value,
    };
    await save();
  }

  // Changing the request invalidates machine suggestions, including after a
  // restart. Keep values entered manually or transferred from guided intake.
  void clearPreview() {
    if (previewBase == null) return;
    extracted = previewBase!;
    previewBase = null;
  }

  Future<void> appendVoice(String transcript, String id) async {
    if (!mounted || !current || pending != null || appliedVoice == id) return;
    setState(() {
      final written = source.text.trimRight();
      final spoken = transcript.trim();
      if (written != spoken && !written.endsWith('\n$spoken')) {
        source.text = written.isEmpty ? spoken : '$written\n$spoken';
        clearPreview();
      }
      // The API accepts one attachment. Preserve a photo or PDF selected by
      // the user and replace only a previous dictation's audio reference.
      if (media == null || media == appliedVoice) media = id;
      appliedVoice = id;
    });
    await save();
  }

  Future<void> submit() async {
    final submission = pending!;
    final data = Map<String, dynamic>.from(submission['data']);
    final queued = await api.queued(key);
    if (!mounted || !current) return;
    if (order == null && queued != null && queued['state'] != 'superseded') {
      await api.synchronize(retryFailed: queued['state'] == 'failed');
      if (!mounted || !current) return;
      final synced = await api.draft('order');
      if (!mounted || !current) return;
      if (synced['key'] != key) throw const ApiIssue('session_changed', 409);
      order = synced['order'];
      version = synced['version'] ?? version;
      if (order == null) {
        // Legacy draft uploads are immutable. Only a definite validation
        // rejection permits replacing one with the reviewed submission.
        final attempt = await api.queued(key);
        if (!mounted || !current) return;
        if (attempt == null || !await api.abandonRejectedDraft(key, attempt)) {
          throw ApiIssue(attempt?['reason'] ?? 'connection_unavailable', 0);
        }
        if (!mounted || !current) return;
      }
    }
    late Json result;
    try {
      if (order == null) {
        result = await api.request(
          'POST',
          '/orders',
          key: submission['key'],
          body: data,
        );
      } else {
        if (submission['patch_version'] == null) {
          submission['patch_version'] = version;
          await save();
        }
        if (!mounted || !current) return;
        final patched = await api.request(
          'PATCH',
          '/orders/$order/draft',
          key: submission['patch_key'],
          body: {
            'title': data['title'],
            'source': data['source'],
            'expected_version': submission['patch_version'],
          },
        );
        if (!mounted || !current) return;
        version = patched['version'];
        await save();
        if (!mounted || !current) return;
        result = await api.request(
          'POST',
          '/orders/$order/confirm-fields',
          key: submission['key'],
          body: {...(data['reviewed'] as Json), 'expected_version': version},
        );
      }
    } on ApiIssue catch (e) {
      if (mounted && current && e.status == 422) {
        pending = null;
        await save();
      }
      rethrow;
    }
    if (!current) return;
    final saved = await api.draft('order');
    if (!current) return;
    if (saved['key'] == key) {
      await api.clearDraft('order');
      if (current) await api.clearDraft('audio:order');
    }
    if (mounted && current) context.go('/orders/${result['id']}');
  }

  void validateDraft() {
    if (title.text.trim().isEmpty) throw const ApiIssue('title_required', 422);
    if (title.text.trim().runes.length > 600) {
      throw const ApiIssue('invalidValue', 422);
    }
    if (source.text.runes.length > 12000) {
      throw const ApiIssue('intakeSourceLimit', 422);
    }
  }

  Future<void> fields() async {
    final c = context;
    validateDraft();
    final savedUnit = extracted['unit']?.toString() ?? '';
    final unitText = orderUnit(
      c,
      savedUnit,
      plural: extracted['quantity'] != 1,
    );
    final f = await edit(c, 'reviewFields', [
      for (final field in {
        'buyer_name': 'buyerName',
        'buyer_email': 'intakeContact',
        'product': 'product',
      }.entries)
        Input(
          field.key,
          field.value,
          kind: field.key == 'buyer_email' ? 'buyerContact' : 'text',
          maxLength: field.key == 'buyer_email' ? 254 : 600,
          initial: extracted[field.key]?.toString() ?? '',
        ),
      Input(
        'quantity',
        'quantity',
        kind: 'int',
        min: 1,
        max: 10000000,
        initial: extracted['quantity']?.toString() ?? '',
      ),
      Input('unit', 'unit', initial: unitText, maxLength: 600),
      for (final field in {
        'unit_price_paise': 'unitPrice',
        'advance_paise': 'offeredAdvance',
      }.entries)
        Input(
          field.key,
          field.value,
          kind: 'money',
          min: field.key == 'advance_paise' ? 0 : 1,
          max: 1000000000000,
          required: field.key != 'advance_paise',
          initial: extracted[field.key] == null
              ? ''
              : (extracted[field.key] / 100).toString(),
        ),
      Input(
        'due',
        'due',
        kind: 'date',
        initial: extracted['due']?.toString() ?? '',
      ),
      for (final field in {
        'material': 'material',
        'dimensions': 'dimensions',
        'finish': 'finish',
        'criteria': 'criteria',
        'payment_terms': 'terms',
      }.entries)
        Input(
          field.key,
          field.value,
          maxLength: 600,
          initial: extracted[field.key]?.toString() ?? '',
        ),
      Input(
        'sample_required',
        'sampleRequired',
        kind: 'bool',
        initial: extracted['sample_required'] == null
            ? ''
            : (extracted['sample_required'] == true ? 'yes' : 'no'),
      ),
    ]);
    if (f == null || !c.mounted) return;
    // Preserve canonical codes (and custom units) when the translated field
    // was left untouched. Explicit edits can include local unit names.
    final entered = f['unit'] as String;
    f['unit'] = entered == unitText ? savedUnit : normalizeUnit(entered);
    extracted = f;
    previewBase = null;
    await save();
    if (!c.mounted) return;
    final summary =
        '${orderQuantity(c, f['quantity'], f['unit'])} · ${money(f['unit_price_paise'], Localizations.localeOf(c).languageCode)} · ${displayCalendarDay(c, f['due'])}\n${f['finish']}\n${f['payment_terms']}';
    final ok = await showDialog<bool>(
      context: c,
      builder: (d) => AlertDialog(
        title: Text(tr(d, 'confirmCritical')),
        content: SingleChildScrollView(
          child: StackList([Text(summary), ReadAloud(summary)]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text(tr(d, 'edit')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(tr(d, 'intakeConfirmCreate')),
          ),
        ],
      ),
    );
    if (ok != true || !c.mounted || !current) return;
    pending = {
      'key': uuid.v4(),
      'patch_key': uuid.v4(),
      'data': {
        'title': title.text,
        'source': source.text,
        'media_id': media,
        'reviewed': {'fields': f, 'critical_fields_reviewed': true},
      },
    };
    await save();
    await submit();
  }

  Future<void> attach() async {
    final uploaded = await attachOrderFile(api);
    if (uploaded == null || !mounted || !current) return;
    media = uploaded;
    await save();
  }

  @override
  Widget build(BuildContext c) => PageFrame(
    'newOrder',
    pending != null
        ? StackList([
            Notice(tr(c, 'intakePendingCreate')),
            ...feedback,
            ActionButton(
              'retry',
              Icons.refresh,
              busy ? null : () => act(submit),
            ),
          ])
        : StackList([
            heading(c, 'buyerRequest'),
            Text(tr(c, 'intakeHint')),
            TextField(
              controller: title,
              maxLength: 600,
              onChanged: (_) => save(),
              decoration: InputDecoration(labelText: tr(c, 'orderTitle')),
            ),
            VoiceCapture('order', appendVoice),
            TextField(
              controller: source,
              onChanged: (_) {
                if (previewBase != null) setState(clearPreview);
                save();
              },
              minLines: 3,
              maxLines: 6,
              decoration: InputDecoration(labelText: tr(c, 'message')),
            ),
            OutlinedButton.icon(
              onPressed: busy ? null : () => act(attach),
              icon: const Icon(Icons.attach_file),
              label: Text(tr(c, media == null ? 'attach' : 'attached')),
            ),
            ...feedback,
            if (order == null && widget.saved['mode'] != 'manual')
              ActionButton(
                'queueDraft',
                Icons.cloud_upload_outlined,
                busy
                    ? null
                    : () => act(() async {
                        validateDraft();
                        final stored = await api.draft('order');
                        if (!c.mounted || !current) return;
                        if (stored['key'] == key && stored['order'] != null) {
                          order = stored['order'];
                          version = stored['version'];
                          return;
                        }
                        await save();
                        if (!c.mounted || !current) return;
                        await api.enqueueDraft(key, {
                          'title': title.text,
                          'source': source.text,
                          'media_id': media,
                        });
                        if (!c.mounted || !current) return;
                        await api.synchronize();
                        if (!c.mounted || !current) return;
                        final saved = await api.draft('order');
                        if (!c.mounted || !current || saved['key'] != key) {
                          return;
                        }
                        order = saved['order'];
                        version = saved['version'] ?? version;
                        if (c.mounted) c.push('/sync');
                      }),
              ),
            ActionButton(
              'manualEntry',
              Icons.edit_note,
              busy ? null : () => act(fields),
            ),
            if (extracted.isNotEmpty) ...[
              for (final question in extracted['questions'] as List? ?? [])
                Text(question.toString()),
              Panel(
                StackList([
                  subheading(c, 'reviewFields'),
                  figure(c, tr(c, 'quantity'), extracted['quantity']),
                  figure(
                    c,
                    tr(c, 'unitPrice'),
                    money(
                      extracted['unit_price_paise'],
                      Localizations.localeOf(c).languageCode,
                    ),
                  ),
                  Text(tr(c, 'reviewHint')),
                ]),
                color: KoottuColors.lavender,
              ),
              ActionButton(
                'reviewFields',
                Icons.fact_check_outlined,
                busy ? null : () => act(fields),
              ),
            ],
            ActionButton(
              extracted.isEmpty ? 'extract' : 'refreshDraft',
              Icons.text_snippet_outlined,
              busy ? null : () => act(create),
              color: KoottuColors.voice,
            ),
            Text(
              tr(c, 'savedLocally'),
              style: const TextStyle(color: KoottuColors.muted, fontSize: 13),
            ),
          ]),
  );
}

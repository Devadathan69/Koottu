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
import 'intake_attachment.dart';

class Intake extends ConsumerWidget {
  const Intake({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => _IntakeEntry(
    key: ValueKey(ref.watch(sessionProvider.select((s) => s.generation))),
  );
}

class _IntakeEntry extends ConsumerStatefulWidget {
  const _IntakeEntry({super.key});
  @override
  ConsumerState<_IntakeEntry> createState() => _IntakeEntryState();
}

class _IntakeEntryState extends ConsumerState<_IntakeEntry> {
  late Future<Json> draft = ref.read(sessionProvider).draft('order');
  Json? manual;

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
      final saved = manual ?? snapshot.requireData;
      final useManual =
          saved['mode'] == 'manual' ||
          saved['order'] != null ||
          saved.isNotEmpty && saved['guided'] == null;
      return useManual
          ? _ManualIntake(saved)
          : GuidedIntake(
              saved,
              openManual: (value) => setState(() => manual = value),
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
  String? media, order;
  int version = 1;
  Json extracted = {};
  String key = uuid.v4();
  Json? pending;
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
    order = s['order'];
    version = s['version'] ?? 1;
    key = s['key'] ?? key;
    extracted = Map<String, dynamic>.from(s['extracted'] ?? {});
    pending = (s['manual_submission'] as Map?)?.cast<String, dynamic>();
  }

  Future<void> save() async {
    if (!current) return;
    final inputs = {
      'title': title.text,
      'source': source.text,
      'media': media,
      'key': key,
      'extracted': extracted,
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
    final r = await api.request(
      'POST',
      '/orders/intake/preview',
      body: {'source': source.text, 'language': api.language},
    );
    if (!mounted || !current) return;
    extracted = {
      ...extracted,
      for (final entry in r.entries)
        if (entry.value != null) entry.key: entry.value,
    };
    await save();
  }

  Future<void> submit() async {
    final submission = pending!;
    final data = Map<String, dynamic>.from(submission['data']);
    final queued = await api.queued(key);
    if (!mounted || !current) return;
    if (order == null && queued != null) {
      await api.synchronize();
      final synced = await api.draft('order');
      if (!mounted || !current) return;
      order = synced['order'];
      version = synced['version'] ?? version;
      if (order == null) throw const ApiIssue('connection_unavailable', 0);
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

  Future<void> fields() async {
    final c = context;
    if (title.text.trim().isEmpty) throw const ApiIssue('title_required', 422);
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
          initial: extracted[field.key]?.toString() ?? '',
        ),
      Input(
        'quantity',
        'quantity',
        kind: 'int',
        initial: extracted['quantity']?.toString() ?? '',
      ),
      Input('unit', 'unit', initial: extracted['unit']?.toString() ?? ''),
      for (final field in {
        'unit_price_paise': 'unitPrice',
        'advance_paise': 'offeredAdvance',
      }.entries)
        Input(
          field.key,
          field.value,
          kind: 'money',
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
    extracted = {...extracted, ...f};
    await save();
    if (!c.mounted) return;
    final summary =
        '${f['quantity']} ${f['unit']} · ${money(f['unit_price_paise'])} · ${f['due']}\n${f['finish']}\n${f['payment_terms']}';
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
              onChanged: (_) => save(),
              decoration: InputDecoration(labelText: tr(c, 'orderTitle')),
            ),
            VoiceCapture('order', (text, id) {
              setState(() {
                source.text = text;
                media = id;
              });
              save();
            }),
            TextField(
              controller: source,
              onChanged: (_) => save(),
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
                        if (title.text.trim().isEmpty) {
                          throw const ApiIssue('title_required', 422);
                        }
                        final stored = await api.draft('order');
                        if (stored['key'] == key && stored['order'] != null) {
                          order = stored['order'];
                          version = stored['version'];
                          return;
                        }
                        await save();
                        await api.enqueueDraft(key, {
                          'title': title.text,
                          'source': source.text,
                          'media_id': media,
                        });
                        await api.synchronize();
                        final saved = await api.draft('order');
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
                    money(extracted['unit_price_paise']),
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

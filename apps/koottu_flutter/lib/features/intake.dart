import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/ui.dart';
import '../shared/forms.dart';
import 'voice.dart';

class Intake extends ConsumerStatefulWidget {
  const Intake({super.key});
  @override
  ConsumerState<Intake> createState() => _IntakeState();
}

class _IntakeState extends ConsumerState<Intake> with ApiActions {
  final title = TextEditingController(), source = TextEditingController();
  String? media, order;
  int version = 1;
  Json extracted = {};
  String key = uuid.v4();
  bool loaded = false;
  Session get api => ref.read(sessionProvider);
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final s = await api.draft('order');
    if (!mounted) return;
    title.text = s['title'] ?? '';
    source.text = s['source'] ?? '';
    media = s['media'];
    order = s['order'];
    version = s['version'] ?? 1;
    key = s['key'] ?? key;
    extracted = Map<String, dynamic>.from(s['extracted'] ?? {});
    setState(() => loaded = true);
  }

  Future<void> save() async {
    final saved = await api.draft('order');
    if (saved['key'] == key && order == null && saved['order'] != null) {
      order = saved['order'];
      version = saved['version'] ?? version;
    }
    await api.saveDraft('order', {
      'title': title.text,
      'source': source.text,
      'media': media,
      'order': order,
      'version': version,
      'key': key,
      'extracted': extracted,
    });
  }

  @override
  void dispose() {
    title.dispose();
    source.dispose();
    super.dispose();
  }

  Future<void> persistDraft() async {
    if (title.text.trim().isEmpty) {
      throw const ApiIssue('title_required', 422);
    }
    await save();
    if (order == null) {
      final queued = await api.queued(key);
      if (queued != null) {
        await api.synchronize();
        final saved = await api.draft('order');
        order = saved['order'] ?? (await api.queued(key))?['order'];
        version = saved['version'] ?? version;
        if (order == null) {
          throw ApiIssue(
            (await api.queued(key))?['reason'] ?? 'connection_unavailable',
            0,
          );
        }
      }
    }
    if (order == null) {
      final r = await api.request(
        'POST',
        '/orders',
        body: {'title': title.text, 'source': source.text, 'media_id': media},
        key: key,
      );
      order = r['id'];
      version = r['version'];
      await save();
    } else {
      final r = await api.request(
        'PATCH',
        '/orders/$order/draft',
        body: {
          'title': title.text,
          'source': source.text,
          'expected_version': version,
        },
      );
      version = r['version'];
      await save();
    }
  }

  Future<void> create() async {
    await persistDraft();
    final r = await api.request(
      'POST',
      '/orders/$order/extract',
      body: {'expected_version': version, 'language': api.language},
    );
    version = r['version'];
    extracted = r;
    await save();
  }

  Future<void> fields() async {
    final c = context;
    final f = await edit(c, 'reviewFields', [
      for (final field in {
        'buyer_name': 'buyerName',
        'buyer_email': 'verifiedContact',
        'product': 'product',
      }.entries)
        Input(
          field.key,
          field.value,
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
            child: Text(tr(d, 'confirm')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await api.request(
      'POST',
      '/orders/$order/confirm-fields',
      body: {
        'expected_version': version,
        'fields': f,
        'critical_fields_reviewed': true,
      },
    );
    await api.clearDraft('order');
    await api.clearDraft('audio:order');
    if (c.mounted) c.go('/orders/$order');
  }

  Future<void> attach() async {
    final r = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['png', 'jpg', 'jpeg', 'pdf'],
      withData: true,
    );
    if (r == null) return;
    final file = r.files.single;
    final raw = file.bytes;
    if (raw == null || raw.length > 5 * 1024 * 1024) {
      throw const ApiIssue('invalid_media', 422);
    }
    final v = await api.upload(
      raw,
      {'png': 'image/png', 'pdf': 'application/pdf'}[file.extension
              ?.toLowerCase()] ??
          'image/jpeg',
    );
    media = v['id'];
    await save();
  }

  @override
  Widget build(BuildContext c) => PageFrame(
    'newOrder',
    loaded
        ? StackList([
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
            if (order == null)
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
              busy
                  ? null
                  : () => act(() async {
                      await persistDraft();
                      if (mounted) await fields();
                    }),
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
          ])
        : const LinearProgressIndicator(),
  );
}

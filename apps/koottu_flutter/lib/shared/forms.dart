import 'dart:convert';
import 'package:flutter/material.dart';
import '../core/language.dart';
import '../core/phone.dart';
import '../core/session.dart';
import 'ui.dart';

class Input {
  final String key, label, initial, kind;
  final bool required;
  final int? maxLength;
  final Map<String, String> choices;
  final List<String> suggestions;
  const Input(
    this.key,
    this.label, {
    this.initial = '',
    this.kind = 'text',
    this.required = true,
    this.maxLength,
    this.choices = const {},
    this.suggestions = const [],
  });
}

Future<Json?> edit(
  BuildContext c,
  String title,
  List<Input> fields, {
  String submit = 'continueLabel',
}) =>
    showDialog<Json>(context: c, builder: (_) => _Form(title, fields, submit));

class _Form extends StatefulWidget {
  final String title, submit;
  final List<Input> fields;
  const _Form(this.title, this.fields, this.submit);
  @override
  State<_Form> createState() => _FormState();
}

class _FormState extends State<_Form> {
  final form = GlobalKey<FormState>();
  late final controllers = {
    for (final f in widget.fields)
      f.key: TextEditingController(text: f.initial),
  };
  @override
  void dispose() {
    for (final c in controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void save() {
    if (!form.currentState!.validate()) return;
    final result = <String, dynamic>{};
    for (final f in widget.fields) {
      final v = controllers[f.key]!.text.trim();
      if (v.isEmpty) {
        result[f.key] = null;
        continue;
      }
      result[f.key] = switch (f.kind) {
        'multi' => List<String>.from(jsonDecode(v)),
        'money' => parsePaise(v),
        'int' => int.parse(normalizeDigits(v)),
        'bool' => v == 'yes',
        'buyerContact' => normalizeBuyerContact(v),
        _ => v,
      };
    }
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext c) => AlertDialog(
    title: Text(tr(c, widget.title)),
    content: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 470),
      child: Form(
        key: form,
        child: SingleChildScrollView(
          child: StackList([
            for (final f in widget.fields)
              if (f.kind == 'multi')
                FormField<List<String>>(
                  initialValue: const [],
                  validator: (v) => f.required && (v == null || v.isEmpty)
                      ? tr(c, 'required')
                      : null,
                  builder: (field) {
                    final selected = field.value ?? [];
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(tr(c, f.label)),
                        for (final e in f.choices.entries)
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(e.value),
                            value: selected.contains(e.key),
                            onChanged: (on) {
                              final changed = [...selected];
                              if (on == true) {
                                changed.add(e.key);
                              } else {
                                changed.remove(e.key);
                              }
                              field.didChange(changed);
                              controllers[f.key]!.text = jsonEncode(changed);
                            },
                          ),
                        if (field.hasError)
                          Text(
                            field.errorText!,
                            style: TextStyle(
                              color: Theme.of(c).colorScheme.error,
                            ),
                          ),
                      ],
                    );
                  },
                )
              else if (f.choices.isNotEmpty || f.kind == 'bool')
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: f.initial.isEmpty ? null : f.initial,
                  decoration: InputDecoration(labelText: tr(c, f.label)),
                  items:
                      (f.kind == 'bool'
                              ? {'yes': tr(c, 'yes'), 'no': tr(c, 'no')}
                              : f.choices)
                          .entries
                          .map(
                            (e) => DropdownMenuItem(
                              value: e.key,
                              child: Text(e.value),
                            ),
                          )
                          .toList(),
                  onChanged: (v) => controllers[f.key]!.text = v ?? '',
                  validator: (v) =>
                      f.required && v == null ? tr(c, 'required') : null,
                )
              else ...[
                TextFormField(
                  controller: controllers[f.key],
                  maxLines: f.kind == 'long' ? 3 : 1,
                  maxLength: f.maxLength,
                  decoration: InputDecoration(
                    labelText: tr(c, f.label),
                    helperText: switch (f.kind) {
                      'date' => 'YYYY-MM-DD',
                      'buyerContact' => tr(c, 'intakeContactHint'),
                      _ => null,
                    },
                    helperMaxLines: 4,
                    errorMaxLines: 4,
                  ),
                  keyboardType: switch (f.kind) {
                    'email' || 'buyerContact' => TextInputType.emailAddress,
                    'money' || 'int' => const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    _ => null,
                  },
                  validator: (raw) {
                    final v = raw?.trim() ?? '';
                    if (v.isEmpty) return f.required ? tr(c, 'required') : null;
                    if (f.kind == 'buyerContact' &&
                        normalizeBuyerContact(v) == null) {
                      return tr(c, 'intakeInvalidContact');
                    }
                    final limit = f.maxLength;
                    if (limit != null && v.runes.length > limit) {
                      return tr(c, 'invalidValue');
                    }
                    final date = DateTime.tryParse(v);
                    if (f.kind == 'date' &&
                        (date == null ||
                            date.toIso8601String().split('T')[0] != v)) {
                      return tr(c, 'invalidValue');
                    }
                    if (f.kind == 'money' && parsePaise(v) == null ||
                        f.kind == 'int' &&
                            int.tryParse(normalizeDigits(v)) == null) {
                      return tr(c, 'invalidValue');
                    }
                    if (f.kind == 'email' &&
                        !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(v)) {
                      return tr(c, 'invalidValue');
                    }
                    return null;
                  },
                ),
                if (f.suggestions.isNotEmpty)
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final suggestion in f.suggestions)
                        ActionChip(
                          label: Text(suggestion),
                          onPressed: () =>
                              controllers[f.key]!.value = TextEditingValue(
                                text: suggestion,
                                selection: TextSelection.collapsed(
                                  offset: suggestion.length,
                                ),
                              ),
                        ),
                    ],
                  ),
              ],
          ]),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(c),
        child: Text(tr(c, 'cancel')),
      ),
      FilledButton(onPressed: save, child: Text(tr(c, widget.submit))),
    ],
  );
}

// Store the same contact as verified sign-in. Never prepend +91 to an email
// or to an existing buyer's explicit international E.164 number.
String? normalizeBuyerContact(String raw) {
  final value = raw.trim();
  if (value.length > 254) return null;
  if (value.contains('@')) {
    return RegExp(r'^[^\s@,;]+@[^\s@,;]+\.[^\s@,;]+$').hasMatch(value)
        ? value.toLowerCase()
        : null;
  }
  final number = normalizeDigits(value);
  if (number.startsWith('+') && !number.startsWith('+91')) {
    return RegExp(r'^\+[1-9][0-9]{7,14}$').hasMatch(number) ? number : null;
  }
  if (!RegExp(r'^[+(0-9][0-9() \t\u00a0-]*[0-9)]$').hasMatch(number)) {
    return null;
  }
  try {
    return normalizeMobile(number);
  } on ApiIssue {
    return null;
  }
}

String normalizeDigits(String input) => String.fromCharCodes(
  input.runes.map((code) {
    if (code >= 0x0966 && code <= 0x096f) return 48 + code - 0x0966;
    if (code >= 0x0d66 && code <= 0x0d6f) return 48 + code - 0x0d66;
    return code;
  }),
);

int? parsePaise(String input) {
  final value = normalizeDigits(
    input.trim(),
  ).replaceFirst(RegExp(r'^₹\s*'), '');
  final valid = RegExp(
    r'^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{2})*,[0-9]{3})(?:\.[0-9]{1,2})?$',
  );
  if (!valid.hasMatch(value)) return null;
  final parts = value.replaceAll(',', '').split('.');
  final rupees = int.tryParse(parts.first);
  if (rupees == null || rupees > 10000000000) return null;
  return rupees * 100 +
      (parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0')));
}

mixin ApiActions<T extends StatefulWidget> on State<T> {
  int epoch = 0;
  bool busy = false;
  String? error;
  Future<void> act(Future<void> Function() fn) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await fn();
      if (mounted) setState(() => epoch++);
    } catch (e) {
      if (mounted) setState(() => error = humanError(context, e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  List<Widget> get feedback => [
    if (busy) const LinearProgressIndicator(),
    if (error != null) Notice(error!, error: true),
  ];
}

bool canReviewPayment(Json payment) =>
    payment['method'] != 'sandbox' &&
    const {
      'proposed',
      'approved',
      'initiated',
      'unknown',
    }.contains(payment['status']);

Future<void> reviewPayment(BuildContext c, Session api, Json payment) async {
  final generation = api.generation;
  final own = payment['member_id'] == api.person;
  final f = await edit(c, 'reviewEvidence', [
    Input(
      'outcome',
      'decision',
      choices: {'confirmed': tr(c, 'acknowledge'), 'failed': tr(c, 'failed')},
    ),
    Input(
      'basis',
      'verificationBasis',
      choices: {
        if (own) 'recipient': tr(c, 'recipient'),
        if (['bank', 'upi'].contains(payment['method']))
          'bank_statement': tr(c, 'bankStatement'),
        if (payment['method'] == 'cash') 'cash_witness': tr(c, 'cashWitness'),
      },
    ),
    const Input('evidence', 'evidence'),
  ]);
  if (f == null || !c.mounted) return;
  if (!await confirmDialog(c, 'reviewEvidence', tr(c, 'reviewEvidenceHint'))) {
    return;
  }
  if (!c.mounted || generation != api.generation) return;
  await api.request(
    'POST',
    '/payments/${payment['id']}/record-evidence',
    body: {...f, 'reviewed': true},
  );
}

Future<void> assistantTool(BuildContext c, Session api, String? order) async {
  final message = await edit(c, 'askAgent', [
    const Input('message', 'message', kind: 'long'),
  ]);
  if (message == null) return;
  final proposal = await api.request(
    'POST',
    '/agent/interpret',
    body: {...message, 'language': api.language, 'subject_id': order},
  );
  if (!c.mounted) return;
  if (proposal['status'] == 'clarification') {
    await showDialog<void>(
      context: c,
      builder: (d) => AlertDialog(
        content: Text(proposal['question']),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text(tr(d, 'done')),
          ),
        ],
      ),
    );
    return;
  }
  final args = const JsonEncoder.withIndent(
    '  ',
  ).convert(proposal['arguments']);
  if (!await confirmDialog(c, 'confirm', "${tr(c, proposal['tool'])}\n$args")) {
    return;
  }
  final result = await api.request(
    'POST',
    '/agent/actions',
    body: {
      'tool': proposal['tool'],
      'subject_id': proposal['subject_id'],
      'arguments': proposal['arguments'],
    },
  );
  if (c.mounted) {
    await showDialog<void>(
      context: c,
      builder: (d) => AlertDialog(
        title: Text(tr(d, 'done')),
        content: SingleChildScrollView(
          child: SelectableText(
            const JsonEncoder.withIndent('  ').convert(result['result']),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text(tr(d, 'done')),
          ),
        ],
      ),
    );
  }
}

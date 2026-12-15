import 'dart:convert';
import 'package:flutter/material.dart';
import '../core/language.dart';
import '../core/phone.dart';
import '../core/session.dart';
import 'ui.dart';

class Input {
  final String key, label, initial, kind;
  final bool required;
  final int? maxLength, min, max;
  final Map<String, String> choices;
  final List<String> suggestions;
  final String? Function(Map<String, String>)? check;
  const Input(
    this.key,
    this.label, {
    this.initial = '',
    this.kind = 'text',
    this.required = true,
    this.maxLength,
    this.min,
    this.max,
    this.choices = const {},
    this.suggestions = const [],
    this.check,
  });
}

Future<Json?> edit(
  BuildContext c,
  String title,
  List<Input> fields, {
  String submit = 'continueLabel',
  String? detail,
}) => showDialog<Json>(
  context: c,
  builder: (_) => _Form(title, fields, submit, detail),
);

class _Form extends StatefulWidget {
  final String title, submit;
  final List<Input> fields;
  final String? detail;
  const _Form(this.title, this.fields, this.submit, this.detail);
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
        'int' => parseWhole(v, signed: (f.min ?? 0) < 0),
        'date' || 'consumption' || 'percent' => normalizeDigits(v),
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
            if (widget.detail != null) Text(widget.detail!),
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
                    'int' => TextInputType.numberWithOptions(
                      signed: (f.min ?? 0) < 0,
                    ),
                    'money' || 'consumption' || 'percent' =>
                      const TextInputType.numberWithOptions(decimal: true),
                    _ => null,
                  },
                  validator: (raw) {
                    final v = raw?.trim() ?? '';
                    final error = f.check?.call({
                      for (final entry in controllers.entries)
                        entry.key: entry.value.text.trim(),
                    });
                    if (error != null) return tr(c, error);
                    if (v.isEmpty) return f.required ? tr(c, 'required') : null;
                    if (f.kind == 'buyerContact' &&
                        normalizeBuyerContact(v) == null) {
                      return tr(c, 'intakeInvalidContact');
                    }
                    final limit = f.maxLength;
                    if (limit != null && v.runes.length > limit) {
                      return tr(c, 'invalidValue');
                    }
                    if (f.kind == 'date' && !validCalendarDay(v)) {
                      return tr(c, 'invalidValue');
                    }
                    if (f.kind == 'int' || f.kind == 'money') {
                      final number = f.kind == 'money'
                          ? parsePaise(v)
                          : parseWhole(v, signed: (f.min ?? 0) < 0);
                      if (number == null ||
                          number < (f.min ?? 0) ||
                          f.max != null && number > f.max!) {
                        return tr(c, 'invalidValue');
                      }
                    }
                    if (f.kind == 'consumption' && !validConsumption(v)) {
                      return tr(c, 'invalidValue');
                    }
                    if (f.kind == 'percent' && !validWastePercent(v)) {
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

int? parseWhole(String input, {bool signed = false}) {
  final value = normalizeDigits(input.trim());
  if (!(signed ? RegExp(r'^[+-]?[0-9]+$') : RegExp(r'^[0-9]+$')).hasMatch(
    value,
  )) {
    return null;
  }
  final result = int.tryParse(value, radix: 10);
  // All integer inputs also cross the web client's JavaScript number boundary.
  return result != null &&
          result >= -9007199254740991 &&
          result <= 9007199254740991
      ? result
      : null;
}

bool validCalendarDay(String input) {
  final value = normalizeDigits(input);
  return RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2}$').hasMatch(value) &&
      !value.startsWith('0000-') &&
      DateTime.tryParse(value)?.toIso8601String().split('T').first == value;
}

bool validConsumption(String input) {
  final value = normalizeDigits(input);
  return RegExp(
        r'^(?:[0-9]{1,8}(?:\.[0-9]{1,4})?|\.[0-9]{1,4})$',
      ).hasMatch(value) &&
      RegExp('[1-9]').hasMatch(value);
}

bool validWastePercent(String input) {
  final value = normalizeDigits(input);
  return RegExp(r'^(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)$').hasMatch(value) &&
      (double.tryParse(value) ?? double.infinity) <= 100;
}

int? parsePaise(String input) {
  final value = normalizeDigits(
    input.trim(),
  ).replaceFirst(RegExp(r'^₹\s*'), '');
  final valid = RegExp(
    r'^(?:[0-9]+|[0-9]{1,2}(?:,[0-9]{2})*,[0-9]{3}|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]{1,2})?$',
  );
  if (!valid.hasMatch(value)) return null;
  final parts = value.replaceAll(',', '').split('.');
  final rupees = int.tryParse(parts.first);
  if (rupees == null || rupees > 10000000000) return null;
  final amount =
      rupees * 100 +
      (parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0')));
  return amount <= 1000000000000 ? amount : null;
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

List<String> verificationOptions(
  Json payment,
  String userId, {
  required bool demo,
}) {
  final own = payment['member_id'] == userId;
  final reported = payment['reported_by'] == userId;
  // The payout history contains only member payments, so older API
  // projections omit direction. They still carry the recipient ID.
  if (!demo &&
      reported &&
      (payment['member_id'] != null ||
          payment['direction'] == 'member_payment')) {
    return [];
  }
  return [
    if (own) 'recipient',
    if (['bank', 'upi'].contains(payment['method'])) 'bank_statement',
    if (payment['method'] == 'cash' && (!reported || demo)) 'cash_witness',
    if (demo && !own && !['bank', 'upi', 'cash'].contains(payment['method']))
      'confirmed',
  ];
}

Future<void> reviewPayment(BuildContext c, Session api, Json payment) async {
  final generation = api.generation;
  final options = verificationOptions(payment, api.person, demo: api.demo);
  final summary = [
    if (payment['direction'] != null) tr(c, payment['direction']),
    money(payment['amount_paise'], api.language),
    if (payment['method'] != null) tr(c, payment['method']),
    if (payment['paid_on'] != null) payment['paid_on'],
    if (payment['evidence'] != null) payment['evidence'],
  ].join(' · ');
  const labels = {
    'recipient': 'recipient',
    'bank_statement': 'bankStatement',
    'cash_witness': 'cashWitness',
    'confirmed': 'acknowledge',
    'failed': 'failed',
  };
  final f = await edit(
    c,
    'reviewEvidence',
    [
      Input(
        'basis',
        'verificationBasis',
        choices: {
          for (final key in [...options, 'failed']) key: tr(c, labels[key]!),
        },
      ),
      const Input('evidence', 'evidence', maxLength: 400),
    ],
    detail: [
      summary,
      if (options.isEmpty) tr(c, 'paymentNeedsReviewer'),
    ].join('\n'),
  );
  if (f == null || !c.mounted || generation != api.generation) return;
  final choice = f['basis'];
  final outcome = choice == 'failed' ? 'failed' : 'confirmed';
  if (!await confirmDialog(
    c,
    'reviewEvidence',
    [
      summary,
      tr(c, outcome),
      if (choice != 'failed') tr(c, labels[choice]!),
      f['evidence'],
      tr(c, 'reviewEvidenceHint'),
    ].join('\n'),
  )) {
    return;
  }
  if (!c.mounted || generation != api.generation) return;
  await api.request(
    'POST',
    '/payments/${payment['id']}/record-evidence',
    body: {
      'evidence': f['evidence'],
      'outcome': outcome,
      if (choice != 'failed' && choice != 'confirmed') 'basis': choice,
      'reviewed': true,
    },
  );
}

Future<void> assistantTool(BuildContext c, Session api, String? order) async {
  final generation = api.generation;
  final message = await edit(c, 'askAgent', [
    const Input('message', 'message', kind: 'long'),
  ]);
  if (message == null || !c.mounted || generation != api.generation) return;
  final proposal = await api.request(
    'POST',
    '/agent/interpret',
    body: {...message, 'language': api.language, 'subject_id': order},
  );
  if (!c.mounted || generation != api.generation) return;
  if (proposal['status'] == 'clarification') {
    await showDialog<void>(
      context: c,
      builder: (d) => AlertDialog(
        content: SingleChildScrollView(child: Text(proposal['question'])),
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
  if (!c.mounted || generation != api.generation) return;
  final result = await api.request(
    'POST',
    '/agent/actions',
    body: {
      'tool': proposal['tool'],
      'subject_id': proposal['subject_id'],
      'arguments': proposal['arguments'],
    },
  );
  if (c.mounted && generation == api.generation) {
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

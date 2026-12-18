import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'voice.dart';

/// Accepted units are an inspection result. A successful upload only submits
/// units for that inspection. A queued request might already be on the server.
class WorkCounts {
  final int total, reported, local, rejected, blocked;
  final int? accepted;
  final bool uploading, canRetry, needsRefresh;
  final int ready;

  int get remaining => math.max(0, total - reported - local);
  int get awaiting => accepted == null ? 0 : math.max(0, reported - accepted!);
  bool get complete => accepted == total;
  bool get hasQueue => local > 0 || blocked > 0 || needsRefresh;

  const WorkCounts._(
    this.total,
    this.reported,
    this.local,
    this.accepted,
    this.rejected,
    this.blocked,
    this.uploading,
    this.canRetry,
    this.needsRefresh,
    this.ready,
  );

  factory WorkCounts(Json job, Iterable<Json> queue) {
    final total = job['quantity'] as int;
    final serverIds = job['report_event_ids'] as List?;
    final seen = serverIds?.toSet() ?? <dynamic>{};
    int sent = job['reported'] as int, local = 0, blocked = 0;
    bool uploading = false, retry = false, refresh = false;
    for (final item in queue) {
      final e = item['progress'];
      if (e is! Json ||
          e['assignment_id'] != job['id'] ||
          e['revision'] != job['revision'] ||
          item['batch_id'] != job['batch_id'] ||
          e['event_id'] is! String ||
          !seen.add(e['event_id'])) {
        continue;
      }
      final delta = e['delta'];
      if (delta is! int || delta < 1 || delta > total) {
        refresh = true;
        continue;
      }
      // Old caches lack the event IDs needed to reconcile lost receipts.
      if (serverIds == null) {
        refresh = true;
        continue;
      }
      switch (item['state']) {
        case 'synced':
          sent += delta;
        case 'queued':
        case 'uploading':
          local += delta;
          uploading = uploading || item['state'] == 'uploading';
          retry = true;
        case 'failed':
          // Ambiguous server failures must be retried with their original key.
          blocked += delta;
          retry = true;
          refresh = true;
        case 'conflict':
          // Definite rejection. Do not reserve units for a fresh, corrected entry.
          blocked += delta;
      }
    }
    final unseen = sent - (job['reported'] as int) + local;
    final limit = job['predecessor_remaining'] as int? ?? total;
    return WorkCounts._(
      total,
      sent,
      local,
      job['inspected_accepted'] as int?,
      job['inspected_rejected'] as int? ?? 0,
      blocked,
      uploading,
      retry,
      refresh,
      math.max(0, math.min(total - sent - local, limit - unseen)),
    );
  }

  // Two assignments of the same task can draw from the same approved work.
  // Parallel tasks draw independently. Never share the limit across batches.
  static Map<String, WorkCounts> forJobs(List<Json> jobs, List<Json> queue) {
    final events = <String, List<Json>>{};
    for (final item in queue) {
      final id = item['progress']?['assignment_id'];
      if (id is String) (events[id] ??= []).add(item);
    }
    final result = <String, WorkCounts>{};
    final reserved = <(String, String), int>{};
    for (final job in jobs) {
      final id = job['id'] as String;
      final count = result[id] = WorkCounts(job, events[id] ?? const []);
      final batch = job['batch_id'];
      if (batch is! String) continue;
      final key = (batch, job['operation'] as String);
      final unseen = count.reported - (job['reported'] as int) + count.local;
      reserved[key] = (reserved[key] ?? 0) + unseen;
    }
    for (final job in jobs) {
      final limit = job['predecessor_remaining'];
      if (limit is! int) continue;
      final key = (job['batch_id'], job['operation']);
      final ready = math.max(0, limit - (reserved[key] ?? 0));
      final c = result[job['id']]!;
      if (ready < c.ready) {
        result[job['id']] = WorkCounts._(
          c.total,
          c.reported,
          c.local,
          c.accepted,
          c.rejected,
          c.blocked,
          c.uploading,
          c.canRetry,
          c.needsRefresh,
          ready,
        );
      }
    }
    return result;
  }

  String readyLabel(BuildContext c, String? unit) => ready == 0
      ? tr(c, 'offerWait')
      : tr(
          c,
          'offerReady',
        ).replaceAll('{quantity}', orderQuantity(c, ready, unit));
}

/// Recognize one clear positive count. Time, money, fractions, corrections
/// and unfinished work need a typed count instead of a risky guess.
String? progressCount(String speech) {
  final text = normalizeDigits(speech);
  if (RegExp(
    r'\b(?:not|no|never|minus|remaining|left|rupees?|hours?|minutes?|rs|pending|instead|wrong)\b'
    r'|ഇല്ല|അല്ല|ബാക്കി|രൂപ|മണി|നിമിഷ|ചെയ്തില്ല|മൈനസ്|തിരുത്ത|नहीं|बाकी|रुप|घंट|मिनट'
    r'|இல்லை|வில்லை|அல்ல|முடியாத|மீத|மிச்ச|பாக்கி|இன்னும்|வேண்ட|வேணும்|தவறு|மைனஸ்'
    r'|ரூ|மணி|நிமிட|நிமிஷ|சதவீத|அரை|பாதி|ஆயிர'
    r'|ಇಲ್ಲ|ಿಲ್ಲ|ಅಲ್ಲ|ಆಗದ|ಬಾಕಿ|ಉಳಿದ|ಇನ್ನೂ|ಬೇಕ|ತಪ್ಪು|ಮೈನಸ್'
    r'|ರೂ|ಗಂಟೆ|ನಿಮಿಷ|ಶೇಕಡ|ಅರ್ಧ|ಸಾವಿರ'
    r'|లేదు|కాదు|కాని|మిగిలి|మిగులు|బాకీ|పెండింగ్|ఇంకా|చేయాలి|తప్పు|మైనస్'
    r'|రూ|గంట|నిమిష|శాతం|సగం|అర |వేలు'
    // A split compound number must not contribute just its last digit.
    r'|(?:இருபத்த|முப்பத்த|நாற்பத்த|ஐம்பத்த|அறுபத்த|எழுபத்த|எண்பத்த|தொண்ணூற்ற)[ுி]?\s'
    r'|(?:ಇಪ್ಪತ್ತ|ಮೂವತ್ತ|ನಲವತ್ತ|ಐವತ್ತ|ಅರವತ್ತ|ಎಪ್ಪತ್ತ|ಎಂಬತ್ತ|ತೊಂಬತ್ತ)\s'
    r'|[₹%]|[.:/−-]\s*\d|\d\s*[:/]',
    caseSensitive: false,
  ).hasMatch(text)) {
    return null;
  }

  // Recognize standalone number words. Do not infer a total by adding up
  // separate numbers in an utterance, which could describe different tasks.
  const numbers = {
    'ഒന്ന്': 1,
    'ഒരു': 1,
    'രണ്ട്': 2,
    'രണ്ടു': 2,
    'മൂന്ന്': 3,
    'മൂന്നു': 3,
    'നാല്': 4,
    'നാലു': 4,
    'അഞ്ച്': 5,
    'അഞ്ചു': 5,
    'ആറ്': 6,
    'ഏഴ്': 7,
    'എട്ട്': 8,
    'ഒൻപത്': 9,
    'ഒമ്പത്': 9,
    'പത്ത്': 10,
    'പതിനൊന്ന്': 11,
    'പന്ത്രണ്ട്': 12,
    'പതിമൂന്ന്': 13,
    'പതിനാല്': 14,
    'പതിനഞ്ച്': 15,
    'പതിനാറ്': 16,
    'പതിനേഴ്': 17,
    'പതിനെട്ട്': 18,
    'പത്തൊൻപത്': 19,
    'ഇരുപത്': 20,
    'മുപ്പത്': 30,
    'നാൽപ്പത്': 40,
    'നാല്പത്': 40,
    'അമ്പത്': 50,
    'അറുപത്': 60,
    'എഴുപത്': 70,
    'എൺപത്': 80,
    'തൊണ്ണൂറ്': 90,
    'നൂറ്': 100,
    // Tamil
    'ஒன்று': 1,
    'ஒரு': 1,
    'இரண்டு': 2,
    'ரெண்டு': 2,
    'மூன்று': 3,
    'மூணு': 3,
    'நான்கு': 4,
    'நாலு': 4,
    'ஐந்து': 5,
    'அஞ்சு': 5,
    'ஆறு': 6,
    'ஏழு': 7,
    'எட்டு': 8,
    'ஒன்பது': 9,
    'பத்து': 10,
    'பதினொன்று': 11,
    'பன்னிரண்டு': 12,
    'பதின்மூன்று': 13,
    'பதினான்கு': 14,
    'பதினைந்து': 15,
    'பதினாறு': 16,
    'பதினேழு': 17,
    'பதினெட்டு': 18,
    'பத்தொன்பது': 19,
    'இருபது': 20,
    'முப்பது': 30,
    'நாற்பது': 40,
    'ஐம்பது': 50,
    'அறுபது': 60,
    'எழுபது': 70,
    'எண்பது': 80,
    'தொண்ணூறு': 90,
    'நூறு': 100,
    // Kannada
    'ಒಂದು': 1,
    'ಎರಡು': 2,
    'ಮೂರು': 3,
    'ನಾಲ್ಕು': 4,
    'ಐದು': 5,
    'ಆರು': 6,
    'ಏಳು': 7,
    'ಎಂಟು': 8,
    'ಒಂಬತ್ತು': 9,
    'ಹತ್ತು': 10,
    'ಹನ್ನೊಂದು': 11,
    'ಹನ್ನೆರಡು': 12,
    'ಹದಿಮೂರು': 13,
    'ಹದಿನಾಲ್ಕು': 14,
    'ಹದಿನೈದು': 15,
    'ಹದಿನಾರು': 16,
    'ಹದಿನೇಳು': 17,
    'ಹದಿನೆಂಟು': 18,
    'ಹತ್ತೊಂಬತ್ತು': 19,
    'ಇಪ್ಪತ್ತು': 20,
    'ಮೂವತ್ತು': 30,
    'ನಲವತ್ತು': 40,
    'ಐವತ್ತು': 50,
    'ಅರವತ್ತು': 60,
    'ಎಪ್ಪತ್ತು': 70,
    'ಎಂಬತ್ತು': 80,
    'ತೊಂಬತ್ತು': 90,
    'ನೂರು': 100,
    // Telugu
    'ఒకటి': 1,
    'ఒక': 1,
    'రెండు': 2,
    'మూడు': 3,
    'నాలుగు': 4,
    'ఐదు': 5,
    'అయిదు': 5,
    'ఆరు': 6,
    'ఏడు': 7,
    'ఎనిమిది': 8,
    'తొమ్మిది': 9,
    'పది': 10,
    'పదకొండు': 11,
    'పన్నెండు': 12,
    'పదమూడు': 13,
    'పద్నాలుగు': 14,
    'పద్నాల్గు': 14,
    'పదిహేను': 15,
    'పదహారు': 16,
    'పదిహేడు': 17,
    'పద్దెనిమిది': 18,
    'పంతొమ్మిది': 19,
    'ఇరవై': 20,
    'ముప్పై': 30,
    'నలభై': 40,
    'యాభై': 50,
    'అరవై': 60,
    'డెబ్బై': 70,
    'ఎనభై': 80,
    'తొంభై': 90,
    'వంద': 100,
  };
  final counts = <int?>[
    for (final match in RegExp(r'\d+').allMatches(text)) parseWhole(match[0]!),
    for (final word in text.split(RegExp(r'[\s,.!?]+')))
      if (numbers.containsKey(word)) numbers[word],
  ];
  if (counts.length != 1) return null;
  final count = counts.single;
  return count != null && count > 0 && count <= 10000000
      ? count.toString()
      : null;
}

class ProgressReview extends ConsumerStatefulWidget {
  final Json job;
  final WorkCounts counts;
  final int generation;
  const ProgressReview(this.job, this.counts, this.generation, {super.key});
  @override
  ConsumerState<ProgressReview> createState() => _ProgressReviewState();
}

class _ProgressReviewState extends ConsumerState<ProgressReview> {
  final input = TextEditingController();
  int? review;
  String? spoken, suggested, issue;
  bool done = false;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void onSpeech(String phrase, String media) {
    if (!mounted || done || review != null) return;
    final value = progressCount(phrase);
    setState(() {
      spoken = phrase;
      // Preserve any manual correction if a speech result arrives later.
      if (input.text.isEmpty || input.text == suggested) {
        input.text = value ?? '';
      }
      suggested = value;
      issue = null;
    });
  }

  void check() {
    final n = parseWhole(input.text);
    setState(() {
      if (n == null || n <= 0) {
        issue = 'invalid_quantity';
      } else if (n > widget.counts.remaining) {
        issue = 'assignment_quantity_exceeded';
      } else if (n > widget.counts.ready) {
        issue = 'offerLimit';
      } else {
        issue = null;
        review = n;
        FocusScope.of(context).unfocus();
      }
    });
  }

  @override
  Widget build(BuildContext c) {
    String t(String key) => tr(c, key);
    final job = widget.job, n = review, counts = widget.counts;
    final active =
        ref.watch(sessionProvider.select((s) => s.generation)) ==
        widget.generation;
    final summary = n == null
        ? ''
        : t('workReview')
              .replaceAll('{added}', orderQuantity(c, n, job['spec']['unit']))
              .replaceAll('{count}', '${counts.total - counts.remaining + n}')
              .replaceAll('{total}', '${counts.total}')
              .replaceAll('{remaining}', '${counts.remaining - n}');
    final title = '${job["title"]} · ${taskLabel(c, job["operation"])}';
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: StackList([
            if (!active)
              Notice(t('session_changed'), error: true)
            else ...[
              heading(c, n == null ? 'updateProgress' : 'confirmProgress'),
              Text(title, style: Theme.of(c).textTheme.titleMedium),
              if (job['batch_name']?.isNotEmpty == true)
                Text(job['batch_name']),
              if (n == null) ...[
                Text(t('workLeft').replaceAll('{n}', '${counts.remaining}')),
                if (counts.ready < counts.remaining)
                  Text(counts.readyLabel(c, job['spec']['unit'])),
                VoiceCapture(
                  'progress:${job["id"]}',
                  onSpeech,
                  inline: (mic, status, capturing) => StackList([
                    Panel(
                      Row(
                        children: [
                          mic,
                          const SizedBox(width: 8),
                          Expanded(child: Text(t('workVoicePrompt'))),
                        ],
                      ),
                      color: KoottuColors.leaf,
                      padding: const EdgeInsets.all(10),
                    ),
                    ...status,
                    if (spoken != null) ...[
                      Text(t('workHeard').replaceAll('{text}', spoken!)),
                      Text(
                        t(suggested == null ? 'workUnclear' : 'workCheckCount'),
                        style: const TextStyle(color: KoottuColors.muted),
                      ),
                    ],
                    TextField(
                      key: const ValueKey('member-count'),
                      controller: input,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: t('newUnits'),
                        helperText: t('newUnitsHint'),
                        helperMaxLines: 5,
                        errorText: issue == null
                            ? null
                            : t(issue!).replaceAll(
                                '{quantity}',
                                orderQuantity(
                                  c,
                                  counts.ready,
                                  job['spec']['unit'],
                                ),
                              ),
                        errorMaxLines: 5,
                      ),
                      onChanged: (_) {
                        if (issue != null) setState(() => issue = null);
                      },
                    ),
                    ActionButton(
                      'reviewFields',
                      Icons.checklist_rounded,
                      capturing ? null : check,
                    ),
                  ]),
                ),
              ] else ...[
                Panel(
                  Text(summary, style: Theme.of(c).textTheme.titleMedium),
                  color: KoottuColors.leaf,
                ),
                ReadAloud('$title. $summary'),
                ActionButton('confirm', Icons.check_rounded, () {
                  if (done ||
                      ref.read(sessionProvider).generation !=
                          widget.generation) {
                    return;
                  }
                  done = true;
                  Navigator.pop(c, n);
                }),
                OutlinedButton.icon(
                  onPressed: () => setState(() => review = null),
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(t('edit')),
                ),
              ],
            ],
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(t('cancel')),
            ),
          ]),
        ),
      ),
    );
  }
}

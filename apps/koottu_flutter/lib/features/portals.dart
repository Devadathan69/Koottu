import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'voice.dart';

class Buyer extends ConsumerStatefulWidget {
  final String? token;
  const Buyer(this.token, {super.key});
  @override
  ConsumerState<Buyer> createState() => _BuyerState();
}

class _BuyerState extends ConsumerState<Buyer> with ApiActions {
  String t(String key) => tr(context, key);
  Session get api => ref.read(sessionProvider);
  String fieldName(String field) =>
      t(field == 'payment_terms' ? 'terms' : field);

  Widget comparison(String name, String current, String proposal) {
    Widget half(String label, String value, Color color) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t(label),
          style: const TextStyle(fontSize: 13, color: KoottuColors.muted),
        ),
        Text(
          value,
          style: TextStyle(fontWeight: FontWeight.w700, color: color),
        ),
      ],
    );
    final old = half('flowNow', current, KoottuColors.text);
    final proposed = half('flowNew', proposal, KoottuColors.green);
    return StackList([
      Text(name, style: Theme.of(context).textTheme.titleMedium),
      LayoutBuilder(
        builder: (c, box) {
          if (box.maxWidth < 20 * MediaQuery.textScalerOf(c).scale(14) ||
              current.length > 22 ||
              proposal.length > 22) {
            return StackList([old, proposed], gap: 5);
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: old),
              const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(
                  Icons.arrow_forward_rounded,
                  size: 18,
                  color: KoottuColors.green,
                ),
              ),
              Expanded(child: proposed),
            ],
          );
        },
      ),
    ], gap: 5);
  }

  @override
  Widget build(BuildContext c) {
    final session = ref.watch(sessionProvider), token = widget.token;
    final generation = session.generation;
    Widget content;
    if (token == null) {
      content = StackList([
        heading(c, 'orderReview'),
        Text(t('enterLinkHint')),
        ActionButton(
          'enterLink',
          Icons.link,
          () => act(() async {
            final f = await edit(c, 'enterLink', [
              const Input('link', 'buyerLink'),
            ]);
            if (f == null) return;
            final raw = (f['link'] as String).split('/').last.trim();
            if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(raw)) {
              throw const ApiIssue('invalid_review_link', 422);
            }
            if (c.mounted) c.go('/review/$raw');
          }),
          color: KoottuColors.blue,
        ),
        if (developerDemo && session.demo)
          OutlinedButton(
            onPressed: () => c.push('/review/demo-zip-review'),
            child: Text(t('demoReview')),
          ),
      ]);
    } else if (session.token == null) {
      content = StackList([
        heading(c, 'orderReview'),
        Notice(t('verifyBuyer')),
        ActionButton(
          'verifyIdentity',
          Icons.lock_outline,
          () => c.push(
            '/sign-in/buyer?next=${Uri.encodeComponent('/review/$token')}',
          ),
          color: KoottuColors.blue,
        ),
      ]);
    } else {
      content = Load(
        '/review/$token',
        (v) {
          final f = v['fields'] as Json;
          final subject = v['subject'];
          final amend = subject == 'change';
          final pending =
              const {
                'quote',
                'sample',
                'change',
                'delivery',
              }.contains(subject) &&
              v['status'] == 'awaiting_approval' &&
              v['own_decision'] == null;
          final approve = switch (subject) {
            'change' => 'approveChange',
            'delivery' => 'confirmDelivery',
            'sample' => 'flowApproveSample',
            _ => 'approveQuote',
          };
          final amount = v['original_value_paise'] == null
              ? t('flowNoQuote')
              : money(v['original_value_paise'], session.language);
          final revised = money(v['revised_value_paise'], session.language);
          final quantity = orderQuantity(c, f['quantity'], f['unit']);
          final due = displayCalendarDay(c, f['due']);
          final revisedDue = displayCalendarDay(c, v['revised_due']);
          final changes = <String, dynamic>{
            if (v['proposed_finish'] != null) 'finish': v['proposed_finish'],
            ...?v['changed_terms'] as Json?,
          }..remove('due');
          final summary = [
            v['title'],
            quantity,
            '${t('orderValue')} · $amount',
            '${t('due')} · $due',
            if (amend) ...[
              '${t('revisedValue')} · $revised',
              '${t('revisedDue')} · $revisedDue',
            ],
          ].join('\n');
          final detail = [
            summary,
            if (amend) ...[
              if (v['affected_quantity'] != null)
                '${t('affectedQty')} · ${orderQuantity(c, v['affected_quantity'], f['unit'])}',
              for (final entry in changes.entries)
                '${fieldName(entry.key)} · ${entry.value}',
            ],
            if (subject == 'delivery') t('flowDeliveryPrompt'),
            if (subject == 'sample') v['sample']?['criteria'],
            '${t('specVersion')} ${v['spec_revision']} · v${v['revision']}',
          ].whereType<String>().join('\n');
          Future<void> decide(String action) => act(() async {
            if (!await confirmDialog(
              c,
              action == 'approve' ? approve : action,
              detail,
            )) {
              return;
            }
            if (!mounted ||
                generation != api.generation ||
                widget.token != token) {
              return;
            }
            await api.request(
              'POST',
              '/review/decision',
              body: {
                'token': token,
                'revision': v['revision'],
                'decision': action,
              },
            );
          });
          return StackList([
            heading(c, switch (subject) {
              'quote' => 'flowReviewQuote',
              'change' => 'changeRequest',
              'delivery' => 'deliver',
              'sample' => 'sampleReview',
              _ => 'orderReview',
            }),
            if (v['own_decision'] != null)
              Panel(
                StackList([
                  Row(
                    children: [
                      Icon(
                        v['own_decision']['decision'] == 'approve'
                            ? Icons.check_circle_outline
                            : Icons.do_disturb_alt,
                        color: KoottuColors.green,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            '${t("decisionRecorded")} · ${t(v['own_decision']['decision'] == 'approve' ? 'approved' : 'declined')}',
                            style: Theme.of(c).textTheme.titleMedium,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (amend && v['status'] == 'awaiting_approval')
                    Text(t('flowChangeWaiting')),
                ]),
                color: KoottuColors.leaf,
              )
            else if (!pending)
              Notice(t('flowReadOnly')),
            Panel(
              StackList([
                Row(
                  children: [
                    if (f['unit'] == 'bag')
                      Image.asset(
                        'assets/bag_v2.png',
                        width: 56,
                        height: 64,
                        excludeFromSemantics: true,
                      )
                    else
                      const Icon(
                        Icons.inventory_2_outlined,
                        size: 36,
                        color: KoottuColors.blue,
                      ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        v['title'],
                        style: Theme.of(c).textTheme.titleLarge,
                      ),
                    ),
                  ],
                ),
                if (v['order_status'] != null)
                  figure(c, t('status'), t(v['order_status'])),
                figure(c, t('quantity'), quantity),
                figure(
                  c,
                  t('unitPrice'),
                  money(f['unit_price_paise'], session.language),
                ),
                if (!amend) ...[
                  figure(c, t('orderValue'), amount),
                  figure(c, t('due'), due),
                ],
                ReadAloud(
                  detail.runes.length <= 1400 ? detail : summary,
                  key: ValueKey((token, v['revision'], session.language)),
                ),
              ], gap: 5),
              color: KoottuColors.sky,
            ),
            if (amend)
              Panel(
                StackList([
                  subheading(c, 'flowProposed'),
                  Text(v['request']),
                  if (pending) Text(t('flowChangePrompt')),
                  if (v['affected_quantity'] != null)
                    figure(
                      c,
                      t('affectedQty'),
                      orderQuantity(c, v['affected_quantity'], f['unit']),
                    ),
                  for (final lot in v['affected_lots'] ?? []) Text(lot),
                  const Divider(height: 1),
                  comparison(t('orderValue'), amount, revised),
                  figure(
                    c,
                    t('extraCost'),
                    money(v['additional_paise'], session.language),
                  ),
                  comparison(t('due'), due, revisedDue),
                  for (final change in changes.entries)
                    comparison(
                      fieldName(change.key),
                      f[change.key]?.toString() ?? '—',
                      change.value.toString(),
                    ),
                ]),
                color: KoottuColors.honey,
              ),
            if (v['sample'] != null)
              Panel(
                StackList([
                  subheading(c, 'sampleReview'),
                  Text(v['sample']['criteria']),
                  for (final entry
                      in (v['sample']['observations'] as Map).entries)
                    figure(c, entry.key, entry.value),
                  if (v['sample']['media']?['url'] != null)
                    TextButton(
                      onPressed: () =>
                          launchUrl(Uri.parse(v['sample']['media']['url'])),
                      child: Text(t('samplePhoto')),
                    ),
                ]),
              ),
            Panel(
              StackList([
                subheading(c, 'flowCurrent'),
                figure(c, t('specVersion'), v['spec_revision']),
                for (final key in [
                  'product',
                  'dimensions',
                  'material',
                  'finish',
                  'criteria',
                  'payment_terms',
                ])
                  if (f[key] != null && f[key].toString().trim().isNotEmpty)
                    figure(c, fieldName(key), f[key]),
                if ((v['batches'] as List? ?? []).length > 1)
                  for (final lot in v['batches'])
                    figure(
                      c,
                      lot['name'],
                      '${orderQuantity(c, lot['quantity'], f['unit'])} · ${lot['terms']['finish'] ?? f['finish']}',
                    ),
              ], gap: 3),
            ),
            if (pending) ...[
              if (subject == 'delivery') Notice(t('flowDeliveryPrompt')),
              ActionButton(
                approve,
                Icons.check_circle_outline,
                busy ? null : () => decide('approve'),
              ),
              OutlinedButton.icon(
                onPressed: busy ? null : () => decide('decline'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: KoottuColors.error,
                ),
                icon: const Icon(Icons.close),
                label: Text(t('decline')),
              ),
            ],
            OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () => act(() async {
                      final f = await edit(c, 'message', [
                        Input(
                          'kind',
                          'kind',
                          choices: {
                            'message': t('message'),
                            if (!amend &&
                                const {
                                  'agreed',
                                  'in_production',
                                }.contains(v['order_status']))
                              'change_request': t('requestChange'),
                          },
                        ),
                        const Input('message', 'message', kind: 'long'),
                      ]);
                      if (f != null &&
                          mounted &&
                          generation == api.generation &&
                          widget.token == token) {
                        await api.request(
                          'POST',
                          '/review/message',
                          body: {...f, 'token': token},
                        );
                        if (c.mounted && generation == api.generation) {
                          ScaffoldMessenger.of(c).showSnackBar(
                            SnackBar(content: Text(t('messageRecorded'))),
                          );
                        }
                      }
                    }),
              icon: const Icon(Icons.chat_bubble_outline),
              label: Text(t('message')),
            ),
            TextButton(
              onPressed: () => c.go('/buyer'),
              child: Text(t('enterLink')),
            ),
          ]);
        },
        key: ValueKey((generation, token, epoch)),
        epoch: epoch,
      );
    }
    return PageFrame(
      'buyerPortal',
      StackList([...feedback, content]),
      subtitle: t('noInstall'),
      color: KoottuColors.blue,
    );
  }
}

class AssistedPage extends ConsumerStatefulWidget {
  final bool consent;
  const AssistedPage({this.consent = false, super.key});
  @override
  ConsumerState<AssistedPage> createState() => _AssistState();
}

class _AssistState extends ConsumerState<AssistedPage> with ApiActions {
  Session get api => ref.read(sessionProvider);
  String t(String k) => tr(context, k);
  Future<void> requestSession() async {
    final generation = api.generation;
    final team = await api.read('/team');
    if (!mounted || generation != api.generation) return;
    final participants = <String, String>{
      for (final m in team['items'])
        if (m['role'] != 'operator') m['id']: m['name'],
    };
    if (participants.isEmpty) throw const ApiIssue('needMember', 422);
    final f = await edit(context, 'startSession', [
      Input('participant_id', 'participant', choices: participants),
      Input(
        'scope',
        'scope',
        choices: {
          for (final v in [
            'order_draft',
            'progress_draft',
            'account_explanation',
          ])
            v: t(v),
        },
      ),
      const Input(
        'minutes',
        'minutes',
        kind: 'int',
        min: 1,
        max: 30,
        initial: '15',
      ),
    ]);
    if (f != null && mounted && generation == api.generation) {
      await api.request(
        'POST',
        '/assist/sessions',
        body: {
          ...f,
          'scope': [f['scope']],
        },
      );
    }
  }

  Widget sessions() => Load(
    '/assist/sessions',
    (v) => StackList([
      if (v['items'].isEmpty) Notice(t('emptySessions')),
      for (final s in v['items'])
        Panel(
          StackList([
            Text(
              "${t('operator')} · ${s['operator_name']}\n"
              "${t('participant')} · ${s['participant_name']}",
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              "${t(s['status'])} · ${(s['scope'] as List).map((v) => t(v)).join(', ')}\n${t('expires')} · ${s['expires_at']}",
            ),
            if (widget.consent && s['status'] == 'pending')
              for (final d in ['allow', 'decline'])
                ActionButton(
                  d,
                  Icons.verified_user_outlined,
                  () => act(() async {
                    await api.request(
                      'POST',
                      '/assist/sessions/${s['id']}/respond',
                      body: {'decision': d},
                    );
                  }),
                ),
            if (s['status'] == 'active' && !widget.consent) ...[
              if (s['scope'].contains('account_explanation'))
                Load(
                  '/assist/sessions/${s['id']}/account',
                  (v) => figure(
                    context,
                    t('approvedEarnings'),
                    money(v['approved_paise']),
                  ),
                ),
              for (final purpose in ['order_draft', 'progress_draft'])
                if (s['scope'].contains(purpose))
                  ActionButton(
                    purpose,
                    Icons.edit_note,
                    () => act(() async {
                      final f = await edit(context, purpose, [
                        const Input('text', 'message', kind: 'long'),
                      ]);
                      if (f != null) {
                        await api.request(
                          'POST',
                          '/assist/sessions/${s['id']}/drafts',
                          body: {...f, 'purpose': purpose},
                        );
                      }
                    }),
                  ),
            ],
            if (s['status'] == 'active' || s['status'] == 'pending')
              TextButton(
                onPressed: () => act(() async {
                  await api.request(
                    'POST',
                    '/assist/sessions/${s['id']}/respond',
                    body: {'decision': 'end'},
                  );
                }),
                child: Text(t('endSession')),
              ),
          ]),
          color: s['status'] == 'active' ? KoottuColors.honey : Colors.white,
        ),
    ]),
    epoch: epoch,
  );
  @override
  Widget build(BuildContext c) {
    final op = ref.watch(sessionProvider).role == 'operator';
    return PageFrame(
      'cafe',
      StackList([
        ...feedback,
        if (!widget.consent) ...[
          Image.asset(
            'assets/assisted_v2.png',
            height: 160,
            fit: BoxFit.contain,
          ),
          heading(c, 'assistedMode'),
          Text(t('assistIntro')),
          Panel(
            StackList([
              for (final k in [
                'assistRegister',
                'assistOrders',
                'assistProgress',
                'assistEarnings',
                'assistChanges',
              ])
                Row(
                  children: [
                    const Icon(
                      Icons.check_circle,
                      color: KoottuColors.green,
                      size: 21,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Text(t(k))),
                  ],
                ),
            ]),
          ),
          ActionButton(
            'startSession',
            Icons.groups_outlined,
            () => op ? act(requestSession) : c.push('/sign-in/operator'),
            color: KoottuColors.voice,
          ),
          Notice(t('consentHint')),
        ],
        if (op || widget.consent) sessions(),
        if (widget.consent)
          Load(
            '/me/assisted-drafts',
            (v) => StackList([
              for (final e in v['items'])
                Panel(
                  StackList([Text(t(e['purpose'])), SelectableText(e['text'])]),
                ),
            ]),
          ),
      ]),
      color: KoottuColors.amber,
      subtitle: t('assistedSupport'),
    );
  }
}

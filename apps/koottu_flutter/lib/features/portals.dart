import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';

class Buyer extends ConsumerStatefulWidget {
  final String? token;
  const Buyer(this.token, {super.key});
  @override
  ConsumerState<Buyer> createState() => _BuyerState();
}

class _BuyerState extends ConsumerState<Buyer> with ApiActions {
  String t(String key) => tr(context, key);
  Session get api => ref.read(sessionProvider);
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
          final f = v['fields'], amend = v['subject'] == 'change';
          final pending =
              v['status'] == 'awaiting_approval' && v['own_decision'] == null;
          return StackList([
            heading(c, 'orderReview'),
            Panel(
              Row(
                children: [
                  if (f['unit'] == 'bag')
                    Image.asset(
                      'assets/bag_v2.png',
                      width: 59,
                      height: 72,
                      excludeFromSemantics: true,
                    )
                  else
                    const Icon(Icons.inventory_2_outlined, size: 42),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      v['title'],
                      style: Theme.of(c).textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
            ),
            Panel(
              StackList([
                figure(
                  c,
                  t('quantity'),
                  orderQuantity(c, f['quantity'], f['unit']),
                ),
                figure(c, t('unitPrice'), money(f['unit_price_paise'])),
                figure(c, t('orderValue'), money(v['original_value_paise'])),
                figure(c, t('due'), f['due']),
                figure(c, t('specVersion'), v['spec_revision']),
                Text('${f['dimensions']} · ${f['material']} · ${f['finish']}'),
                Text(f['payment_terms']),
              ], gap: 2),
            ),
            if (v['order_status'] != null)
              figure(c, t('status'), t(v['order_status'])),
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
            if ((v['batches'] as List? ?? []).length > 1)
              for (final lot in v['batches'])
                figure(
                  c,
                  lot['name'],
                  '${orderQuantity(c, lot['quantity'], f['unit'])} · ${lot['terms']['finish'] ?? f['finish']}',
                ),
            if (amend)
              Panel(
                StackList([
                  subheading(c, 'changeRequest'),
                  Text(v['request']),
                  for (final lot in v['affected_lots'] ?? []) Text(lot),
                  for (final e in (v['changed_terms'] as Map? ?? {}).entries)
                    figure(c, t(e.key), e.value),
                  figure(c, t('extraCost'), money(v['additional_paise'])),
                  figure(c, t('revisedValue'), money(v['revised_value_paise'])),
                  figure(c, t('revisedDue'), v['revised_due']),
                ]),
                color: KoottuColors.honey,
              ),
            if (v['own_decision'] != null)
              Notice(
                '${t("decisionRecorded")} · ${t(v['own_decision']['decision'])}',
              ),
            if (pending)
              for (final decision in ['approve', 'decline'])
                ActionButton(
                  decision == 'approve'
                      ? (amend
                            ? 'approveChange'
                            : v['subject'] == 'delivery'
                            ? 'confirmDelivery'
                            : v['subject'] == 'sample'
                            ? 'sampleReview'
                            : 'approveQuote')
                      : 'decline',
                  decision == 'approve' ? Icons.check : Icons.close,
                  busy
                      ? null
                      : () => act(() async {
                          if (!await confirmDialog(
                            c,
                            decision,
                            '${v['title']} · v${v['revision']} · ${money(v['revised_value_paise'] ?? v['original_value_paise'])}',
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
                              'decision': decision,
                            },
                          );
                        }),
                  color: decision == 'approve'
                      ? KoottuColors.green
                      : KoottuColors.error,
                ),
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

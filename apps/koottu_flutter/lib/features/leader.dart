import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/language.dart';
import '../core/phone.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';

class Leader extends ConsumerStatefulWidget {
  final String tab;
  const Leader(this.tab, {super.key});
  @override
  ConsumerState<Leader> createState() => _LeaderState();
}

class _LeaderState extends ConsumerState<Leader> with ApiActions {
  Session get api => ref.read(sessionProvider);

  Future<void> inviteMember(Json group) async {
    final c = context;
    final phoneEnabled = api.phoneEnabled;
    final invitation = await edit(c, 'invite', [
      Input(
        'delivery',
        'inviteMethod',
        initial: 'email',
        choices: {
          'email': tr(c, 'inviteViaEmail'),
          'whatsapp': tr(c, 'inviteViaWhatsApp'),
        },
      ),
      Input(
        'email',
        phoneEnabled ? 'verifiedContact' : 'email',
        kind: phoneEnabled ? 'text' : 'email',
        maxLength: 254,
      ),
      Input(
        'role',
        'role',
        initial: 'member',
        choices: {
          for (final role in ['member', 'operator', 'leader'])
            role: tr(c, role),
        },
      ),
    ], submit: 'createInvitation');
    if (invitation == null || !c.mounted) return;
    final recipient = invitation['email'] as String;
    if (phoneEnabled && !recipient.contains('@')) {
      if (invitation['delivery'] != 'whatsapp') {
        throw const ApiIssue('invite_email_required', 422);
      }
      invitation['email'] = normalizeMobile(recipient);
    }

    final result = await api.request(
      'POST',
      '/groups/${group['id']}/invites',
      body: invitation,
    );
    if (!c.mounted) return;
    if (invitation['delivery'] == 'email') {
      ScaffoldMessenger.of(c).showSnackBar(
        SnackBar(
          content: Text(tr(c, 'invite_email_${result['email_status']}')),
        ),
      );
      return;
    }

    final contact = invitation['email'] as String;
    final text = tr(
      c,
      'whatsAppInvitation',
    ).replaceFirst('{group}', group['name']);
    final message = '$text\n\n${result['url']}';
    final target = Uri.https(
      'wa.me',
      !contact.contains('@') ? '/${contact.substring(1)}' : '/',
      {'text': message},
    );
    await showDialog<void>(
      context: c,
      builder: (dialog) => AlertDialog(
        title: Text(tr(dialog, 'inviteViaWhatsApp')),
        content: SelectableText(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(tr(dialog, 'done')),
          ),
          FilledButton.icon(
            onPressed: () async {
              try {
                if (await launchUrl(
                  target,
                  mode: LaunchMode.externalApplication,
                )) {
                  return;
                }
              } catch (_) {
                // The invitation can still be copied from the dialog.
              }
              if (c.mounted) {
                ScaffoldMessenger.of(c).showSnackBar(
                  SnackBar(content: Text(tr(c, 'whatsAppInviteUnavailable'))),
                );
              }
            },
            icon: const Icon(Icons.chat_outlined),
            label: Text(tr(dialog, 'openWhatsApp')),
          ),
        ],
      ),
    );
  }

  Widget orderCard(Json o) {
    final c = context;
    final qty = o['quantity'] as int?;
    final done = o['completed'] as int;
    final focus = GoRouterState.of(c).uri.queryParameters['focus'];
    final destination = '/orders/${o['id']}';
    void open() => c.push(
      focus != null && o['revision'] > 0 ? '$destination/$focus' : destination,
    );
    return Semantics(
      button: true,
      label:
          "${o['title']}, ${qty ?? '–'} ${o['unit'] ?? ''}, ${tr(c, o['status'])}, $done ${tr(c, 'qualityAccepted')}",
      onTap: open,
      excludeSemantics: true,
      child: InkWell(
        onTap: open,
        borderRadius: BorderRadius.circular(16),
        child: Panel(
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: o['unit'] == 'bag'
                    ? Image.asset(
                        'assets/bag_v2.png',
                        width: 48,
                        height: 64,
                        fit: BoxFit.contain,
                      )
                    : const Icon(
                        Icons.inventory_2_outlined,
                        size: 36,
                        color: KoottuColors.green,
                      ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: StackList([
                  Text(o['title'], style: Theme.of(c).textTheme.titleMedium),
                  Text(
                    [
                      if (qty != null) '$qty ${o['unit'] ?? ''}',
                      tr(c, o['status']),
                    ].join(' · '),
                  ),
                  if (qty != null)
                    LinearProgressIndicator(
                      value: done / qty,
                      backgroundColor: KoottuColors.leaf,
                      minHeight: 5,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  if (qty != null)
                    Text(
                      '$done / $qty ${tr(c, "qualityAccepted")}',
                      style: const TextStyle(
                        fontSize: 13,
                        color: KoottuColors.muted,
                      ),
                    ),
                ], gap: 4),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }

  Widget home(Json data) {
    final c = context;
    final orders = List<Json>.from(
      data['items'],
    ).where((o) => o['status'] != 'closed').toList();
    orders.sort(
      (a, b) => (a['status'] == 'in_production' ? 0 : 1).compareTo(
        b['status'] == 'in_production' ? 0 : 1,
      ),
    );
    final tiles = PairGrid([
      Tile(
        'newOrder',
        '',
        Icons.add_circle_outline,
        KoottuColors.lavender,
        KoottuColors.voice,
        () => c.push('/orders/new'),
      ),
      Tile(
        'allocate',
        '',
        Icons.groups_2_outlined,
        KoottuColors.peach,
        KoottuColors.plum,
        () => c.push('/leader/orders?focus=plan'),
      ),
      Tile(
        'track',
        '',
        Icons.stacked_line_chart,
        KoottuColors.lavender,
        KoottuColors.voice,
        () => c.push('/leader/orders?focus=production'),
      ),
      Tile(
        'payments',
        '',
        Icons.account_balance_wallet_outlined,
        KoottuColors.honey,
        KoottuColors.amber,
        () => c.push('/leader/orders?focus=accounts'),
      ),
    ]);
    return Load('/me/tasks?view=active', (inbox) {
      final tasks = List<Json>.from(
        inbox['items'],
      ).where((r) => r['status'] != 'done').toList();
      final prompt = Panel(
        Row(
          children: [
            const Icon(
              Icons.wb_sunny_outlined,
              size: 36,
              color: KoottuColors.amber,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: StackList([
                Text(
                  '${tr(c, "hello")}, ${api.me?['profile']['name']}',
                  style: Theme.of(c).textTheme.titleLarge,
                ),
                Text(
                  '${orders.length} ${tr(c, "activeOrders")} · ${inbox['active_count'] ?? tasks.length} ${tr(c, "pendingActions")}',
                ),
              ], gap: 3),
            ),
          ],
        ),
        color: KoottuColors.honey,
      );
      final blocks = StackList([
        heading(c, 'activeOrders'),
        if (orders.isEmpty) Notice(tr(c, 'emptyOrders')),
        for (final o in orders.take(2)) orderCard(o),
        if (tasks.isNotEmpty)
          InkWell(
            onTap: () => c.push('/inbox'),
            child: Panel(
              Row(
                children: [
                  const Icon(
                    Icons.notifications_active_outlined,
                    color: KoottuColors.amber,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text(tr(c, tasks.first['kind']))),
                  const Icon(Icons.chevron_right),
                ],
              ),
              color: KoottuColors.honey,
            ),
          ),
      ]);
      return LayoutBuilder(
        builder: (c, b) => StackList([
          prompt,
          if (b.maxWidth >= 790)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: tiles),
                const SizedBox(width: 18),
                Expanded(child: blocks),
              ],
            )
          else ...[
            tiles,
            blocks,
          ],
          OutlinedButton.icon(
            onPressed: () => c.push('/orders/new'),
            icon: const Icon(Icons.mic_none),
            label: Text(tr(c, 'voiceOrder')),
          ),
        ]),
      );
    }, epoch: epoch);
  }

  @override
  Widget build(BuildContext c) {
    final tab = widget.tab;
    final g = ref.watch(sessionProvider).me?['group'];
    Widget content;
    if (tab == 'team') {
      content = Load(
        '/team',
        (data) => StackList([
          heading(c, 'team'),
          for (final m in data['items'])
            Panel(
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(
                  backgroundColor: KoottuColors.leaf,
                  child: Icon(Icons.person_outline, color: KoottuColors.green),
                ),
                title: Text(m['name']),
                subtitle: Text(tr(c, m['role'])),
                trailing: m['role'] == 'member'
                    ? Icon(
                        Icons.chevron_right,
                        semanticLabel: tr(c, 'workProfile'),
                      )
                    : null,
                onTap: m['role'] == 'member'
                    ? () => c.push('/leader/team/${m['id']}')
                    : null,
              ),
            ),
          for (final invite in data['invites'] as List? ?? [])
            ListTile(
              title: Text(invite['email']),
              subtitle: Text(
                [
                  tr(c, invite['role']),
                  if (invite['email_status'] != null)
                    tr(c, 'invite_email_${invite['email_status']}'),
                ].join(' · '),
              ),
              trailing: TextButton(
                child: Text(tr(c, 'revoke')),
                onPressed: () => act(() async {
                  await api.request(
                    'POST',
                    '/invites/${invite['id']}/revoke',
                    body: {},
                  );
                }),
              ),
            ),
          for (final member in data['items'])
            if (member['id'] != api.person)
              TextButton(
                onPressed: () => act(() async {
                  if (!await confirmDialog(c, 'removeMember', member['name'])) {
                    return;
                  }
                  await api.request(
                    'POST',
                    '/memberships/${member['id']}/status',
                    body: {'status': 'remove'},
                  );
                }),
                child: Text('${tr(c, "removeMember")} · ${member["name"]}'),
              ),
          ActionButton(
            'invite',
            Icons.person_add_outlined,
            busy || g == null ? null : () => act(() => inviteMember(g)),
          ),
          ActionButton(
            'policy',
            Icons.rule,
            () => act(() async {
              final f = await edit(c, 'policy', [
                Input(
                  'kind',
                  'policy',
                  choices: {
                    'piece': tr(c, 'piece'),
                    'task': tr(c, 'task'),
                    'surplus': tr(c, 'surplusPolicy'),
                  },
                ),
              ]);
              if (f == null) return;
              final weights = <String, int>{};
              if (f['kind'] == 'surplus' && c.mounted) {
                final members = List<Json>.from(
                  data['items'],
                ).where((m) => m['role'] == 'member');
                final w = await edit(c, 'weights', [
                  for (final m in members)
                    Input(m['id'], m['name'], kind: 'int'),
                ]);
                if (w == null) return;
                for (final e in w.entries) {
                  weights[e.key] = e.value;
                }
              }
              await api.request(
                'POST',
                '/team/policies',
                body: {...f, 'weights': weights},
              );
            }),
          ),
          linkCard(
            c,
            tr(c, 'groupCapabilities'),
            tr(c, 'groupShareHint'),
            Icons.share_outlined,
            () => c.push('/leader/capabilities'),
          ),
          ...feedback,
        ]),
        epoch: epoch,
      );
    } else if (tab == 'more') {
      content = StackList([
        for (final e in [
          ('fyReport', '/leader/finance', Icons.account_balance_outlined),
          ('workerPayouts', '/leader/payouts', Icons.payments_outlined),
          ('inbox', '/inbox', Icons.inbox_outlined),
          ('settings', '/settings', Icons.settings_outlined),
          ('sync', '/sync', Icons.sync),
          ('assistance', '/consent', Icons.handshake_outlined),
        ])
          linkCard(c, tr(c, e.$1), '', e.$3, () => c.push(e.$2)),
      ]);
    } else if (tab == 'orders') {
      content = Load(
        '/orders',
        (v) => StackList([
          ActionButton('newOrder', Icons.add, () => c.push('/orders/new')),
          if (v['items'].isEmpty) Notice(tr(c, 'emptyOrders')),
          for (final o in v['items']) orderCard(o),
        ]),
      );
    } else {
      content = Load('/orders', home, epoch: epoch);
    }
    return PageFrame(
      tab == 'home' ? 'groupLeader' : tab,
      content,
      subtitle: g?['name'],
      nav: true,
      wide: tab == 'home',
      selected: ['home', 'orders', 'team', 'more'].indexOf(tab).clamp(0, 3),
    );
  }
}

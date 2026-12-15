import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'member_invitation.dart';

class Leader extends ConsumerStatefulWidget {
  final String tab;
  const Leader(this.tab, {super.key});
  @override
  ConsumerState<Leader> createState() => _LeaderState();
}

class _LeaderState extends ConsumerState<Leader> with ApiActions {
  Session get api => ref.read(sessionProvider);
  final orderPages = <String>[];
  int? orderGeneration;
  final answeredRequests = <String>{};

  List<Widget> joinRequests(Json data) {
    if (api.role != 'leader') return const [];
    final requests = (data['join_requests'] as List? ?? const [])
        .whereType<Json>()
        .where(
          (r) => r['role'] == 'member' && !answeredRequests.contains(r['id']),
        )
        .toList();
    if (requests.isEmpty) return const [];
    return [
      heading(context, 'joinRequests'),
      for (final request in requests) joinCard(request),
    ];
  }

  Widget joinCard(Json request) {
    final c = context;
    final id = request['id'] as String;
    final generation = api.generation;
    final owner = api.person;
    final group = api.me?['group'];
    final groupId = group?['id'];
    bool current() =>
        mounted &&
        api.generation == generation &&
        api.token != null &&
        api.role == 'leader' &&
        api.person == owner &&
        groupId != null &&
        groupId == api.me?['group']?['id'] &&
        (api.selectedGroup == null || api.selectedGroup == groupId);

    // Keep a self-chosen display name separate from both verified identifiers.
    final name = (request['name'] as String? ?? '')
        .replaceAll(RegExp(r'[\r\n\u2028-\u202e\u2066-\u2069]'), ' ')
        .trim();
    final contact = request['contact'] as String;
    final invited = request['invited_contact'] as String;
    Future<void> respond(bool approve) => act(() async {
      if (!current() || answeredRequests.contains(id)) return;
      final confirmed = await confirmDialog(
        c,
        approve ? 'joinRequestApprove' : 'joinRequestDecline',
        [
          tr(c, approve ? 'joinConfirmApprove' : 'joinConfirmDecline'),
          group['name'],
          '${tr(c, "joinVerifiedContact")}\n$contact',
          '${tr(c, "joinInvitedContact")}\n$invited',
        ].join('\n\n'),
      );
      if (!confirmed || !current()) return;
      try {
        final result = await api.request(
          'POST',
          '/join-requests/${Uri.encodeComponent(id)}/respond',
          body: {'decision': approve ? 'approve' : 'decline'},
        );
        if (!current()) return;
        if (result['status'] != (approve ? 'approved' : 'declined')) {
          throw const ApiIssue('request_failed', 409);
        }
        // Load retains old data during refresh. Never offer the same action twice.
        answeredRequests.add(id);
        if (c.mounted) {
          ScaffoldMessenger.of(c).showSnackBar(
            SnackBar(
              content: Text(tr(c, approve ? 'joinApproved' : 'joinDeclined')),
            ),
          );
        }
      } on ApiIssue catch (e) {
        if (!current()) return;
        // Another leader may already have handled or revoked this invitation.
        if (const {404, 409, 410}.contains(e.status)) epoch++;
        rethrow;
      }
    });

    return Panel(
      StackList([
        if (name.isNotEmpty)
          Text(
            name,
            style: Theme.of(c).textTheme.titleMedium,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        figure(c, tr(c, 'joinVerifiedContact'), contact),
        figure(c, tr(c, 'joinInvitedContact'), invited),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton(
              onPressed: busy ? null : () => respond(true),
              child: Text(tr(c, 'joinRequestApprove')),
            ),
            TextButton(
              onPressed: busy ? null : () => respond(false),
              child: Text(tr(c, 'joinRequestDecline')),
            ),
          ],
        ),
      ], gap: 6),
      key: ValueKey(id),
    );
  }

  Future<void> inviteMember(Json group) async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final generation = api.generation;
    final owner = api.person;
    final emailStatus = await showMemberInvitation(context, api, group);
    if (!mounted ||
        generation != api.generation ||
        api.token == null ||
        api.role != 'leader' ||
        api.person != owner ||
        api.me?['group']?['id'] != group['id']) {
      return;
    }
    if (emailStatus != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr(context, 'invite_email_$emailStatus'))),
      );
    }
    setState(() => epoch++);
  }

  Widget memberRow(Json member) {
    final c = context;
    final role = member['role'];
    final name = (member['name'] as String).trim();
    final canOpen = role == 'member';
    final canRemove = member['id'] != api.person;
    final generation = api.generation;
    return Row(
      children: [
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: canOpen
                ? () => c.push('/leader/team/${member['id']}')
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: KoottuColors.sky,
                    foregroundColor: KoottuColors.green,
                    child: name.isEmpty
                        ? const Icon(Icons.person_outline)
                        : ExcludeSemantics(
                            child: Text(
                              name.characters.first.toUpperCase(),
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name, style: Theme.of(c).textTheme.titleMedium),
                        Text(
                          tr(c, role),
                          style: const TextStyle(
                            color: KoottuColors.muted,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (canOpen)
                    Icon(
                      Icons.chevron_right,
                      semanticLabel: tr(c, 'workProfile'),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (canRemove)
          PopupMenuButton<String>(
            enabled: !busy,
            onSelected: (_) => act(() async {
              if (api.generation != generation ||
                  !await confirmDialog(c, 'removeMember', name) ||
                  !mounted ||
                  api.generation != generation) {
                return;
              }
              await api.request(
                'POST',
                '/memberships/${member['id']}/status',
                body: {'status': 'remove'},
              );
            }),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'remove',
                child: Text(
                  tr(c, 'removeMember'),
                  style: const TextStyle(color: KoottuColors.error),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget orderCard(Json o) {
    final c = context;
    final qty = o['quantity'] as int?;
    final quantity = orderQuantity(c, qty, o['unit']);
    final done = o['completed'] as int;
    final focus = GoRouterState.of(c).uri.queryParameters['focus'];
    final destination = '/orders/${o['id']}';
    void open() => c.push(
      focus != null && o['revision'] > 0 ? '$destination/$focus' : destination,
    );
    return Semantics(
      button: true,
      label:
          "${o['title']}, $quantity, ${tr(c, o['status'])}, $done ${tr(c, 'qualityAccepted')}",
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
                    [if (qty != null) quantity, tr(c, o['status'])].join(' · '),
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
    ).where((o) => !['cancelled', 'closed'].contains(o['status'])).toList();
    orders.sort(
      (a, b) => (a['status'] == 'in_production' ? 0 : 1).compareTo(
        b['status'] == 'in_production' ? 0 : 1,
      ),
    );
    final tiles = PairGrid([
      Tile(
        'newOrder',
        Icons.add_rounded,
        KoottuColors.green,
        Colors.white,
        () => c.push('/orders/new'),
      ),
      Tile(
        'allocate',
        Icons.groups_rounded,
        const Color(0xfff1e9f8),
        const Color(0xff79528c),
        () => c.push('/leader/orders?focus=plan'),
      ),
      Tile(
        'track',
        Icons.stacked_line_chart,
        const Color(0xffe4f1fa),
        const Color(0xff216699),
        () => c.push('/leader/orders?focus=production'),
      ),
      Tile(
        'payments',
        Icons.account_balance_wallet_outlined,
        KoottuColors.honey,
        KoottuColors.amber,
        () => c.push('/leader/orders?focus=accounts'),
      ),
    ]);
    return Load('/me/tasks?view=active', (inbox) {
      final requests = joinRequests(inbox);
      final tasks = List<Json>.from(
        inbox['items'],
      ).where((r) => r['status'] != 'done').toList();
      final otherTasks = tasks.where(
        (t) => requests.isEmpty || t['kind'] != 'join_requested',
      );
      final prompt = DashboardGreeting(
        api.me?['profile']['name'] ?? '',
        '${data['active_count'] ?? orders.length} ${tr(c, "activeOrders")} · ${inbox['active_count'] ?? tasks.length} ${tr(c, "pendingActions")}',
      );
      final blocks = StackList([
        heading(c, 'activeOrders'),
        if (orders.isEmpty)
          Panel(
            Row(
              children: [
                const Icon(
                  Icons.inventory_2_outlined,
                  color: KoottuColors.green,
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(tr(c, 'emptyOrders'))),
              ],
            ),
          ),
        for (final o in orders.take(2)) orderCard(o),
        if (otherTasks.isNotEmpty)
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
                  Expanded(child: Text(tr(c, otherTasks.first['kind']))),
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
          ...feedback,
          ...requests,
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
    final session = ref.watch(sessionProvider);
    final g = session.me?['group'];
    if (orderGeneration != session.generation || tab != 'orders') {
      orderPages.clear();
      orderGeneration = session.generation;
    }
    Widget content;
    if (tab == 'team') {
      content = Load(
        '/team',
        (data) => StackList([
          ...feedback,
          ...joinRequests(data),
          ActionButton(
            'invite',
            Icons.person_add_outlined,
            busy || g == null ? null : () => inviteMember(g),
          ),
          const SizedBox(height: 1),
          Row(
            children: [
              Expanded(child: heading(c, 'teamMembers')),
              Text(
                '${data['items'].length}',
                style: Theme.of(
                  c,
                ).textTheme.titleMedium?.copyWith(color: KoottuColors.green),
              ),
            ],
          ),
          Panel(
            Column(
              children: [
                for (final (index, member) in List<Json>.from(
                  data['items'],
                ).indexed) ...[
                  if (index > 0) const Divider(height: 1),
                  memberRow(member),
                ],
              ],
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          ),
          for (final invite in data['invites'] as List? ?? [])
            Panel(
              StackList([
                Row(
                  children: [
                    const Icon(
                      Icons.schedule_rounded,
                      color: KoottuColors.amber,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: subheading(c, 'pendingInvitation')),
                  ],
                ),
                Text(invite['email'], style: Theme.of(c).textTheme.bodyLarge),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 10,
                  children: [
                    Text(
                      [
                        tr(c, invite['role']),
                        if (invite['email_status'] != null)
                          tr(c, 'invite_email_${invite['email_status']}'),
                      ].join(' · '),
                      style: const TextStyle(color: KoottuColors.muted),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => act(() async {
                              final generation = api.generation;
                              if (!await confirmDialog(
                                    c,
                                    'revoke',
                                    invite['email'],
                                  ) ||
                                  !mounted ||
                                  generation != api.generation) {
                                return;
                              }
                              await api.request(
                                'POST',
                                '/invites/${invite['id']}/revoke',
                                body: {},
                              );
                            }),
                      child: Text(tr(c, 'revoke')),
                    ),
                  ],
                ),
              ], gap: 5),
              color: const Color(0xfffff7e5),
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            ),
          OutlinedButton.icon(
            label: Text(tr(c, 'policy'), textAlign: TextAlign.center),
            icon: const Icon(Icons.rule),
            onPressed: () => act(() async {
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
                if (members.isEmpty) throw const ApiIssue('needMember', 422);
                final w = await edit(c, 'weights', [
                  for (final m in members)
                    Input(
                      m['id'],
                      m['name'],
                      kind: 'int',
                      min: 1,
                      max: 10000000,
                    ),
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
      final path = orderPages.isEmpty
          ? '/orders'
          : '/orders?cursor=${Uri.encodeQueryComponent(orderPages.last)}';
      content = Load(
        path,
        (v) => StackList([
          ActionButton('newOrder', Icons.add, () => c.push('/orders/new')),
          if (v['items'].isEmpty) Notice(tr(c, 'emptyOrders')),
          for (final o in v['items']) orderCard(o),
          if (orderPages.isNotEmpty || v['next_cursor'] != null)
            Wrap(
              spacing: 8,
              children: [
                if (orderPages.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(() => orderPages.removeLast()),
                    child: Text(tr(c, 'previousPage')),
                  ),
                if (v['next_cursor'] case final String next)
                  TextButton(
                    onPressed: () => setState(() => orderPages.add(next)),
                    child: Text(tr(c, 'nextPage')),
                  ),
              ],
            ),
        ]),
        key: ValueKey(path),
      );
    } else {
      content = Load('/orders?view=active&limit=2', home, epoch: epoch);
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

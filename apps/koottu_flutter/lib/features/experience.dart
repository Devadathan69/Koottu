import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';

String _when(BuildContext c, String timestamp) {
  final value = DateTime.parse(timestamp).toLocal();
  final locale = MaterialLocalizations.of(c);
  return '${locale.formatFullDate(value)} · ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(value))}';
}

/// A read-only supplement to the server's existing feasibility calculation.
class ExperienceCapacity extends StatelessWidget {
  final Json experience;
  const ExperienceCapacity(this.experience, {super.key});

  @override
  Widget build(BuildContext c) {
    final workers = experience['workers'] as List;
    if (workers.isEmpty) return const SizedBox.shrink();
    return Panel(
      StackList([
        subheading(c, 'skillCapacity'),
        Text(
          taskLabel(c, experience['skill']),
          style: Theme.of(c).textTheme.titleMedium,
        ),
        Text(tr(c, 'capacityNote')),
        for (final worker in workers) ...[
          const Divider(),
          TextButton.icon(
            icon: const Icon(Icons.badge_outlined),
            label: Text(worker['name']),
            onPressed: () => c.push('/leader/team/${worker['member_id']}'),
          ),
          figure(c, tr(c, 'verifiedOrders'), worker['completed_orders']),
          figure(
            c,
            tr(c, 'availableUnits'),
            worker['available'] ?? tr(c, 'unknown'),
          ),
          figure(c, tr(c, 'committedUnits'), worker['committed']),
        ],
      ], gap: 4),
    );
  }
}

class ExperiencePage extends ConsumerStatefulWidget {
  final String? memberId;
  const ExperiencePage.group({super.key}) : memberId = null;
  const ExperiencePage.member(String id, {super.key}) : memberId = id;

  @override
  ConsumerState<ExperiencePage> createState() => _ExperiencePageState();
}

class _ExperiencePageState extends ConsumerState<ExperiencePage>
    with ApiActions {
  Session get api => ref.read(sessionProvider);
  String t(String key) => tr(context, key);

  Future<void> consent(String? current, {bool withdraw = false}) async {
    final generation = api.generation;
    String? name;
    if (withdraw) {
      if (!await confirmDialog(
        context,
        'withdrawProfile',
        t('consentChange'),
      )) {
        return;
      }
    } else {
      final result = await edit(context, 'allowProfile', [
        Input(
          'display_name',
          'approvedName',
          initial: current ?? '',
          maxLength: 60,
        ),
      ], submit: 'allow');
      if (result == null) return;
      name = result['display_name'];
    }
    if (!mounted || generation != api.generation) return;
    await api.request(
      'POST',
      '/me/capability-consent',
      body: {'display_name': name},
    );
  }

  Future<void> correct(Json item) async {
    final generation = api.generation;
    final fields = await edit(
      context,
      item['active'] ? 'excludeCredit' : 'restoreCredit',
      [const Input('reason', 'reason', kind: 'long')],
      submit: 'confirm',
    );
    if (fields == null || !mounted || generation != api.generation) return;
    await api.request(
      'POST',
      '/assignments/${item['assignment_id']}/experience',
      body: {
        'version': item['version'],
        'active': !item['active'],
        'reason': fields['reason'],
      },
    );
  }

  Future<void> createLink(String? memberId) async {
    final generation = api.generation;
    final fields = await edit(
      context,
      memberId == null ? 'shareGroupCard' : 'shareMemberCard',
      [
        Input(
          'days',
          'expiryDays',
          initial: '7',
          choices: const {'1': '1', '7': '7', '30': '30'},
        ),
      ],
      submit: 'createCardLink',
    );
    if (fields == null || !mounted || generation != api.generation) return;
    final result = await api.request(
      'POST',
      '/capability-links',
      body: {'member_id': ?memberId, 'days': int.parse(fields['days'])},
    );
    if (!mounted || generation != api.generation) return;
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(t('cardLink')),
        content: SingleChildScrollView(
          child: StackList([
            Text(t('cardLinkHint')),
            figure(d, t('expires'), _when(d, result['expires_at'])),
            SelectableText(result['url']),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(t('done'))),
          FilledButton(
            onPressed: () async {
              try {
                await Clipboard.setData(ClipboardData(text: result['url']));
                if (d.mounted) Navigator.pop(d);
              } on PlatformException {
                // The selectable URL stays available for manual copy.
                if (d.mounted) {
                  ScaffoldMessenger.of(
                    d,
                  ).showSnackBar(SnackBar(content: Text(t('selectToCopy'))));
                }
              }
            },
            child: Text(t('copyCardLink')),
          ),
        ],
      ),
    );
  }

  Future<void> revoke(Json link) async {
    final generation = api.generation;
    if (!await confirmDialog(
      context,
      'revoke',
      '${t("expires")} · ${_when(context, link["expires_at"])}',
    )) {
      return;
    }
    if (!mounted || generation != api.generation) return;
    await api.request(
      'POST',
      '/capability-links/${link['id']}/revoke',
      body: {},
    );
  }

  Widget links(List items) => StackList([
    subheading(context, 'activeCardLinks'),
    if (items.isEmpty) Text(t('noCardLinks')),
    for (final link in items)
      Panel(
        StackList([
          Text(
            t(
              link['member_id'] == null
                  ? 'groupCapabilities'
                  : 'individualCard',
            ),
          ),
          figure(context, t('expires'), _when(context, link['expires_at'])),
          Text(
            'ID · ${link['id']}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          OutlinedButton(
            onPressed: busy ? null : () => act(() => revoke(link)),
            child: Text(t('revoke')),
          ),
        ], gap: 5),
      ),
  ]);

  Widget sharing(Json profile, bool leader) {
    final name = profile['display_name'] as String?;
    return StackList([
      Panel(
        StackList([
          subheading(context, 'individualCard'),
          Text(t(leader ? 'leaderShareNote' : 'optInNote')),
          if (name != null) figure(context, t('approvedName'), name),
          if (leader && name != null)
            ActionButton(
              'shareMemberCard',
              Icons.link,
              busy ? null : () => act(() => createLink(profile['member_id'])),
            ),
          if (!leader) ...[
            if (name != null) Text(t('consentChange')),
            ActionButton(
              name == null ? 'allowProfile' : 'edit',
              Icons.badge_outlined,
              busy ? null : () => act(() => consent(name)),
              color: KoottuColors.plum,
            ),
            if (name != null)
              OutlinedButton(
                onPressed: busy
                    ? null
                    : () => act(() => consent(name, withdraw: true)),
                child: Text(t('withdrawProfile')),
              ),
          ],
        ]),
        color: KoottuColors.sky,
      ),
      if (name != null) links(profile['links']),
    ]);
  }

  Widget profile(Json data, bool leader) {
    final declared = (data['declared_skills'] as List).cast<String>();
    final verified = data['verified_skills'] as List;
    return StackList([
      Text(data['name'], style: Theme.of(context).textTheme.headlineSmall),
      Panel(
        StackList([
          subheading(context, 'declaredSkills'),
          Text(
            declared.isEmpty
                ? t('noSkills')
                : declared.map((s) => taskLabel(context, s)).join(' · '),
          ),
        ]),
      ),
      subheading(context, 'verifiedSkills'),
      Text(t('pointsRule')),
      if (verified.isEmpty) Notice(t('noVerifiedWork')),
      for (final skill in verified)
        Panel(
          StackList([
            Text(
              taskLabel(context, skill['skill']),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            figure(context, t('verifiedOrders'), skill['completed_orders']),
            figure(context, t('verifiedTasks'), skill['completed_assignments']),
            figure(context, t('skillPoints'), skill['points']),
          ], gap: 4),
          color: KoottuColors.leaf,
        ),
      sharing(data, leader),
      subheading(context, 'recentWork'),
      if (leader) Text(t('creditOnly')),
      if ((data['history'] as List).isEmpty) Text(t('noVerifiedWork')),
      for (final item in data['history'])
        Panel(
          StackList([
            Text(item['title'], style: Theme.of(context).textTheme.titleMedium),
            figure(
              context,
              taskLabel(context, item['skill']),
              item['quantity'],
            ),
            figure(context, t('date'), _when(context, item['completed_at'])),
            figure(context, t('inspection'), item['inspection_id']),
            if (!item['active']) Text(t('creditExcluded')),
            if (item['version'] > 1 && item['reason'] != null)
              figure(context, t('reason'), item['reason']),
            if (leader)
              OutlinedButton(
                onPressed: busy ? null : () => act(() => correct(item)),
                child: Text(
                  t(item['active'] ? 'excludeCredit' : 'restoreCredit'),
                ),
              ),
          ], gap: 5),
          color: item['active'] ? Colors.white : KoottuColors.honey,
        ),
    ]);
  }

  @override
  Widget build(BuildContext c) {
    final leader = ref.watch(sessionProvider.select((s) => s.role == 'leader'));
    final id = widget.memberId;
    return PageFrame(
      id == null ? 'groupCapabilities' : 'workProfile',
      StackList([
        ...feedback,
        Load(
          id == null
              ? '/capability-links'
              : '/members/${Uri.encodeComponent(id)}/experience',
          (data) => id == null
              ? StackList([
                  Notice(t('groupShareHint')),
                  ActionButton(
                    'shareGroupCard',
                    Icons.link,
                    busy ? null : () => act(() => createLink(null)),
                  ),
                  links(data['items']),
                ])
              : profile(data, leader),
          epoch: epoch,
        ),
      ]),
      color: leader ? KoottuColors.green : KoottuColors.plum,
    );
  }
}

/// Public links never enter Session.read, the offline cache or the outbox.
/// Recheck revocation while visible and fail closed on expiry or loss of access.
class CapabilityCard extends ConsumerStatefulWidget {
  final String token;
  const CapabilityCard(this.token, {super.key});

  @override
  ConsumerState<CapabilityCard> createState() => _CapabilityCardState();
}

class _CapabilityCardState extends ConsumerState<CapabilityCard> {
  late final AppLifecycleListener lifecycle;
  Timer? refresh, expiry;
  int generation = 0;
  Json? card;
  Object? failure;

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onResume: load, onHide: clear);
    load();
  }

  @override
  void didUpdateWidget(CapabilityCard old) {
    super.didUpdateWidget(old);
    if (old.token != widget.token) {
      clear();
      load();
    }
  }

  void clear([Object? error]) {
    generation++;
    refresh?.cancel();
    expiry?.cancel();
    setState(() {
      failure = error;
      card = null;
    });
  }

  Future<void> load() async {
    final requestId = ++generation;
    refresh?.cancel();
    if (failure != null) setState(() => failure = null);
    try {
      final data = await ref
          .read(sessionProvider)
          .request(
            'POST',
            '/capabilities/view',
            body: {'token': widget.token},
            renewSession: false,
          );
      if (!mounted || requestId != generation) return;
      final remaining = DateTime.parse(
        data['expires_at'],
      ).difference(DateTime.now());
      const unavailable = ApiIssue('capability_unavailable', 410);
      if (remaining <= Duration.zero) return clear(unavailable);
      expiry?.cancel();
      expiry = Timer(remaining, () => clear(unavailable));
      refresh = Timer(const Duration(seconds: 30), load);
      setState(() => card = data);
    } catch (error) {
      if (mounted && requestId == generation) clear(error);
    }
  }

  @override
  void dispose() {
    lifecycle.dispose();
    refresh?.cancel();
    expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final data = card;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: const Text('Koottu'),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (failure != null)
                  StackList([
                    Notice(humanError(c, failure), error: true),
                    ActionButton('retry', Icons.refresh, load),
                  ])
                else if (data == null)
                  const LinearProgressIndicator()
                else
                  StackList([
                    Text(
                      data['group_name'],
                      style: Theme.of(c).textTheme.headlineSmall,
                    ),
                    if (data['display_name'] != null)
                      Text(
                        data['display_name'],
                        style: Theme.of(c).textTheme.titleLarge,
                      ),
                    subheading(c, 'verifiedSkills'),
                    if ((data['skills'] as List).isEmpty)
                      Notice(tr(c, 'noVerifiedWork')),
                    for (final skill in data['skills'])
                      Panel(
                        StackList([
                          Text(
                            taskLabel(c, skill['skill']),
                            style: Theme.of(c).textTheme.titleMedium,
                          ),
                          figure(
                            c,
                            tr(c, 'verifiedOrders'),
                            skill['completed_orders'],
                          ),
                        ]),
                        color: KoottuColors.sky,
                      ),
                    figure(c, tr(c, 'expires'), _when(c, data['expires_at'])),
                  ]),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/notification_route.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'voice.dart';
import 'onboarding.dart';
import 'mobile_challenge.dart';

class Utilities extends ConsumerStatefulWidget {
  final String page;
  const Utilities(this.page, {super.key});
  @override
  ConsumerState<Utilities> createState() => _UtilitiesState();
}

class _UtilitiesState extends ConsumerState<Utilities> with ApiActions {
  String taskView = 'active';
  String? taskScope;
  final taskPages = <String>[];
  Session get api => ref.read(sessionProvider);
  String t(String k) => tr(context, k);

  Input businessTypeInput({String initial = ''}) => Input(
    'business_type',
    'businessType',
    initial: initial,
    required: false,
    maxLength: 80,
    suggestions: [
      t('businessRestaurant'),
      t('businessBagMaking'),
      t('businessTailoring'),
      t('businessFoodProducts'),
      t('businessHandicrafts'),
    ],
  );

  Future<void> editBusinessType(Json group) async {
    final session = api;
    final generation = session.generation;
    final values = await edit(context, 'editBusinessType', [
      businessTypeInput(initial: group['business_type'] ?? ''),
    ], submit: 'done');
    if (values == null ||
        !mounted ||
        session.generation != generation ||
        session.me?['group']?['id'] != group['id']) {
      return;
    }
    await act(() async {
      await session.request(
        'POST',
        '/groups/${group['id']}/business-type',
        body: values,
      );
      await session.identity();
    });
  }

  Future<void> editQuietHours() async {
    final session = api;
    final owner = session.person;
    final prefs = session.preferences;
    final hours = {
      for (var i = 0; i < 24; i++)
        '$i': TimeOfDay(hour: i, minute: 0).format(context),
    };
    final values = await edit(context, 'quietHours', [
      Input(
        'start',
        'quietStart',
        initial: '${prefs['quiet_start'] ?? 21}',
        choices: hours,
      ),
      Input(
        'end',
        'quietEnd',
        initial: '${prefs['quiet_end'] ?? 8}',
        choices: hours,
      ),
      Input('zone', 'timeZone', initial: prefs['timezone'] ?? 'Asia/Kolkata'),
    ]);
    if (values == null ||
        !mounted ||
        session.person != owner ||
        session.token == null) {
      return;
    }
    await act(() async {
      await session.request(
        'POST',
        '/me/preferences',
        body: {
          'quiet_start': int.parse(values['start']),
          'quiet_end': int.parse(values['end']),
          'timezone': values['zone'],
        },
      );
      await session.identity();
    });
  }

  Future<void> export(bool group) async {
    final data = await api.request(
      'GET',
      group ? '/group/export' : '/me/export',
    );
    await FilePicker.saveFile(
      fileName: group ? 'Koottu-group.json' : 'Koottu-account.json',
      bytes: Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(data)),
      ),
    );
  }

  Widget reminder(Json task, Session session) {
    final kind = task['kind'] as String;
    final headline = t(kind) == kind ? t('taskUnknown') : t(kind);
    final order = task['order_title'] as String?;
    final note = task['status'] == 'done';
    final DateTime? due = DateTime.tryParse(task['due_at']?.toString() ?? '');
    final late =
        !note &&
        (task['status'] == 'overdue' ||
            (due != null && due.isBefore(DateTime.now())));
    final location = taskDestination(session.role, task);
    final destination = switch (location) {
      '/leader/team' => 'taskTeam',
      '/member/earnings' => 'myEarnings',
      '/consent' => 'taskCurrent',
      String route when route.startsWith('/member/work') => 'myWork',
      String route when route.endsWith('/accounts') => 'payments',
      String route when route.endsWith('/changes') => 'flowReviewChange',
      String route when route.startsWith('/orders/') => 'taskOrder',
      _ => 'open',
    };
    final accent = late
        ? KoottuColors.amber
        : session.role == 'member'
        ? KoottuColors.plum
        : KoottuColors.green;
    String? reviewTime;
    if (!note && due != null) {
      // This is the reminder deadline, not the order's delivery date.
      final at = due.toLocal();
      final local = MaterialLocalizations.of(context);
      final clock = local.formatTimeOfDay(
        TimeOfDay.fromDateTime(at),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );
      reviewTime = t(
        late ? 'taskReminderLate' : 'taskReminderAt',
      ).replaceAll('{time}', '${local.formatMediumDate(at)} · $clock');
    }
    return Panel(
      StackList([
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              note
                  ? Icons.task_alt_rounded
                  : late
                  ? Icons.alarm_rounded
                  : Icons.notifications_none_rounded,
              color: accent,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    headline,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (order != null && order.isNotEmpty)
                    Text(order, style: Theme.of(context).textTheme.bodyLarge),
                  if (reviewTime != null)
                    Text(
                      reviewTime,
                      style: TextStyle(
                        color: accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        if (task['summary'] != null)
          for (final e in (task['summary'] as Map).entries)
            figure(
              context,
              t(e.key) == e.key ? t('taskUnknown') : t(e.key),
              e.value,
            ),
        if (session.simpleMode && !note)
          ReadAloud(
            [
              headline,
              ?reviewTime,
              if (location != null) t(destination),
            ].join('. '),
          ),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (location != null)
              FilledButton.tonalIcon(
                onPressed: () => context.push(location),
                icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                label: Text(t(destination)),
              ),
            if (!note)
              TextButton(
                onPressed: busy
                    ? null
                    : () => act(() async {
                        await api.request(
                          'POST',
                          '/tasks/${task['id']}/acknowledge',
                          body: {},
                        );
                      }),
                child: Text(t('acknowledge')),
              ),
          ],
        ),
      ], gap: 9),
    );
  }

  @override
  Widget build(BuildContext c) {
    final p = widget.page;
    final session = ref.watch(sessionProvider);
    Widget pane;
    if (p == 'inbox') {
      final scope = '${session.person}/${session.me?['group']?['id']}';
      if (taskScope != scope) {
        taskScope = scope;
        taskPages.clear();
        taskView = 'active';
      }
      final path = Uri(
        path: '/me/tasks',
        queryParameters: {
          'view': taskView,
          if (taskPages.isNotEmpty) 'after': taskPages.last,
        },
      ).toString();
      pane = StackList([
        Wrap(
          spacing: 8,
          children: [
            for (final view in ['active', 'history'])
              ChoiceChip(
                label: Text(t(view == 'active' ? 'staffTasks' : 'taskHistory')),
                selected: taskView == view,
                onSelected: (_) => setState(() {
                  taskView = view;
                  taskPages.clear();
                }),
              ),
          ],
        ),
        Load(
          path,
          (v) => StackList([
            figure(c, t('staffTasks'), v['active_count']),
            if (v['items'].isEmpty)
              Panel(
                StackList([
                  const WorkflowArt(ArtScene.inbox),
                  Text(
                    t(taskView == 'active' ? 'emptyTasks' : 'taskHistoryEmpty'),
                    style: Theme.of(c).textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                ]),
              )
            else ...[
              if (taskView == 'active')
                Text(
                  t('taskDetailsHint'),
                  style: const TextStyle(color: KoottuColors.muted),
                ),
              for (final task in v['items']) reminder(task, session),
            ],
            if (taskPages.isNotEmpty || v['next_cursor'] != null)
              Wrap(
                spacing: 8,
                children: [
                  if (taskPages.isNotEmpty)
                    TextButton(
                      onPressed: () => setState(() => taskPages.removeLast()),
                      child: Text(t('previousPage')),
                    ),
                  if (v['next_cursor'] is String)
                    TextButton(
                      onPressed: () =>
                          setState(() => taskPages.add(v['next_cursor'])),
                      child: Text(t('nextPage')),
                    ),
                ],
              ),
          ]),
          key: ValueKey('$scope/$path'),
          epoch: epoch,
        ),
      ]);
    } else if (p == 'sync') {
      pane = FutureBuilder<List<Json>>(
        key: ValueKey(session.generation),
        future: api.queue(),
        builder: (c, s) => StackList([
          Text(t('syncHint')),
          if (s.hasError)
            Notice(humanError(c, s.error), error: true)
          else if (!s.hasData)
            const LinearProgressIndicator()
          else if (s.data!.isEmpty)
            Panel(
              StackList([
                const WorkflowArt(ArtScene.synced, height: 82),
                Text(
                  t('emptyQueue'),
                  textAlign: TextAlign.center,
                  style: Theme.of(c).textTheme.titleMedium,
                ),
              ]),
            )
          else
            for (final i in s.data!)
              Panel(
                StackList([
                  if (i['progress'] != null)
                    figure(c, t('newUnits'), i['progress']['delta'])
                  else
                    Text(
                      t(i['kind'] == 'audio' ? 'recordVoice' : 'buyerRequest'),
                    ),
                  Text(
                    '${t(i['state'])} · v${i['progress']?['revision'] ?? '—'}',
                  ),
                  if (i['reason'] != null) Text(t(i['reason'])),
                  if (i['state'] == 'conflict')
                    TextButton(
                      onPressed: () => c.push('/member/work'),
                      child: Text(t('reviewWork')),
                    ),
                ]),
              ),
          ActionButton(
            'syncNow',
            Icons.sync,
            () => act(() => api.synchronize(retryFailed: true)),
          ),
        ]),
      );
    } else {
      final group = session.me?['group'] as Json?;
      pane = StackList([
        Panel(
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.language, color: KoottuColors.green),
                  const SizedBox(width: 12),
                  Flexible(child: Text(t('language'))),
                ],
              ),
              const LanguageMenu(),
            ],
          ),
        ),
        const SimpleModeControl(),
        if (session.simpleMode && session.token != null)
          ReadAloud(t('simpleSpokenHelp'), label: 'simpleGuide'),
        if (session.token != null) ...[
          if (!session.simpleMode)
            ReadAloud(t('welcome'), label: 'audioPreview'),
          if (session.phoneEnabled && !session.demo)
            _LinkMobile(key: ValueKey(session.generation)),
          if (group != null)
            Panel(
              StackList([
                Text(group['name'], style: Theme.of(c).textTheme.titleMedium),
                figure(
                  c,
                  t('businessType'),
                  group['business_type'] ?? t('businessTypeUnset'),
                ),
                if (session.role == 'leader')
                  TextButton.icon(
                    icon: const Icon(Icons.edit_outlined),
                    label: Text(t('editBusinessType')),
                    onPressed: busy ? null : () => editBusinessType(group),
                  ),
              ]),
            ),
          if (group != null)
            Panel(
              StackList([
                subheading(c, 'notifications'),
                Text(t('notificationHint')),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t('allowNotifications')),
                  value: api.me?['profile']?['preferences']?['notify'] == true,
                  onChanged: busy
                      ? null
                      : (on) => act(() async {
                          if (on) await api.configurePush(true);
                          await api.request(
                            'POST',
                            '/me/preferences',
                            body: {'notify': on},
                          );
                          await api.identity();
                          if (!on) await api.configurePush(false);
                        }),
                ),
                if (api.preferences['notify'] == true)
                  TextButton.icon(
                    icon: const Icon(Icons.notifications_active_outlined),
                    label: Text(t('registerThisDevice')),
                    onPressed: busy
                        ? null
                        : () => act(() async {
                            await api.configurePush(true);
                            if (c.mounted) {
                              ScaffoldMessenger.of(c).showSnackBar(
                                SnackBar(content: Text(t('deviceRegistered'))),
                              );
                            }
                          }),
                  ),
                TextButton.icon(
                  icon: const Icon(Icons.bedtime_outlined),
                  label: Text(t('quietHours')),
                  onPressed: busy ? null : editQuietHours,
                ),
              ]),
            ),
          if (session.token != null)
            ActionButton(
              'createGroup',
              Icons.group_add_outlined,
              () => act(() async {
                final f = await edit(c, 'createGroup', [
                  const Input('name', 'groupName'),
                  businessTypeInput(),
                  const Input('production_type', 'product'),
                  const Input('steps', 'workflowSteps'),
                  const Input('bottleneck', 'limitingStage'),
                ]);
                if (f != null) {
                  final steps = (f['steps'] as String)
                      .split(',')
                      .map((s) => s.trim())
                      .where((s) => s.isNotEmpty)
                      .toList();
                  if (!steps.contains(f['bottleneck']) ||
                      steps.toSet().length != steps.length) {
                    throw const ApiIssue('reviewStages', 422);
                  }
                  final r = await api.request(
                    'POST',
                    '/groups',
                    body: {...f, 'steps': steps},
                  );
                  await api.selectGroup(r['id']);
                  if (c.mounted) c.go(landing(api.role));
                }
              }),
            ),
          if ((api.me?['memberships'] as List? ?? []).length > 1)
            ActionButton(
              'switchGroup',
              Icons.swap_horiz,
              () => act(() async {
                final f = await edit(c, 'switchGroup', [
                  Input(
                    'id',
                    'groupName',
                    choices: {
                      for (final m in api.me!['memberships'])
                        m['group_id']: m['name'],
                    },
                  ),
                ]);
                if (f != null) await api.selectGroup(f['id']);
              }),
            ),
          ActionButton(
            'joinGroup',
            Icons.person_add_alt_outlined,
            busy
                ? null
                : () => act(() async {
                    final f = await edit(c, 'joinGroup', [
                      const Input('token', 'inviteCode'),
                    ]);
                    if (f != null && c.mounted) {
                      final code = api.invitationCode(f['token']);
                      c.push('/invite/$code');
                    }
                  }),
          ),
          ActionButton(
            'exportAccount',
            Icons.download_outlined,
            () => act(() => export(false)),
          ),
          if (api.role == 'leader')
            ActionButton(
              'exportGroup',
              Icons.download,
              () => act(() => export(true)),
            ),
          if (api.me?['group'] != null)
            TextButton(
              onPressed: () => act(() async {
                if (!await confirmDialog(c, 'leaveGroup', t('leaveGroup'))) {
                  return;
                }
                await api.request(
                  'POST',
                  '/memberships/${api.person}/status',
                  body: {'status': 'leave'},
                );
                await api.clearGroup();
                if (c.mounted) c.go('/settings');
              }),
              child: Text(t('leaveGroup')),
            ),
          TextButton(
            onPressed: () => act(() async {
              if (!await confirmDialog(
                c,
                'removeAccount',
                t('removalNotice'),
              )) {
                return;
              }
              await api.request('POST', '/me/removal', body: {'confirm': true});
              await api.signOut();
              if (c.mounted) c.go('/welcome');
            }),
            child: Text(t('removeAccount')),
          ),
          ActionButton(
            'signOut',
            Icons.logout,
            () => act(() async {
              if (!await confirmDialog(c, 'signOut', t('signOutHint'))) return;
              await api.signOut();
              if (c.mounted) c.go('/welcome');
            }),
            color: KoottuColors.plum,
          ),
        ],
      ]);
    }
    return PageFrame(
      p,
      StackList([...feedback, pane]),
      color: session.role == 'member' ? KoottuColors.plum : KoottuColors.green,
    );
  }
}

class _LinkMobile extends ConsumerStatefulWidget {
  const _LinkMobile({super.key});

  @override
  ConsumerState<_LinkMobile> createState() => _LinkMobileState();
}

class _LinkMobileState extends ConsumerState<_LinkMobile> {
  bool editing = false;
  bool busy = false;

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final linked = session.me?['phone_linked'] == true;
    if (linked) {
      return Panel(
        Row(
          children: [
            const Icon(Icons.verified_outlined, color: KoottuColors.green),
            const SizedBox(width: 10),
            Expanded(child: Text(tr(context, 'mobileLinked'))),
          ],
        ),
        color: KoottuColors.leaf,
      );
    }
    return Panel(
      StackList([
        subheading(context, 'mobileSignIn'),
        Text(tr(context, 'linkMobileDetail')),
        MobileChallenge(
          active: editing,
          onBusy: (value) => setState(() => busy = value),
          send: (phone) => session.linkMobile(phone),
          verify: (phone, code) => session.linkMobile(phone, code: code),
        ),
        if (editing)
          TextButton(
            onPressed: busy ? null : () => setState(() => editing = false),
            child: Text(tr(context, 'cancel')),
          )
        else
          OutlinedButton.icon(
            icon: const Icon(Icons.add_call),
            onPressed: () => setState(() => editing = true),
            label: Text(tr(context, 'linkMobile')),
          ),
      ]),
    );
  }
}

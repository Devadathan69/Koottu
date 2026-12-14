import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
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
            if (v['items'].isEmpty) Notice(t('emptyTasks')),
            for (final task in v['items'])
              Panel(
                StackList([
                  subheading(c, task['kind']),
                  Text(
                    '${t(task['status'])} · ${task['due_at'].toString().split('T').first}',
                  ),
                  if (task['summary'] != null)
                    for (final e in (task['summary'] as Map).entries)
                      figure(c, t(e.key), e.value),
                  if (task['order_id'] != null)
                    TextButton(
                      onPressed: () {
                        if (task['kind'].toString().startsWith('assistance') ||
                            task['kind'] == 'assisted_draft_prepared') {
                          c.push('/consent');
                        } else if (api.role == 'leader') {
                          c.push('/orders/${task['order_id']}');
                        } else {
                          c.push('/member/work');
                        }
                      },
                      child: Text(t('open')),
                    ),
                  if (task['status'] != 'done')
                    TextButton(
                      onPressed: () => act(() async {
                        await api.request(
                          'POST',
                          '/tasks/${task['id']}/acknowledge',
                          body: {},
                        );
                      }),
                      child: Text(t('acknowledge')),
                    ),
                ]),
              ),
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
        future: api.queue(),
        builder: (c, s) => StackList([
          Text(t('syncHint')),
          if (s.hasError)
            Notice(humanError(c, s.error), error: true)
          else if (!s.hasData)
            const LinearProgressIndicator()
          else if (s.data!.isEmpty)
            Notice(t('emptyQueue'))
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
        if (session.token != null) ...[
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
            () => act(() async {
              final f = await edit(c, 'joinGroup', [
                const Input('token', 'inviteCode'),
                Input(
                  'decision',
                  'decision',
                  choices: {'accept': t('accept'), 'decline': t('decline')},
                ),
              ]);
              if (f != null) {
                final r = await api.request(
                  'POST',
                  '/invites/respond',
                  body: f,
                );
                if (f['decision'] == 'accept') {
                  await api.selectGroup(r['group_id']);
                  if (c.mounted) c.go(landing(api.role));
                }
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

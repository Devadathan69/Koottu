import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'onboarding.dart';

class PilotIdentity extends ConsumerStatefulWidget {
  final String? invite, next;
  const PilotIdentity({this.invite, this.next, super.key});
  @override
  ConsumerState<PilotIdentity> createState() => _PilotState();
}

class _PilotState extends ConsumerState<PilotIdentity> with ApiActions {
  final name = TextEditingController();
  bool accepted = false;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final s = ref.watch(sessionProvider), invite = widget.invite;
    if (invite != null) {
      final String code;
      try {
        code = s.invitationCode(invite);
      } on ApiIssue catch (e) {
        return PageFrame('joinGroup', Notice(humanError(c, e), error: true));
      }
      if (s.token == null) {
        return PageFrame(
          'joinGroup',
          StackList([
            Text(tr(c, 'invitePrivacy')),
            ActionButton(
              'verifyIdentity',
              Icons.login,
              () => c.go(_signIn(code)),
            ),
          ]),
        );
      }
      return PageFrame(
        'joinGroup',
        _Invitation(
          key: ValueKey((code, s.generation)),
          session: s,
          code: code,
          // Signing out or selecting the joined group changes the session
          // generation and disposes the preview before navigation finishes.
          navigate: (path) {
            if (mounted &&
                widget.invite == invite &&
                ModalRoute.of(context)?.isCurrent == true) {
              context.go(path);
            }
          },
        ),
      );
    }
    return PageFrame(
      'privacyTitle',
      StackList([
        Text(tr(c, 'privacyNotice')),
        TextField(
          controller: name,
          decoration: InputDecoration(labelText: tr(c, 'displayName')),
        ),
        CheckboxListTile(
          value: accepted,
          title: Text(tr(c, 'consentCheck')),
          onChanged: (v) => setState(() => accepted = v == true),
        ),
        ...feedback,
        ActionButton(
          'continueLabel',
          Icons.check,
          !accepted || busy
              ? null
              : () => act(() async {
                  await s.request(
                    'POST',
                    '/me/consent',
                    body: {
                      'name': name.text.trim(),
                      'version': 'pilot-1',
                      'locale': s.language,
                      'agree': true,
                    },
                  );
                  await s.identity();
                  if (!c.mounted) return;
                  final next = widget.next;
                  c.go(
                    next != null &&
                            next.startsWith('/') &&
                            !next.startsWith('//')
                        ? next
                        : (s.me?['group'] == null
                              ? '/settings'
                              : landing(s.role)),
                  );
                }),
        ),
        TextButton(
          onPressed: () => act(() async {
            await s.signOut();
            if (c.mounted) c.go('/welcome');
          }),
          child: Text(tr(c, 'signOut')),
        ),
      ]),
    );
  }
}

String _signIn(String code, [String? channel]) => Uri(
  path: '/sign-in/member',
  queryParameters: {'next': '/invite/$code', 'channel': ?channel},
).toString();

class _Invitation extends StatefulWidget {
  final Session session;
  final String code;
  final ValueChanged<String> navigate;
  const _Invitation({
    required this.session,
    required this.code,
    required this.navigate,
    super.key,
  });

  @override
  State<_Invitation> createState() => _InvitationState();
}

class _InvitationState extends State<_Invitation> with ApiActions {
  int? generation;
  Json? preview;
  bool confirming = false;
  bool get current => mounted && widget.session.generation == generation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Selecting the joined group rebuilds the outgoing route during its
    // exit animation. Do not open the consumed invitation a second time.
    if (generation != null || ModalRoute.isCurrentOf(context) == false) return;
    generation = widget.session.generation;
    load();
  }

  void load() => act(() async {
    preview = null;
    confirming = false;
    final data = await widget.session.request(
      'POST',
      '/invites/preview',
      body: {'token': widget.code},
    );
    if (!current) return;
    if (!const {'email', 'phone'}.contains(data['channel']) ||
        data['matches'] is! bool) {
      throw const ApiIssue('request_failed', 502);
    }
    preview = data;
  });

  void requestJoin() => act(() async {
    if (!current || !confirming || preview == null) return;
    final s = widget.session, code = widget.code, data = preview!;
    // A lost reply may have created a request. Require a fresh preview
    // before offering another attempt, and reuse the original receipt.
    confirming = false;
    preview = null;
    final reply = await s.request(
      'POST',
      '/invites/request',
      body: {'token': code, 'expected_contact': data['contact']},
      key: uuid.v5(
        Namespace.url.value,
        'koottu/invite/${s.person}/$code/request/${data['contact']}',
      ),
    );
    if (!current) return;
    if (reply['status'] != 'pending') {
      throw const ApiIssue('request_failed', 502);
    }
    preview = {...data, 'request_status': 'pending', 'can_request': false};
  });

  void respond(String decision) => act(() async {
    if (!current) return;
    final s = widget.session, navigate = widget.navigate, person = s.person;
    try {
      await s.respondToInvite(widget.code, decision);
    } on ApiIssue catch (e) {
      if (e.code == 'invite_invalid') preview = null;
      rethrow;
    }
    if (s.token != null && s.person == person) navigate(landing(s.role));
  });

  void switchAccount(String channel) => act(() async {
    if (!current) return;
    final s = widget.session, navigate = widget.navigate, code = widget.code;
    await s.signOut(discardWork: false);
    if (s.token == null) navigate(_signIn(code, channel));
  });

  @override
  Widget build(BuildContext c) {
    final data = preview;
    if (data == null) {
      return StackList([
        ...feedback,
        if (!busy) ActionButton('retry', Icons.refresh, load),
      ]);
    }
    final channel = data['channel'] as String;
    final status = data['request_status'], contact = data['contact'];
    final matches = data['matches'] == true;
    final approved = status == 'approved';
    final canRequest =
        !matches &&
        status == null &&
        data['role'] == 'member' &&
        data['can_request'] == true &&
        contact is String &&
        contact.trim().isNotEmpty;
    return StackList([
      if (data['role'] is String) figure(c, tr(c, 'role'), tr(c, data['role'])),
      ...feedback,
      if (approved || matches) ...[
        Text(tr(c, approved ? 'inviteRequestApproved' : 'invitePrivacy')),
        ActionButton(
          approved ? 'continueLabel' : 'accept',
          Icons.group_add,
          busy ? null : () => respond('accept'),
        ),
      ] else if (status == 'pending') ...[
        Notice(tr(c, 'inviteRequestPending')),
        ActionButton('inviteCheckStatus', Icons.refresh, busy ? null : load),
      ] else if (canRequest && confirming) ...[
        Text(tr(c, 'inviteRequestConsent').replaceAll('{contact}', contact)),
        ActionButton('confirm', Icons.send_outlined, busy ? null : requestJoin),
        TextButton(
          onPressed: busy ? null : () => setState(() => confirming = false),
          child: Text(tr(c, 'cancel')),
        ),
      ] else ...[
        if (status == 'declined') Notice(tr(c, 'inviteRequestDeclined')),
        Text(
          tr(c, channel == 'email' ? 'inviteMatchEmail' : 'inviteMatchPhone'),
        ),
        ActionButton(
          'useAnotherAccount',
          Icons.switch_account_outlined,
          busy ? null : () => switchAccount(channel),
        ),
        if (canRequest)
          OutlinedButton.icon(
            onPressed: busy ? null : () => setState(() => confirming = true),
            icon: const Icon(Icons.group_add_outlined),
            label: Text(tr(c, 'inviteRequestJoin')),
          ),
      ],
      if (!approved && (matches || status == 'pending'))
        TextButton(
          onPressed: busy ? null : () => switchAccount(channel),
          child: Text(tr(c, 'useAnotherAccount')),
        ),
      if (!approved && matches)
        TextButton(
          onPressed: busy ? null : () => respond('decline'),
          child: Text(tr(c, 'decline')),
        ),
    ]);
  }
}

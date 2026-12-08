import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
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
    final s = ref.watch(sessionProvider), code = widget.invite;
    if (code != null) {
      final signIn =
          '/sign-in/member?next=${Uri.encodeComponent('/invite/$code')}';
      return PageFrame(
        'joinGroup',
        StackList([
          Text(tr(c, 'invitePrivacy')),
          ...feedback,
          ActionButton(
            s.token == null ? 'verifyIdentity' : 'accept',
            Icons.group_add,
            busy
                ? null
                : () => act(() async {
                    if (s.token == null) {
                      c.go(signIn);
                      return;
                    }
                    final r = await s.request(
                      'POST',
                      '/invites/respond',
                      body: {'token': code, 'decision': 'accept'},
                    );
                    await s.selectGroup(r['group_id']);
                    if (c.mounted) c.go(landing(s.role));
                  }),
          ),
          if (s.token != null)
            TextButton(
              onPressed: busy
                  ? null
                  : () => act(() async {
                      await s.signOut(discardWork: false);
                      if (c.mounted) c.go(signIn);
                    }),
              child: Text(tr(c, 'useAnotherAccount')),
            ),
          if (s.token != null)
            TextButton(
              onPressed: busy
                  ? null
                  : () => act(() async {
                      await s.request(
                        'POST',
                        '/invites/respond',
                        body: {'token': code, 'decision': 'decline'},
                      );
                      if (c.mounted) c.go(landing(s.role));
                    }),
              child: Text(tr(c, 'decline')),
            ),
        ]),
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

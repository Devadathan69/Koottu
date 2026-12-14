import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';
import 'mobile_challenge.dart';

String landing(String role) => switch (role) {
  'leader' => '/leader/home',
  'member' => '/member/home',
  'operator' => '/assist',
  _ => '/buyer',
};
const roleKeys = {
  'leader': 'groupLeader',
  'member': 'shgMember',
  'buyer': 'buyer',
  'operator': 'cafe',
};
const roleColors = {
  'leader': KoottuColors.green,
  'member': KoottuColors.plum,
  'buyer': KoottuColors.blue,
  'operator': KoottuColors.amber,
};

class LanguageMenu extends ConsumerWidget {
  const LanguageMenu({super.key});
  @override
  Widget build(BuildContext c, WidgetRef ref) => PopupMenuButton<String>(
    tooltip: tr(c, 'language'),
    onSelected: (v) async {
      try {
        await ref.read(sessionProvider).setLanguage(v);
      } catch (e) {
        if (c.mounted) {
          ScaffoldMessenger.of(
            c,
          ).showSnackBar(SnackBar(content: Text(humanError(c, e))));
        }
      }
    },
    itemBuilder: (_) => [
      for (final e in {'en': 'English', 'ml': 'മലയാളം', 'hi': 'हिन्दी'}.entries)
        PopupMenuItem(value: e.key, child: Text(e.value)),
    ],
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.language, size: 20),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              {'en': 'English', 'ml': 'മലയാളം', 'hi': 'हिन्दी'}[ref
                      .watch(sessionProvider)
                      .language] ??
                  'English',
            ),
          ),
          const Icon(Icons.expand_more, size: 18),
        ],
      ),
    ),
  );
}

class Welcome extends ConsumerWidget {
  const Welcome({super.key});
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    void choose(String role) => c.push(
      role == 'buyer'
          ? '/buyer'
          : role == 'operator'
          ? '/assist'
          : '/sign-in/$role',
    );
    final tiles = PairGrid([
      Tile(
        'groupLeader',
        'leaderHint',
        Icons.groups_outlined,
        KoottuColors.lavender,
        KoottuColors.voice,
        () => choose('leader'),
      ),
      Tile(
        'shgMember',
        'memberHint',
        Icons.person_outline,
        KoottuColors.leaf,
        KoottuColors.green,
        () => choose('member'),
      ),
      Tile(
        'buyer',
        'buyerHint',
        Icons.inventory_2_outlined,
        KoottuColors.sky,
        KoottuColors.blue,
        () => choose('buyer'),
      ),
      Tile(
        'cafe',
        'assistedHint',
        Icons.storefront_outlined,
        KoottuColors.honey,
        KoottuColors.amber,
        () => choose('operator'),
      ),
    ]);
    final brand = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Image.asset(
          'assets/mark.webp',
          width: 52,
          height: 50,
          excludeFromSemantics: true,
        ),
        const SizedBox(width: 9),
        const Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Koottu',
                  style: TextStyle(
                    color: KoottuColors.word,
                    fontSize: 30,
                    height: 1.06,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  'കൂട്ട്',
                  style: TextStyle(color: KoottuColors.word, fontSize: 14),
                ),
              ],
            ),
          ),
        ),
      ],
    );
    final intro = Column(
      children: [
        Image.asset(
          'assets/welcome.webp',
          width: 450,
          fit: BoxFit.contain,
          excludeFromSemantics: true,
        ),
        const SizedBox(height: 14),
        Text(
          tr(c, 'welcome'),
          textAlign: TextAlign.center,
          style: Theme.of(c).textTheme.headlineMedium,
        ),
        const SizedBox(height: 7),
        Text(
          tr(c, 'tagline'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 16, color: KoottuColors.muted),
        ),
      ],
    );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: LayoutBuilder(
                builder: (c, box) {
                  final wide = box.maxWidth >= 800;
                  return StackList([
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      children: [brand, const LanguageMenu()],
                    ),
                    SizedBox(height: wide ? 22 : 0),
                    if (wide)
                      Panel(
                        Row(
                          children: [
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.all(18),
                                child: intro,
                              ),
                            ),
                            const SizedBox(width: 32),
                            Expanded(
                              child: StackList([
                                heading(c, 'chooseRole'),
                                tiles,
                              ]),
                            ),
                          ],
                        ),
                        padding: const EdgeInsets.all(32),
                      )
                    else ...[
                      intro,
                      tiles,
                    ],
                    if (developerDemo && ref.watch(sessionProvider).demo)
                      Center(
                        child: Text(
                          tr(c, 'syntheticDemo'),
                          style: const TextStyle(
                            color: KoottuColors.muted,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    if (!wide)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.asset(
                          'assets/landscape.webp',
                          height: 46,
                          fit: BoxFit.cover,
                          excludeFromSemantics: true,
                        ),
                      ),
                  ], gap: 14);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SignIn extends ConsumerStatefulWidget {
  final String role;
  final String? next;
  const SignIn(this.role, {this.next, super.key});
  @override
  ConsumerState<SignIn> createState() => _SignInState();
}

class _SignInState extends ConsumerState<SignIn> with ApiActions {
  final mail = TextEditingController(), pass = TextEditingController();
  @override
  void dispose() {
    otp.dispose();
    mail.dispose();
    pass.dispose();
    super.dispose();
  }

  String? selectedMode;
  String? sentTo;
  bool sendingSms = false;
  final otp = TextEditingController();

  void switchMode(String option) {
    if (busy || (ref.read(sessionProvider).phoneEnabled && sendingSms)) return;
    setState(() {
      selectedMode = option;
      sentTo = null;
      otp.clear();
      pass.clear();
      error = null;
    });
  }

  Future<void> afterLogin() async {
    if (!mounted) return;
    final s = ref.read(sessionProvider);
    String destination = widget.next ?? landing(s.role);
    final membership = (s.me?['memberships'] as List? ?? []).where(
      (m) => m['role'] == widget.role,
    );
    if (widget.next == null && widget.role != 'buyer') {
      if (membership.isEmpty) {
        destination = '/settings';
      } else {
        if (s.role != widget.role) {
          await s.selectGroup(membership.first['group_id']);
        }
        destination = landing(s.role);
      }
    }
    if (!mounted) return;
    cgo(
      s.me?['needs_consent'] == true
          ? '/privacy?next=${Uri.encodeComponent(destination)}'
          : destination,
    );
  }

  Future<void> login(String email, String password) async {
    await ref.read(sessionProvider).login(email, password);
    await afterLogin();
  }

  void cgo(String v) =>
      context.go(v.startsWith('/') && !v.startsWith('//') ? v : '/welcome');
  @override
  Widget build(BuildContext c) {
    final session = ref.watch(sessionProvider);
    final demo = developerDemo && session.demo;
    final phones = !demo && session.phoneEnabled;
    final mode = selectedMode == 'mobile' && !phones
        ? 'code'
        : selectedMode ?? (phones ? 'mobile' : 'code');
    final mobile = mode == 'mobile';
    final sent = sentTo != null;
    final locked = busy || (phones && sendingSms);
    return PageFrame(
      roleKeys[widget.role] ?? 'signIn',
      StackList([
        heading(c, 'signIn'),
        Text(tr(c, 'verifyIdentity')),
        if (session.sessionExpired) Notice(tr(c, 'session_expired')),
        if (session.startupError != null)
          Notice(tr(c, session.startupError!), error: true),
        if (phones) ...[
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              ChoiceChip(
                label: Text(tr(c, 'mobileCode')),
                selected: mobile,
                onSelected: locked
                    ? null
                    : (selected) {
                        if (selected) switchMode('mobile');
                      },
              ),
              ChoiceChip(
                label: Text(tr(c, 'signinEmail')),
                selected: !mobile,
                onSelected: locked
                    ? null
                    : (selected) {
                        if (selected) switchMode('code');
                      },
              ),
            ],
          ),
          MobileChallenge(
            active: mobile,
            send: (contact) => session.sendCode(contact),
            verify: (contact, code) async {
              await session.verifyCode(contact, code);
              await afterLogin();
            },
            onBusy: (value) => setState(() => sendingSms = value),
          ),
        ],
        if (mobile)
          Text(tr(c, 'linkPhoneHint'))
        else ...[
          TextField(
            controller: mail,
            keyboardType: TextInputType.emailAddress,
            enabled: !sent && !locked,
            autofillHints: const [AutofillHints.email],
            decoration: InputDecoration(labelText: tr(c, 'email')),
          ),
          if (demo || mode == 'password' || (mode == 'recover' && sent))
            TextField(
              controller: pass,
              obscureText: true,
              enabled: !locked,
              decoration: InputDecoration(labelText: tr(c, 'password')),
            ),
          if (!demo && sent)
            TextField(
              controller: otp,
              enabled: !locked,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              decoration: InputDecoration(labelText: tr(c, 'verificationCode')),
            ),
          ...feedback,
          if (!demo && sent) Text(tr(c, 'codeInstructions')),
          ActionButton(
            demo || mode == 'password'
                ? 'signIn'
                : sent
                ? 'verifyCode'
                : 'sendCode',
            Icons.lock_outline,
            locked
                ? null
                : () => act(() async {
                    final contact = sentTo ?? mail.text.trim();
                    if (!demo &&
                        !RegExp(
                          r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                        ).hasMatch(contact)) {
                      throw const ApiIssue('signinEmailInvalid', 422);
                    }
                    if (demo || mode == 'password') {
                      await login(contact, pass.text);
                      return;
                    }
                    if (!sent) {
                      await session.sendCode(
                        contact,
                        recovery: mode == 'recover',
                      );
                      if (mounted) setState(() => sentTo = contact);
                      return;
                    }
                    await session.verifyCode(
                      contact,
                      otp.text,
                      newPassword: mode == 'recover' ? pass.text : null,
                    );
                    await afterLogin();
                  }),
          ),
          if (!demo)
            Wrap(
              children: [
                for (final option in ['code', 'password', 'recover'])
                  if (option != mode || sent)
                    TextButton(
                      onPressed: locked ? null : () => switchMode(option),
                      child: Text(
                        tr(
                          c,
                          {
                            'code': 'emailCode',
                            'password': 'passwordLogin',
                            'recover': 'recoverAccount',
                          }[option]!,
                        ),
                      ),
                    ),
              ],
            ),
          if (developerDemo && demo)
            Panel(
              StackList([
                subheading(c, 'syntheticDemo'),
                Text(tr(c, 'demoIdentity')),
                for (final who in [
                  widget.role,
                  if (widget.role == 'member') 'asha',
                ])
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () => act(
                            () => login('$who@koottu.example', 'KoottuDemo26!'),
                          ),
                    child: Text(
                      '${tr(c, "useDemo")} · ${{'leader': 'Meera', 'member': 'Rekha', 'asha': 'Asha', 'buyer': 'Anita', 'operator': 'Leela'}[who]}',
                    ),
                  ),
              ]),
              color: KoottuColors.leaf,
            ),
          if (!demo)
            OutlinedButton.icon(
              onPressed: locked
                  ? null
                  : () => act(() async {
                      await ref.read(sessionProvider).start();
                    }),
              icon: const Icon(Icons.refresh),
              label: Text(tr(c, 'retry')),
            ),
        ],
      ]),
      color: roleColors[widget.role] ?? KoottuColors.green,
    );
  }
}

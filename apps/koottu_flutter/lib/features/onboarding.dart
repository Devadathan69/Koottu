import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/entry_widgets.dart';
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
  Widget build(BuildContext context, WidgetRef ref) {
    void choose(String role) => context.push(switch (role) {
      'buyer' => '/buyer',
      'operator' => '/assist',
      _ => '/sign-in/$role',
    });

    final intro = StackList([
      const EntryBanner('community', aspect: 2.34),
      const SizedBox(height: 4),
      Semantics(
        header: true,
        child: Text(
          tr(context, 'welcome'),
          style: Theme.of(context).textTheme.headlineMedium,
        ),
      ),
      Text(tr(context, 'tagline'), style: entryBody),
    ], gap: 7);
    final roles = StackList([
      LayoutBuilder(
        builder: (c, constraints) => Row(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth - 18),
              child: Text(
                tr(context, 'rolePrompt'),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: KoottuColors.green,
                ),
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(child: Divider(height: 1)),
          ],
        ),
      ),
      for (final role in roleKeys.keys)
        RoleChoice(
          title: tr(context, roleKeys[role]!),
          description: tr(context, switch (role) {
            'leader' => 'leaderHint',
            'member' => 'memberHint',
            'buyer' => 'buyerHint',
            _ => 'assistedHint',
          }),
          role: role,
          onTap: () => choose(role),
        ),
      const SimpleModeControl(compact: true),
      if (developerDemo && ref.watch(sessionProvider).demo)
        Text(tr(context, 'syntheticDemo'), style: entryBody),
    ], gap: 10);

    return EntryLayout(
      header: const EntryHeader(language: LanguageMenu()),
      introduction: intro,
      actions: roles,
    );
  }
}

class _WaterFlowPainter extends CustomPainter {
  final double progress;
  final double opacity;
  const _WaterFlowPainter({required this.progress, required this.opacity});

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0) return;
    final height = size.height;
    final width = size.width;
    final base = height * (1.08 - progress * .72);
    final paint = Paint()..style = PaintingStyle.fill;

    for (var band = 0; band < 3; band++) {
      final y = base + band * 24;
      final path = Path()..moveTo(0, height);
      path.lineTo(0, y);
      path.cubicTo(
        width * .18,
        y - 38 - band * 9,
        width * .34,
        y + 34,
        width * .52,
        y - 4,
      );
      path.cubicTo(width * .72, y - 42, width * .86, y + 24, width, y - 16);
      path.lineTo(width, height);
      path.close();
      paint.color = [
        KoottuColors.sky,
        KoottuColors.leaf,
        KoottuColors.lavender,
      ][band].withValues(alpha: opacity * (.28 - band * .05));
      canvas.drawPath(path, paint);
    }

    final dropletPaint = Paint()
      ..color = KoottuColors.blue.withValues(alpha: opacity * .25);
    for (var i = 0; i < 8; i++) {
      final x = width * ((i * .17 + progress * .22) % 1);
      final y = height * (.88 - ((i * .11 + progress * .28) % .35));
      canvas.drawCircle(Offset(x, y), 2.5 + (i % 3), dropletPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _WaterFlowPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.opacity != opacity;
}

class WelcomeLoading extends StatefulWidget {
  const WelcomeLoading({super.key});

  @override
  State<WelcomeLoading> createState() => _WelcomeLoadingState();
}

class _WelcomeLoadingState extends State<WelcomeLoading>
    with SingleTickerProviderStateMixin {
  late final AnimationController _flow;

  @override
  void initState() {
    super.initState();
    _flow = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _flow.value = 1;
    } else if (!_flow.isAnimating) {
      _flow.repeat();
    }
  }

  @override
  void dispose() {
    _flow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _flow,
    builder: (context, _) {
      final waterProgress = Curves.easeInOut.transform(_flow.value);
      final pulse = Curves.easeInOut.transform(
        (0.5 + (0.5 * _flow.value)).clamp(0.0, 1.0),
      );
      return Scaffold(
        backgroundColor: KoottuColors.cream,
        body: Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _WaterFlowPainter(
                  progress: waterProgress,
                  opacity: .9,
                ),
              ),
            ),
            Center(
              child: Semantics(
                label: tr(context, 'loadingKoottu'),
                excludeSemantics: true,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tr(context, 'welcomeTo'),
                      style: const TextStyle(
                        color: KoottuColors.green,
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Transform.scale(
                      scale: .98 + (pulse * .04),
                      child: const Text(
                        'Koottu',
                        style: TextStyle(
                          color: KoottuColors.word,
                          fontSize: 58,
                          height: 1,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -1.5,
                        ),
                      ),
                    ),
                    const SizedBox(height: 30),
                    if (!MediaQuery.disableAnimationsOf(context))
                      SizedBox(
                        width: 118,
                        child: LinearProgressIndicator(
                          minHeight: 4,
                          borderRadius: BorderRadius.circular(4),
                          backgroundColor: Colors.white.withValues(alpha: .75),
                          color: KoottuColors.green,
                          value: null,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class SignIn extends ConsumerStatefulWidget {
  final String role;
  final String? next, inviteChannel;
  const SignIn(this.role, {this.next, this.inviteChannel, super.key});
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
    final viaInvite = widget.next?.startsWith('/invite/') == true;
    final preferEmail = viaInvite && widget.inviteChannel == 'email';
    final mode = selectedMode == 'mobile' && !phones
        ? 'code'
        : selectedMode ?? (phones && !preferEmail ? 'mobile' : 'code');
    final mobile = mode == 'mobile';
    final sent = sentTo != null;
    final locked = busy || (phones && sendingSms);
    final form = StackList([
      Semantics(
        header: true,
        child: Text(
          tr(c, 'signIn'),
          style: Theme.of(c).textTheme.headlineMedium,
        ),
      ),
      if (!viaInvite && !demo && (mobile || (mode == 'code' && !sent)))
        Text(
          tr(c, mobile ? 'smsSignInHelp' : 'emailSignInHelp'),
          style: entryBody,
        ),
      if (session.sessionExpired) Notice(tr(c, 'session_expired')),
      if (session.startupError != null)
        Notice(tr(c, session.startupError!), error: true),
      if (viaInvite)
        Text(
          tr(c, switch (widget.inviteChannel) {
            'email' => 'inviteMatchEmail',
            'phone' => 'inviteMatchPhone',
            _ => 'invitePrivacy',
          }),
          style: entryBody,
        ),
      // Keep the challenge mounted when switching methods so an in-flight
      // code and its resend limit stay tied to the original mobile number.
      if (phones)
        MobileChallenge(
          active: mobile,
          send: (contact) => session.sendCode(contact),
          verify: (contact, code) async {
            await session.verifyCode(contact, code);
            await afterLogin();
          },
          onBusy: (value) => setState(() => sendingSms = value),
        ),
      if (!mobile) ...[
        TextField(
          controller: mail,
          keyboardType: TextInputType.emailAddress,
          enabled: !sent && !locked,
          autofillHints: const [AutofillHints.email],
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.alternate_email_rounded),
            labelText: tr(c, 'email'),
          ),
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
                    // A config refresh during send can re-enable SMS. Keep
                    // the email challenge visible until the user switches.
                    selectedMode = mode;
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
        if (!demo && (!phones || session.startupError != null))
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
      if (phones) ...[
        Row(
          children: [
            const Expanded(child: Divider(height: 1)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Text(tr(c, 'signInOr'), style: entryBody),
            ),
            const Expanded(child: Divider(height: 1)),
          ],
        ),
        OutlinedButton.icon(
          onPressed: locked
              ? null
              : () => switchMode(mobile ? 'code' : 'mobile'),
          icon: Icon(
            mobile ? Icons.mail_outline_rounded : Icons.phone_android_outlined,
            size: 21,
          ),
          label: Text(
            tr(c, mobile ? 'useEmailInstead' : 'useMobileNumber'),
            textAlign: TextAlign.center,
          ),
        ),
      ],
      if (mobile && !viaInvite)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.info_outline_rounded,
                size: 18,
                color: KoottuColors.green,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  tr(c, 'linkPhoneHint'),
                  style: entryBody.copyWith(fontSize: 13),
                ),
              ),
            ],
          ),
        ),
    ], gap: 14);
    return EntryLayout(
      header: EntryHeader(
        language: const LanguageMenu(),
        onBack: () => c.canPop() ? c.pop() : c.go('/welcome'),
      ),
      introduction: StackList([
        const EntryBanner('backwaters', aspect: 2.85),
        if (roleKeys.containsKey(widget.role))
          RoleIdentity(role: widget.role, title: tr(c, roleKeys[widget.role]!)),
      ], gap: 18),
      isSignIn: true,
      actions: Semantics(
        container: true,
        explicitChildNodes: true,
        child: form,
      ),
    );
  }
}

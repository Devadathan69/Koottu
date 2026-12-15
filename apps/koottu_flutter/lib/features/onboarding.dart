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

class Welcome extends ConsumerStatefulWidget {
  const Welcome({super.key});

  @override
  ConsumerState<Welcome> createState() => _WelcomeState();
}

class _WelcomeState extends ConsumerState<Welcome>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entrance;

  @override
  void initState() {
    super.initState();
    _entrance = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..forward();
  }

  @override
  void dispose() {
    _entrance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    return AnimatedBuilder(
      animation: _entrance,
      builder: (context, _) => _buildWelcome(context),
    );
  }

  Widget _buildWelcome(BuildContext c) {
    final progress = MediaQuery.disableAnimationsOf(c) ? 1.0 : _entrance.value;
    final waterProgress = Curves.easeOutCubic.transform(
      (progress / .62).clamp(0.0, 1.0),
    );
    final settle = Curves.easeOutCubic.transform(
      ((progress - .16) / .58).clamp(0.0, 1.0),
    );
    final roleReveal = Curves.easeOutCubic.transform(
      ((progress - .52) / .40).clamp(0.0, 1.0),
    );

    void choose(String role) => c.push(
      role == 'buyer'
          ? '/buyer'
          : role == 'operator'
          ? '/assist'
          : '/sign-in/$role',
    );
    final tiles = IgnorePointer(
      ignoring: roleReveal == 0,
      child: PairGrid([
        Tile(
          'groupLeader',
          'leaderHint',
          Icons.manage_accounts_outlined,
          KoottuColors.lavender,
          KoottuColors.voice,
          () => choose('leader'),
        ),
        Tile(
          'shgMember',
          'memberHint',
          Icons.assignment_ind_outlined,
          KoottuColors.leaf,
          KoottuColors.green,
          () => choose('member'),
        ),
        Tile(
          'buyer',
          'buyerHint',
          Icons.shopping_bag_outlined,
          KoottuColors.sky,
          KoottuColors.blue,
          () => choose('buyer'),
        ),
        Tile(
          'cafe',
          'assistedHint',
          Icons.support_agent_outlined,
          KoottuColors.honey,
          KoottuColors.amber,
          () => choose('operator'),
        ),
      ]),
    );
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
    final intro = _AnimatedIntro(settle: settle, context: c);
    return Stack(
      children: [
        const Positioned.fill(child: ColoredBox(color: KoottuColors.cream)),
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _WaterFlowPainter(
                progress: waterProgress,
                opacity: (1 - settle).clamp(0.0, 1.0),
              ),
            ),
          ),
        ),
        Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 18,
                ),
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
                                  child: Opacity(
                                    opacity: roleReveal,
                                    child: Transform.translate(
                                      offset: Offset(0, 18 * (1 - roleReveal)),
                                      child: StackList([
                                        heading(c, 'chooseRole'),
                                        tiles,
                                      ]),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            padding: const EdgeInsets.all(32),
                          )
                        else ...[
                          intro,
                          Opacity(
                            opacity: roleReveal,
                            child: Transform.translate(
                              offset: Offset(0, 18 * (1 - roleReveal)),
                              child: tiles,
                            ),
                          ),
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
                              'assets/landscape_v2.png',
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
        ),
      ],
    );
  }
}

class _AnimatedIntro extends StatelessWidget {
  final double settle;
  final BuildContext context;
  const _AnimatedIntro({required this.settle, required this.context});

  @override
  Widget build(BuildContext _) {
    final finalIntro = Column(
      children: [
        Image.asset(
          'assets/welcome_v2.png',
          width: 450,
          fit: BoxFit.contain,
          excludeFromSemantics: true,
        ),
        const SizedBox(height: 14),
        Text(
          tr(context, 'welcome'),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineMedium,
        ),
        const SizedBox(height: 7),
        Text(
          tr(context, 'tagline'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 16, color: KoottuColors.muted),
        ),
      ],
    );
    final splash = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          tr(context, 'welcomeTo'),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: KoottuColors.green,
            fontSize: 20,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Koottu',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: KoottuColors.word,
            fontSize: 58,
            height: 1,
            fontWeight: FontWeight.w900,
            letterSpacing: -1.5,
          ),
        ),
      ],
    );
    return Stack(
      alignment: Alignment.center,
      children: [
        Opacity(
          opacity: settle,
          child: Transform.translate(
            offset: Offset(0, 18 * (1 - settle)),
            child: finalIntro,
          ),
        ),
        Opacity(
          opacity: (1 - settle).clamp(0.0, 1.0),
          child: Transform.scale(
            scale: 1.0 + (.12 * (1 - settle)),
            child: splash,
          ),
        ),
      ],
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
      Row(
        children: [
          Image.asset(
            'assets/mark.webp',
            width: 44,
            height: 44,
            excludeFromSemantics: true,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Semantics(
              container: true,
              header: true,
              child: Text(
                tr(c, 'signIn'),
                style: Theme.of(c).textTheme.headlineMedium,
              ),
            ),
          ),
        ],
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
      if (phones)
        OutlinedButton.icon(
          onPressed: locked
              ? null
              : () => switchMode(mobile ? 'code' : 'mobile'),
          icon: Icon(
            mobile ? Icons.mail_outline : Icons.phone_android_outlined,
          ),
          label: Text(
            tr(c, mobile ? 'useEmailInstead' : 'useMobileNumber'),
            textAlign: TextAlign.center,
          ),
        ),
      if (mobile)
        Text(
          tr(c, 'linkPhoneHint'),
          style: const TextStyle(color: KoottuColors.muted, fontSize: 14),
        ),
    ]);
    // Keep each field's accessible hit target separate from the surrounding
    // instructions and buttons, including when the web keyboard opens.
    return PageFrame(
      roleKeys[widget.role] ?? 'signIn',
      Semantics(container: true, explicitChildNodes: true, child: form),
      color: roleColors[widget.role] ?? KoottuColors.green,
    );
  }
}

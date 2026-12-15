import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'core/language.dart';
import 'core/notification_route.dart';
import 'core/notifications.dart';
import 'core/session.dart';
import 'core/theme.dart';
import 'features/experience.dart';
import 'features/financial_year.dart';
import 'features/intake.dart';
import 'features/pilot_identity.dart';
import 'features/leader.dart';
import 'features/member.dart';
import 'features/onboarding.dart';
import 'features/order_detail.dart';
import 'features/payouts.dart';
import 'features/portals.dart';
import 'features/utilities.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: Koottu()));
}

final _authCredentials = RegExp(r'(?:^|[/#?&])(?:access_token|refresh_token)=');

GoRouter routes(Session s) => GoRouter(
  refreshListenable: s,
  errorBuilder: (context, _) => Scaffold(
    appBar: AppBar(title: Text(tr(context, 'pageNotFound'))),
    body: Center(
      child: TextButton(
        onPressed: () => context.go('/'),
        child: Text(tr(context, 'home')),
      ),
    ),
  ),
  redirect: (c, state) {
    final path = state.uri.path;
    final next = state.uri.queryParameters['next'];
    if (_authCredentials.hasMatch(state.uri.toString()) ||
        (next != null && _authCredentials.hasMatch(next))) {
      return '/';
    }
    if (!s.ready) {
      if (path == '/loading') return null;
      return '/loading?next=${Uri.encodeComponent(state.uri.toString())}';
    }
    if (path == '/loading') {
      return next != null &&
              next.startsWith('/') &&
              !next.startsWith('//') &&
              !next.startsWith('/loading')
          ? next
          : '/';
    }
    if (s.token != null &&
        s.me?['needs_consent'] == true &&
        path != '/privacy' &&
        !path.startsWith('/sign-in/')) {
      return '/privacy?next=${Uri.encodeComponent(path == '/' ? '/settings' : state.uri.toString())}';
    }
    if (path == '/') {
      return s.ready && s.token != null ? landing(s.role) : '/welcome';
    }
    if (path == '/welcome' ||
        path.startsWith('/sign-in/') ||
        path.startsWith('/invite/') ||
        path == '/buyer' ||
        path.startsWith('/capability/') ||
        path.startsWith('/review/') ||
        path == '/assist') {
      return null;
    }
    if (s.token == null) {
      if (s.sessionExpired) {
        return '/sign-in/${s.expiredRole}?next=${Uri.encodeComponent(state.uri.toString())}';
      }
      return '/welcome';
    }
    if ((path.startsWith('/orders/') || path.startsWith('/leader/')) &&
        s.role != 'leader') {
      return landing(s.role);
    }
    if (path.startsWith('/member/') && s.role != 'member') {
      return landing(s.role);
    }
    if (path == '/consent' && !['leader', 'member'].contains(s.role)) {
      return landing(s.role);
    }
    if (path == '/inbox') {
      if (!['leader', 'member', 'operator'].contains(s.role)) {
        return landing(s.role);
      }
      final task = state.uri.queryParameters['task'];
      if (task != null) return resolveNotification(s, task);
    }
    return null;
  },
  routes: [
    GoRoute(path: '/loading', builder: (_, _) => const WelcomeLoading()),
    GoRoute(path: '/', builder: (_, _) => const Welcome()),
    GoRoute(
      path: '/privacy',
      builder: (_, st) => PilotIdentity(next: st.uri.queryParameters['next']),
    ),
    GoRoute(
      path: '/invite/:code',
      builder: (_, st) => PilotIdentity(invite: st.pathParameters['code']),
    ),
    GoRoute(path: '/welcome', builder: (_, _) => const Welcome()),
    GoRoute(
      path: '/sign-in/:role',
      builder: (_, st) => SignIn(
        st.pathParameters['role']!,
        next: st.uri.queryParameters['next'],
        inviteChannel: st.uri.queryParameters['channel'],
      ),
    ),
    GoRoute(
      path: '/leader/finance',
      builder: (_, _) => const FinancialYearReport(),
    ),
    for (final role in ['leader', 'member'])
      GoRoute(path: '/$role/payouts', builder: (_, _) => const WorkerPayouts()),
    GoRoute(
      path: '/leader/capabilities',
      builder: (_, _) => const ExperiencePage.group(),
    ),
    GoRoute(
      path: '/leader/team/:id',
      builder: (_, st) => ExperiencePage.member(st.pathParameters['id']!),
    ),
    GoRoute(
      path: '/member/profile',
      builder: (_, _) => const ExperiencePage.member('me'),
    ),
    GoRoute(
      path: '/leader/:tab',
      builder: (_, st) => Leader(st.pathParameters['tab']!),
    ),
    GoRoute(
      path: '/member/:tab',
      builder: (_, st) => Member(st.pathParameters['tab']!),
    ),
    GoRoute(
      path: '/orders/new',
      builder: (_, st) => Intake(
        key: ValueKey(st.uri.toString()),
        voiceFirst: st.uri.queryParameters['voice'] == '1',
        repeatOrder: st.uri.queryParameters['repeat'],
      ),
    ),
    GoRoute(
      path: '/orders/:id',
      builder: (_, st) => OrderDetail(st.pathParameters['id']!),
    ),
    GoRoute(
      path: '/orders/:id/:section',
      builder: (_, st) => OrderDetail(
        st.pathParameters['id']!,
        section: st.pathParameters['section']!,
      ),
    ),
    GoRoute(path: '/buyer', builder: (_, _) => const Buyer(null)),
    GoRoute(
      path: '/capability/:token',
      builder: (_, st) => CapabilityCard(st.pathParameters['token']!),
    ),
    GoRoute(
      path: '/review/:token',
      builder: (_, st) => Buyer(st.pathParameters['token']!),
    ),
    GoRoute(path: '/assist', builder: (_, _) => const AssistedPage()),
    GoRoute(
      path: '/consent',
      builder: (_, _) => const AssistedPage(consent: true),
    ),
    for (final p in ['settings', 'sync', 'inbox'])
      GoRoute(path: '/$p', builder: (_, _) => Utilities(p)),
  ],
);

class Koottu extends ConsumerStatefulWidget {
  const Koottu({super.key});
  @override
  ConsumerState<Koottu> createState() => _KoottuState();
}

class _KoottuState extends ConsumerState<Koottu> {
  late final GoRouter router;
  NotificationTaps? taps;
  Timer? syncTimer;
  late final AppLifecycleListener lifecycle;
  void sync() {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    unawaited(ref.read(sessionProvider).synchronize().catchError((_) {}));
  }

  @override
  void initState() {
    super.initState();
    final s = ref.read(sessionProvider);
    router = routes(s);
    taps = s.notifications.listenForTaps((id) {
      if (mounted) router.go(notificationLocation(id));
    });
    s.start().then((_) {
      if (mounted) sync();
    });
    syncTimer = Timer.periodic(const Duration(seconds: 20), (_) => sync());
    lifecycle = AppLifecycleListener(onResume: sync);
  }

  @override
  void dispose() {
    taps?.dispose();
    syncTimer?.cancel();
    lifecycle.dispose();
    router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => MaterialApp.router(
    title: 'Koottu',
    debugShowCheckedModeBanner: false,
    theme: theme(
      simple: ref.watch(sessionProvider.select((s) => s.simpleMode)),
    ),
    builder: (context, child) {
      final media = MediaQuery.of(context);
      if (!ref.watch(sessionProvider.select((s) => s.simpleMode))) {
        return child!;
      }
      return MediaQuery(
        data: media.copyWith(
          textScaler: media.textScaler.clamp(minScaleFactor: 1.16),
        ),
        child: child!,
      );
    },
    routerConfig: router,
    locale: Locale(ref.watch(sessionProvider).language),
    supportedLocales: Words.locales,
    localizationsDelegates: const [
      WordsDelegate(),
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
  );
}

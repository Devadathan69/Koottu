import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/dashboard.dart';
import 'package:koottu/features/leader.dart';
import 'package:koottu/features/voice.dart';

class _LeaderSession extends Session {
  _LeaderSession() {
    token = 'test';
    ready = true;
    me = {
      'profile': {'name': 'QA', 'id': 'lead'},
      'role': 'leader',
      'group': {'name': 'Kitchen', 'id': 'kitchen'},
    };
  }

  final reads = <String>[];
  final tasks = <Json>[];
  String? day;
  final order = <String, dynamic>{
    'id': 'abc',
    'title': 'Lunch for PTA',
    'status': 'in_production',
    'revision': 1,
    'due': '2099-10-31',
    'time': '11:30',
    'deadline': 'today',
    'action': 'inspect',
    'quantity': 100,
    'completed': 15,
    'unit': 'portion',
    'worker_due_paise': 13050,
    'buyer_due_paise': 40500,
  };
  @override
  Future<Json> read(String path) async {
    reads.add(path);
    if (path == '/me/tasks?view=active') {
      return {'items': tasks};
    }
    if (path == '/orders') {
      return {
        'items': [
          order,
          {...order, 'id': 'draft', 'status': 'draft', 'revision': 0},
        ],
      };
    }
    if (!path.startsWith('/leader/dashboard')) throw StateError(path);
    return {
      'items': [order],
      'active_count': 1,
      'today_count': 1,
      'late_count': 0,
      'reviews_count': 1,
      'money_count': 1,
      'day': day,
    };
  }
}

Future<GoRouter> _show(
  WidgetTester t,
  _LeaderSession session, {
  String tab = 'home',
  String language = 'en',
  double scale = 1,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(320, 740);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  final router = GoRouter(
    initialLocation: '/leader/$tab',
    routes: [
      GoRoute(
        path: '/leader/:tab',
        builder: (_, st) => Leader(st.pathParameters['tab']!),
      ),
      GoRoute(path: '/orders/:id', builder: (_, _) => const Text('order')),
      GoRoute(
        path: '/orders/:id/:tab',
        builder: (_, _) => const Text('section'),
      ),
    ],
  );
  addTearDown(router.dispose);
  session.language = language;
  await t.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((ref) => session)],
      child: MaterialApp.router(
        routerConfig: router,
        theme: theme(),
        locale: Locale(language),
        supportedLocales: Words.locales,
        localizationsDelegates: const [
          WordsDelegate(),
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return router;
}

Future<void> _tap(WidgetTester t, String label) async {
  final target = find.text(label).last;
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('unknown task from newer service has a readable fallback', (
    t,
  ) async {
    final session = _LeaderSession();
    session.tasks.add({'kind': 'future_task_kind', 'status': 'pending'});
    await _show(t, session);
    expect(find.text('New group update'), findsOneWidget);
    expect(find.textContaining('future_task_kind'), findsNothing);
  });

  test('only predefined order sections can be selected by suggestions', () {
    const row = {'id': 'abc', 'action': 'change'};
    expect(dashboardAction(row).$2, '/orders/abc/changes');
    expect(dashboardAction(row, view: 'money').$2, '/orders/abc/accounts');
    expect(
      dashboardAction({...row, 'action': 'https://example.invalid'}).$2,
      '/orders/abc',
    );
  });

  testWidgets(
    'priority action opens the correct order and voice keeps names private',
    (t) async {
      final session = _LeaderSession();
      final router = await _show(t, session);
      expect(find.text('15%'), findsOneWidget);
      expect(find.textContaining('11:30'), findsOneWidget);
      final briefing = t.widget<ReadAloud>(find.byType(ReadAloud)).text;
      expect(briefing, contains('Inspect reported work'));
      expect(briefing, isNot(contains(session.order['title'])));
      expect(briefing, isNot(contains('{')));
      await _tap(t, 'Inspect reported work');
      expect(router.state.uri.path, '/orders/abc/production');
    },
  );

  testWidgets('payment view shows order-level amounts and opens accounts', (
    t,
  ) async {
    final session = _LeaderSession();
    final router = await _show(t, session);
    await _tap(t, 'Payments');
    expect(session.reads, contains('/leader/dashboard?view=money'));
    expect(find.textContaining('130.50'), findsOneWidget);
    expect(find.text(money(40500)), findsOneWidget);
    await _tap(t, 'Review outstanding payments');
    expect(router.state.uri.path, '/orders/abc/accounts');
  });

  testWidgets('simple mode keeps voice first, helpers under More tools', (
    t,
  ) async {
    final session = _LeaderSession()..simpleMode = true;
    final router = await _show(t, session);
    expect(find.text('More tools'), findsOneWidget);
    expect(find.text('Allocate work'), findsNothing);
    await _tap(t, 'Start an order by voice');
    expect(router.state.uri.toString(), '/orders/new?voice=1');
  });

  testWidgets('repeat opens editable intake only for a confirmed order', (
    t,
  ) async {
    final router = await _show(t, _LeaderSession(), tab: 'orders');
    expect(find.text('Repeat order'), findsOneWidget);
    await _tap(t, 'Repeat order');
    expect(router.state.uri.toString(), '/orders/new?repeat=abc');
  });

  testWidgets('saved summaries for a different day never play as current', (
    t,
  ) async {
    await _show(t, _LeaderSession()..day = '2001-05-01');
    final local = MaterialLocalizations.of(
      t.element(find.byType(Scaffold).first),
    );
    expect(
      find.textContaining(local.formatShortDate(DateTime(2001, 5, 1))),
      findsOneWidget,
    );
    expect(find.textContaining('Due today'), findsNothing);
    expect(
      find.textContaining(local.formatShortDate(DateTime(2099, 10, 31))),
      findsOneWidget,
    );
    expect(find.byType(ReadAloud), findsNothing);
  });

  for (final lang in Words.languageNames.keys.where((code) => code != 'en')) {
    testWidgets('narrow $lang dashboard supports large type', (t) async {
      await _show(t, _LeaderSession(), language: lang, scale: 2);
      expect(t.takeException(), isNull);
      expect(
        t.widget<ReadAloud>(find.byType(ReadAloud)).text,
        isNot(contains('{')),
      );
    });
  }
}

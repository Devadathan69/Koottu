import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/notification_route.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/main.dart' show routes;

const _phone = '+919999000001';
const _invited = 'averylongaddressforaninvitedmember@example.test';

class _Leader extends Session {
  _Leader() {
    ready = true;
    token = 'fixture';
    me = {
      'profile': {'id': 'lead', 'name': 'Lead'},
      'role': 'leader',
      'group': {'id': 'kitchen', 'name': 'Kitchen'},
    };
  }

  final writes = <(String, Json)>[];
  final response = Completer<Json>();
  bool pending = true;
  bool invited = true;

  @override
  Future<Json> read(String path) async {
    if (path == '/orders?view=active&limit=2') return {'items': []};
    final team = path == '/team';
    if (!team && path != '/me/tasks?view=active') {
      throw StateError('Unexpected read $path');
    }
    return {
      'items': [
        if (team)
          {'id': 'lead', 'role': 'leader', 'name': 'Lead'}
        else if (pending)
          {'kind': 'join_requested', 'status': 'open'},
      ],
      if (team && invited)
        'invites': [
          {'id': 'invite', 'email': _invited, 'role': 'member'},
        ],
      if (pending)
        'join_requests': [
          {
            'id': 'request',
            'invite_id': 'invite',
            'name': 'Anu',
            'contact': _phone,
            'invited_contact': _invited,
            'role': 'member',
            'expires_at': '2099-01-01T00:00:00Z',
          },
        ],
    };
  }

  @override
  Future<Json> request(
    String method,
    String path, {
    Json? body,
    String? key,
    Uint8List? bytes,
    String? mime,
    bool renewSession = true,
  }) async {
    expect(method, 'POST');
    writes.add((path, body!));
    return response.future;
  }
}

Future<String Function(String)> _show(
  WidgetTester tester,
  _Leader session,
  String tab, {
  Locale locale = const Locale('en'),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 760);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final router = routes(session)..go('/leader/$tab');
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((ref) => session)],
      child: MaterialApp.router(
        routerConfig: router,
        theme: theme(),
        supportedLocales: Words.locales,
        locale: locale,
        localizationsDelegates: const [
          WordsDelegate(),
          ...GlobalMaterialLocalizations.delegates,
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
  final c = tester.element(find.byType(Scaffold).first);
  return (key) => tr(c, key);
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  test('only leaders follow team notifications without an order ID', () {
    for (final kind in ['join_requested', 'invite_accept', 'invite_decline']) {
      final task = {'kind': kind};
      expect(taskDestination('leader', task), '/leader/team');
      expect(taskDestination('member', task), isNull);
      expect(taskDestination('operator', task), isNull);
    }
  });

  testWidgets('Home compares both contacts and posts one confirmed approval', (
    tester,
  ) async {
    final session = _Leader();
    final label = await _show(tester, session, 'home');
    expect(find.text(label('joinRequests')), findsOneWidget);
    expect(find.text('Anu'), findsOneWidget);
    expect(find.text(_phone), findsOneWidget);
    expect(find.text(_invited), findsOneWidget);
    expect(find.text(label('join_requested')), findsNothing);
    expect(
      tester.getTopLeft(find.text(_phone)).dy,
      lessThan(tester.getTopLeft(find.text(label('newOrder'))).dy),
    );
    await _tap(tester, label('joinRequestApprove'));
    expect(session.writes, isEmpty);
    final details = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.textContaining(label('joinConfirmApprove')),
    );
    final text = tester.widget<Text>(details).data!;
    expect(text, contains(_phone));
    expect(text, contains(_invited));
    expect(text, contains('Kitchen'));
    await _tap(tester, label('confirm'));
    await _tap(tester, label('joinRequestApprove'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(session.writes, hasLength(1));
    expect(session.writes.single.$1, '/join-requests/request/respond');
    expect(session.writes.single.$2, {'decision': 'approve'});
    session.pending = false;
    session.invited = false;
    session.response.complete({'status': 'approved'});
    await tester.pumpAndSettle();
    expect(find.text(label('joinApproved')), findsOneWidget);
    expect(find.text(_phone), findsNothing);
  });

  testWidgets(
    'Team distinguishes a pending link from a request and allows cancel',
    (tester) async {
      final session = _Leader();
      final label = await _show(
        tester,
        session,
        'team',
        locale: const Locale('ml'),
      );
      expect(find.text(label('pendingInvitation')), findsOneWidget);
      expect(find.text(_invited), findsNWidgets(2));
      await _tap(tester, label('joinRequestDecline'));
      await _tap(tester, label('cancel'));
      await tester.pumpAndSettle();
      expect(session.writes, isEmpty);
      await _tap(tester, label('joinRequestDecline'));
      await _tap(tester, label('confirm'));
      expect(session.writes.single.$1, '/join-requests/request/respond');
      expect(session.writes.single.$2, {'decision': 'decline'});
      session.pending = false;
      session.response.complete({'status': 'declined'});
      await tester.pumpAndSettle();
      expect(find.text(label('joinDeclined')), findsOneWidget);
      expect(find.text(label('joinRequests')), findsNothing);
      expect(find.text(label('pendingInvitation')), findsOneWidget);
    },
  );

  testWidgets('switching account during confirmation blocks the decision', (
    tester,
  ) async {
    final session = _Leader();
    final label = await _show(tester, session, 'team');
    await _tap(tester, label('joinRequestApprove'));
    session.generation++;
    session.pending = false;
    await _tap(tester, label('confirm'));
    await tester.pumpAndSettle();
    expect(session.writes, isEmpty);
    expect(find.text(_phone), findsNothing);
  });

  testWidgets('a request already handled elsewhere refreshes without success', (
    tester,
  ) async {
    final session = _Leader();
    final label = await _show(tester, session, 'home');
    await _tap(tester, label('joinRequestApprove'));
    await _tap(tester, label('confirm'));
    session.pending = false;
    session.response.completeError(const ApiIssue('request_failed', 409));
    await tester.pumpAndSettle();
    expect(find.text(label('request_failed')), findsOneWidget);
    expect(find.text(label('joinApproved')), findsNothing);
    expect(find.text(_phone), findsNothing);
  });
}

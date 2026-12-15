import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/main.dart' show routes;

const _code = 'email_invite_012345678901234567890123456789';
const _path = '/invite/$_code';
const _contact = '+919876543210';

class _InviteSession extends Session {
  _InviteSession([this.base = 'https://fixture.invalid']) {
    ready = true;
    phoneEnabled = true;
    token = 'test-session';
    me = {
      'profile': {'id': 'test-account', 'name': 'Test'},
      'role': 'buyer',
    };
  }

  @override
  final String base;

  final preview = <String, dynamic>{
    'channel': 'email',
    'matches': false,
    'role': 'member',
    'contact': _contact,
    'can_request': true,
    'request_status': null,
  };
  final calls = <String>[];
  final requestKeys = <String?>[];
  final decisions = <String>[];
  Completer<Json>? hold;
  bool expired = false, loseResponse = false;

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
    calls.add(path);
    expect(method, 'POST');
    expect(body?['token'], _code);
    if (expired) throw const ApiIssue('invite_invalid', 404);
    switch (path) {
      case '/invites/preview':
        if (hold != null) return hold!.future;
        return {...preview};
      case '/invites/request':
        expect(body, {'token': _code, 'expected_contact': _contact});
        requestKeys.add(key);
        preview['request_status'] = 'pending';
        if (loseResponse) throw const ApiIssue('connection_unavailable', 0);
        if (hold != null) return hold!.future;
        return {'status': 'pending'};
      case '/invites/respond':
        decisions.add(body!['decision']);
        return {'group_id': 'test-group'};
      default:
        fail('Unexpected call to $path');
    }
  }

  @override
  Future<Json> read(String path) async => {'items': [], 'changes': []};

  @override
  Future<void> selectGroup(String id) async {
    selectedGroup = id;
    me!['role'] = 'member';
    me!['group'] = {'id': id, 'name': 'Team'};
    generation++;
    notifyListeners();
  }

  @override
  Future<void> signOut({bool discardWork = true}) async {
    expect(discardWork, isFalse);
    token = null;
    me = null;
    generation++;
    notifyListeners();
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
}

Future<GoRouter> _open(
  WidgetTester t,
  _InviteSession session, {
  String path = _path,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(320, 670);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  final router = routes(session)..go(path);
  addTearDown(router.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((_) => session)],
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('en'),
        supportedLocales: Words.locales,
        localizationsDelegates: [
          WordsDelegate(),
          ...GlobalMaterialLocalizations.delegates,
        ],
        theme: theme(),
      ),
    ),
  );
  await t.pumpAndSettle();
  return router;
}

Future<void> _tap(WidgetTester t, String label) async {
  final target = find.text(label).last;
  await t.ensureVisible(target);
  await t.pump();
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Both pilot addresses accept each other’s invitation formats only', () {
    const pilot = [
      'https://koottu.devadathan.cv',
      'https://koottu-staging.devadathan.cv',
    ];
    final custom = _InviteSession();
    final invalid = throwsA(
      isA<ApiIssue>().having((e) => e.code, 'code', 'invite_invalid'),
    );
    for (final base in pilot) {
      final session = _InviteSession(base);
      expect(session.invitationCode(_code), _code);
      for (final path in ['/join#$_path', '/#$_path']) {
        for (final host in pilot) {
          expect(session.invitationCode('$host$path'), _code);
          expect(() => custom.invitationCode('$host$path'), invalid);
          expect(() => session.invitationCode('$host.invalid$path'), invalid);
          expect(
            () => session.invitationCode('$host@wrong.invalid$path'),
            invalid,
          );
          expect(() => session.invitationCode('$host:123$path'), invalid);
          expect(
            () => session.invitationCode('$host$path?next=/buyer'),
            invalid,
          );
          final insecure = host.replaceFirst('https:', 'http:');
          expect(() => session.invitationCode('$insecure$path'), invalid);
        }
        expect(custom.invitationCode('${custom.base}$path'), _code);
        expect(() => session.invitationCode('${custom.base}$path'), invalid);
      }
    }
  });

  testWidgets('Logged-out links wait for authentication before previewing', (
    t,
  ) async {
    final s = _InviteSession()..token = null;
    final router = await _open(t, s);
    expect(find.textContaining('verified contact'), findsOneWidget);
    await _tap(t, 'Verify your identity');
    expect(router.state.uri.queryParameters['next'], _path);
    expect(find.text('+91'), findsOneWidget);
    expect(s.calls, isEmpty);
  });

  testWidgets(
    'Switching accounts keeps the link and prefers its email channel',
    (t) async {
      final s = _InviteSession();
      final router = await _open(t, s);
      expect(find.textContaining('invited email'), findsOneWidget);
      expect(find.text('Accept'), findsNothing);
      expect(find.text('Decline'), findsNothing);
      await _tap(t, 'Use a different account');
      expect(router.state.uri.queryParameters['next'], _path);
      expect(find.text('Email address'), findsOneWidget);
      expect(find.text('Use mobile number'), findsOneWidget);
      expect(s.calls, ['/invites/preview']);
    },
  );

  testWidgets('A matching account can join directly', (t) async {
    final s = _InviteSession()..preview['matches'] = true;
    final router = await _open(t, s);
    expect(find.text('Decline'), findsOneWidget);
    expect(find.text('Request to join'), findsNothing);
    await _tap(t, 'Accept');
    expect(s.calls, ['/invites/preview', '/invites/respond']);
    expect(s.decisions, ['accept']);
    expect(s.selectedGroup, 'test-group');
    expect(router.state.uri.path, '/member/home');
  });

  testWidgets('An invitation revoked during review cannot be accepted again', (
    t,
  ) async {
    final s = _InviteSession()..preview['matches'] = true;
    await _open(t, s);
    s.expired = true;
    await _tap(t, 'Accept');
    expect(find.textContaining('no longer valid'), findsOneWidget);
    expect(find.text('Accept'), findsNothing);
    expect(s.selectedGroup, isNull);
  });

  testWidgets('A malformed link does not send a preview or show sign-in', (
    t,
  ) async {
    final s = _InviteSession()..token = null;
    await _open(t, s, path: '/invite/truncated');
    expect(find.textContaining('no longer valid'), findsOneWidget);
    expect(find.text('Verify your identity'), findsNothing);
    expect(s.calls, isEmpty);
  });

  testWidgets(
    'Sharing requires confirmation and a pending request grants no access',
    (t) async {
      final s = _InviteSession();
      final router = await _open(t, s);
      await _tap(t, 'Request to join');
      expect(find.textContaining(_contact), findsOneWidget);
      await _tap(t, 'Cancel');
      expect(s.requestKeys, isEmpty);
      await _tap(t, 'Request to join');
      s.hold = Completer<Json>();
      await t.tap(find.text('Confirm'));
      await t.tap(find.text('Confirm'));
      await t.pump();
      expect(s.requestKeys.single, isNotEmpty);
      s.hold!.complete({'status': 'pending'});
      s.hold = null;
      await t.pumpAndSettle();
      expect(find.textContaining('waiting for a group leader'), findsOneWidget);
      expect(find.text('Request to join'), findsNothing);
      expect(s.selectedGroup, isNull);
      expect(s.decisions, isEmpty);
      s.preview['request_status'] = 'approved';
      await _tap(t, 'Check status');
      expect(find.textContaining('was approved'), findsOneWidget);
      await _tap(t, 'Continue');
      expect(s.decisions, ['accept']);
      expect(s.selectedGroup, 'test-group');
      expect(router.state.uri.path, '/member/home');
    },
  );

  testWidgets('A lost reply is reconciled without resubmitting', (t) async {
    final s = _InviteSession()..loseResponse = true;
    await _open(t, s);
    await _tap(t, 'Request to join');
    await _tap(t, 'Confirm');
    await _tap(t, 'Try again');
    expect(find.text('Check status'), findsOneWidget);
    s.preview['request_status'] = 'declined';
    await _tap(t, 'Check status');
    expect(find.textContaining('declined your request'), findsOneWidget);
    expect(find.text('Request to join'), findsNothing);
    expect(s.requestKeys, hasLength(1));
    expect(s.decisions, isEmpty);
  });

  testWidgets('Pending responses cannot reveal data after an account change', (
    t,
  ) async {
    final s = _InviteSession()..preview['request_status'] = 'pending';
    await _open(t, s);
    s.hold = Completer<Json>();
    await t.tap(find.text('Check status'));
    await t.pump();
    final signOut = s.signOut(discardWork: false);
    await t.pumpAndSettle();
    await signOut;
    s.hold!.complete({...s.preview, 'request_status': 'approved'});
    await t.pumpAndSettle();
    expect(find.text('Verify your identity'), findsOneWidget);
    expect(find.textContaining('approved'), findsNothing);
    expect(s.decisions, isEmpty);
  });

  testWidgets('Pasted invite links follow the same preview and request flow', (
    t,
  ) async {
    final s = _InviteSession()..phoneEnabled = false;
    await _open(t, s, path: '/settings');
    final join = find.text('Join with invitation');
    await t.ensureVisible(join);
    await t.pump();
    await t.tap(join);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(find.byType(TextFormField), '${s.base}/join#$_path');
    await _tap(t, 'Continue');
    expect(find.text('Request to join'), findsOneWidget);
    expect(s.calls, ['/invites/preview']);
  });

  testWidgets('Ineligible accounts can switch but cannot submit a request', (
    t,
  ) async {
    final s = _InviteSession()..preview['can_request'] = false;
    s.preview['channel'] = 'phone';
    await _open(t, s);
    expect(find.text('Request to join'), findsNothing);
    expect(find.text('Accept'), findsNothing);
    await _tap(t, 'Use a different account');
    expect(find.text('+91'), findsOneWidget);
    expect(s.calls, ['/invites/preview']);
  });

  testWidgets('Expired links do not offer membership or request actions', (
    t,
  ) async {
    final s = _InviteSession()..expired = true;
    await _open(t, s);
    expect(find.textContaining('no longer valid'), findsOneWidget);
    expect(find.text('Request to join'), findsNothing);
    expect(find.text('Accept'), findsNothing);
    expect(s.calls, ['/invites/preview']);
  });
}

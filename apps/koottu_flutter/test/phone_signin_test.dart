import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

const _input = ValueKey('mobile-input'), _pin = ValueKey('sms-code');
const _mobile = '+919876543210';
const _invite = 'phone_invite_012345678901234567890123456789';

class _SignInSession extends Session {
  _SignInSession({bool sms = true}) {
    ready = true;
    phoneEnabled = sms;
  }

  final requests = <(String, bool)>[];
  final attempts = <(String, String, String?)>[];
  final passwords = <(String, String)>[];
  final commands = <String>[];
  Completer<void>? hold;
  ApiIssue? failure;

  @override
  Future<void> sendCode(String contact, {bool recovery = false}) async {
    requests.add((contact, recovery));
    await hold?.future;
    if (failure != null) throw failure!;
  }

  @override
  Future<void> verifyCode(
    String contact,
    String code, {
    String? newPassword,
  }) async {
    attempts.add((contact, code, newPassword));
    if (code != '042021') throw const ApiIssue('sms_invalid_or_expired', 401);
    token = 'verified-in-test';
    me = {'role': 'buyer', 'memberships': [], 'needs_consent': true};
    notifyListeners();
  }

  @override
  Future<void> login(String email, String password) async {
    passwords.add((email, password));
    throw const ApiIssue('invalid_credentials', 401);
  }

  @override
  Future<void> identity({bool renewSession = true}) async => notifyListeners();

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
    commands.add(path);
    expect(method, 'POST');
    if (path == '/invites/preview') {
      expect(me!['needs_consent'], isFalse);
      expect(body, {'token': _invite});
      return {'channel': 'phone', 'role': 'member', 'matches': true};
    }
    expect(path, '/me/consent');
    expect(body?['agree'], isTrue);
    expect(body?['locale'], language);
    me!['needs_consent'] = false;
    return {};
  }
}

Future<GoRouter> _open(
  WidgetTester t,
  _SignInSession session, {
  String language = 'en',
  String path = '/sign-in/member',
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
        locale: Locale(language),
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

Future<void> _tap(WidgetTester t, String label, {bool twice = false}) async {
  final target = find.text(label).last;
  // An error banner can disappear on the first keystroke and move the button.
  await t.pump();
  await t.ensureVisible(target);
  await t.pump();
  final position = t.getCenter(target, warnIfMissed: true);
  await t.tapAt(position);
  // The first tap can already have replaced this screen during navigation.
  if (twice) await t.tapAt(position);
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
}

void main() {
  for (final role in ['leader', 'member', 'operator', 'buyer']) {
    testWidgets('$role starts with one +91 prefix and a secondary email path', (
      t,
    ) async {
      final session = _SignInSession();
      await _open(t, session, path: '/sign-in/$role');
      expect(find.text('+91'), findsOneWidget);
      expect(find.text('10-digit number'), findsOneWidget);
      expect(find.text('Email address'), findsNothing);
      expect(find.text('Use a password'), findsNothing);
      expect(find.text('Recover account'), findsNothing);
      expect(
        t.getCenter(find.text('Send SMS code')).dy,
        lessThan(t.getCenter(find.text('Use email instead')).dy),
      );
      await t.enterText(find.byKey(_input), '+91 98765 43210');
      expect(
        t.widget<TextField>(find.byKey(_input)).controller!.text,
        '9876543210',
      );
      await _tap(t, 'Use email instead');
      expect(find.byKey(_input), findsNothing);
      expect(find.text('Email address'), findsOneWidget);
      expect(find.text('Use a password'), findsOneWidget);
      expect(find.text('Recover account'), findsOneWidget);
      await _tap(t, 'Use mobile number');
      expect(find.text('9876543210'), findsOneWidget);
      expect(session.requests, isEmpty);
      await _tap(t, 'Send SMS code');
      expect(session.requests, [(_mobile, false)]);
      await t.enterText(find.byKey(_pin), '111111');
      await _tap(t, 'Use email instead');
      await _tap(t, 'Use mobile number');
      expect(t.widget<TextField>(find.byKey(_pin)).controller!.text, isEmpty);
      expect(find.textContaining('Resend in'), findsOneWidget);
      expect(session.requests, hasLength(1));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'SMS locks a masked target and resumes an invite after consent only',
    (t) async {
      final session = _SignInSession()..hold = Completer<void>();
      final router = await _open(
        t,
        session,
        path: '/sign-in/member?next=%2Finvite%2F$_invite',
      );
      final input = t.widget<TextField>(find.byKey(_input));
      expect(input.keyboardType, TextInputType.phone);
      expect(find.text('+91'), findsOneWidget);
      await t.enterText(find.byKey(_input), '812');
      await _tap(t, 'Send SMS code');
      expect(
        find.text('Enter a valid 10-digit Indian mobile number.'),
        findsOneWidget,
      );
      expect(session.requests, isEmpty);
      await t.enterText(find.byKey(_input), '98765 43210');
      await _tap(t, 'Send SMS code', twice: true);
      expect(session.requests, [(_mobile, false)]);
      expect(t.widget<TextField>(find.byKey(_input)).enabled, isFalse);
      session.hold!.complete();
      await t.pumpAndSettle();
      expect(find.byKey(_input), findsNothing);
      expect(find.text('+91 ••••••3210'), findsOneWidget);
      expect(find.textContaining('98765'), findsNothing);
      final field = t.widget<TextField>(find.byKey(_pin));
      expect(field.autofillHints, contains(AutofillHints.oneTimeCode));
      expect(field.keyboardType, TextInputType.number);
      await t.enterText(find.byKey(_pin), '123');
      await _tap(t, 'Verify code');
      expect(session.attempts, isEmpty);
      expect(find.text('Enter the 6-digit SMS code.'), findsOneWidget);
      await t.enterText(find.byKey(_pin), '999999');
      await _tap(t, 'Verify code');
      expect(find.textContaining('incorrect or expired'), findsOneWidget);
      expect(session.token, isNull);
      await t.enterText(find.byKey(_pin), '042021');
      await _tap(t, 'Verify code', twice: true);
      await t.pumpAndSettle();
      expect(session.attempts, [
        (_mobile, '999999', null),
        (_mobile, '042021', null),
      ]);
      expect(router.state.uri.path, '/privacy');
      expect(router.state.uri.queryParameters['next'], '/invite/$_invite');
      expect(session.commands, isEmpty);
      await t.enterText(find.byType(TextField), 'Test Member');
      final consent = find.byType(Checkbox);
      await t.ensureVisible(consent);
      await t.pumpAndSettle();
      await t.tap(consent);
      await t.pumpAndSettle();
      expect(t.widget<Checkbox>(consent).value, isTrue);
      await _tap(t, 'Continue');
      await t.pumpAndSettle();
      expect(router.state.uri.path, '/invite/$_invite');
      expect(find.text('Accept'), findsOneWidget);
      expect(session.commands, ['/me/consent', '/invites/preview']);
    },
  );

  testWidgets(
    'Cooldown follows normalized targets, survives edits and clears old codes',
    (t) async {
      final session = _SignInSession();
      await _open(t, session);
      await t.enterText(find.byKey(_input), _mobile);
      await _tap(t, 'Send SMS code');
      await t.enterText(find.byKey(_pin), '456789');
      await _tap(t, 'Edit number');
      await t.enterText(find.byKey(_input), '98765-43210');
      await _tap(t, 'Send SMS code');
      expect(session.requests, [(_mobile, false)]);
      await t.enterText(find.byKey(_input), '9876543211');
      await _tap(t, 'Send SMS code');
      expect(find.text('456789'), findsNothing);
      expect(find.text('+91 ••••••3211'), findsOneWidget);
      await t.pump(const Duration(seconds: 58));
      expect(find.text('Resend code'), findsNothing);
      await t.pump(const Duration(seconds: 2));
      await _tap(t, 'Resend code', twice: true);
      expect(session.requests, [
        (_mobile, false),
        ('+919876543211', false),
        ('+919876543211', false),
      ]);
      expect(session.attempts, isEmpty);
    },
  );

  testWidgets(
    'SMS failure preserves typed input and permits email without another SMS',
    (t) async {
      final session = _SignInSession()
        ..failure = const ApiIssue('sms_unavailable', 503);
      await _open(t, session);
      await t.enterText(find.byKey(_input), '9876543210');
      await _tap(t, 'Send SMS code');
      expect(find.textContaining('SMS is unavailable'), findsOneWidget);
      expect(find.text('9876543210'), findsOneWidget);
      await _tap(t, 'Send SMS code');
      expect(session.requests, hasLength(1));
      await _tap(t, 'Use email instead');
      expect(find.textContaining('SMS is unavailable'), findsNothing);
      session.failure = null;
      await t.enterText(find.byType(TextField), _mobile);
      await _tap(t, 'Send code');
      expect(session.requests, hasLength(1));
      await t.enterText(find.byType(TextField), 'user@example.org');
      await _tap(t, 'Send code');
      expect(session.requests.last, ('user@example.org', false));
      await t.enterText(find.byType(TextField).last, '042021');
      await _tap(t, 'Verify code');
      expect(session.attempts.single, ('user@example.org', '042021', null));
    },
  );

  testWidgets('An email challenge survives SMS becoming available', (t) async {
    final session = _SignInSession(sms: false)..hold = Completer<void>();
    await _open(t, session);
    await t.enterText(find.byType(TextField), 'user@example.org');
    await _tap(t, 'Send code');
    session.phoneEnabled = true;
    session.hold!.complete();
    await t.pumpAndSettle();
    expect(find.byKey(_input), findsNothing);
    expect(find.text('Use mobile number'), findsOneWidget);
    await t.enterText(find.byType(TextField).last, '042021');
    await _tap(t, 'Verify code');
    expect(session.attempts.single, ('user@example.org', '042021', null));
  });

  testWidgets('Disabled SMS keeps email, password and recovery available', (
    t,
  ) async {
    final session = _SignInSession(sms: false);
    await _open(t, session);
    expect(find.byKey(_input), findsNothing);
    expect(find.text('+91'), findsNothing);
    expect(find.text('Use mobile number'), findsNothing);
    await _tap(t, 'Use a password');
    await t.enterText(find.byType(TextField).first, 'user@example.org');
    await t.enterText(find.byType(TextField).last, 'test-only');
    await _tap(t, 'Sign in');
    expect(session.passwords.single, ('user@example.org', 'test-only'));
    await _tap(t, 'Recover account');
    await _tap(t, 'Send code');
    expect(session.requests.single, ('user@example.org', true));
    await t.enterText(find.byType(TextField).at(1), 'new-test-only');
    await t.enterText(find.byType(TextField).last, '042021');
    await _tap(t, 'Verify code');
    expect(session.attempts.single, (
      'user@example.org',
      '042021',
      'new-test-only',
    ));
  });

  for (final lang in Words.languageNames.keys.where((code) => code != 'en')) {
    testWidgets('Narrow $lang mobile entry, errors and alternate method', (
      t,
    ) async {
      final strings =
          jsonDecode(File('lib/l10n/app_$lang.arb').readAsStringSync()) as Json;
      final session = _SignInSession()
        ..failure = const ApiIssue('sms_rate_limit', 429);
      await _open(t, session, language: lang);
      await t.enterText(find.byKey(_input), '9876543210');
      await _tap(t, strings['sendSmsCode']);
      expect(find.text(strings['sms_rate_limit']), findsOneWidget);
      await _tap(t, strings['useEmailInstead']);
      expect(find.text(strings['email']), findsOneWidget);
      await _tap(t, strings['useMobileNumber']);
      expect(find.text('+91'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}

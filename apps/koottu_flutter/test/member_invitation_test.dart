import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/member_invitation.dart';
import 'package:koottu/shared/mobile_input.dart';

const _link = 'https://test.invalid/join#/invite/example';
const _group = {'id': 'test', 'name': 'Community Kitchen'};

class _Leader extends Session {
  _Leader() {
    token = 'test-only';
    phoneEnabled = true;
    me = {
      'profile': {'id': 'user'},
      'group': _group,
      'role': 'leader',
    };
  }

  final writes = <Json>[];
  final keys = <String?>[];
  Completer<Json>? pending;

  void loseLeaderAccess() {
    me!['role'] = 'member';
    notifyListeners();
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
    expect(path, '/groups/test/invites');
    writes.add(body!);
    keys.add(key);
    if (pending != null) return pending!.future;
    return body['delivery'] == 'email'
        ? {'email_status': 'queued'}
        : {'url': _link};
  }
}

Future<String Function(String)> _open(
  WidgetTester t,
  _Leader leader, {
  String language = 'en',
  double scale = 1,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(320, 650);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    MaterialApp(
      theme: theme(),
      supportedLocales: Words.locales,
      locale: Locale(language),
      localizationsDelegates: const [
        WordsDelegate(),
        ...GlobalMaterialLocalizations.delegates,
      ],
      builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () => showMemberInvitation(c, leader, _group),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  final context = t.element(find.text('Open'));
  await t.tap(find.text('Open'));
  await t.pumpAndSettle();
  return (key) => tr(context, key);
}

Future<void> _tap(WidgetTester t, String label) async {
  final button = find.text(label);
  await t.pumpAndSettle();
  await Scrollable.ensureVisible(t.element(button), alignment: .5);
  await t.pumpAndSettle();
  await t.tap(button);
  await t.pumpAndSettle();
}

void main() {
  test(
    'mobile formatter preserves the caret and never truncates invalid numbers',
    () {
      const formatter = IndianMobileFormatter();
      const typed = TextEditingValue(
        text: '९८',
        selection: TextSelection.collapsed(offset: 1),
      );
      final partial = formatter.formatEditUpdate(TextEditingValue.empty, typed);
      expect(partial.text, '98');
      expect(partial.selection, typed.selection);
      const composing = TextEditingValue(
        text: '९',
        composing: TextRange(start: 0, end: 1),
      );
      expect(formatter.formatEditUpdate(typed, composing), composing);
      const tooLong = TextEditingValue(text: '+91 98765432100');
      expect(formatter.formatEditUpdate(typed, tooLong).text, tooLong.text);
    },
  );

  testWidgets(
    'WhatsApp is first, shows +91 once, and validates before sharing',
    (t) async {
      final api = _Leader();
      final word = await _open(t, api);
      expect(find.text('+91'), findsOneWidget);
      expect(find.text('Enter phone number'), findsOneWidget);
      expect(
        t.widget<TextField>(find.byType(TextField)).keyboardType,
        TextInputType.phone,
      );
      await t.enterText(find.byType(TextField), '1234567890');
      await _tap(t, word('createInvitation'));
      expect(find.text(word('invalid_mobile')), findsOneWidget);
      expect(api.writes, isEmpty);
      await t.enterText(find.byType(TextField), '+91 ൯൮൭൬൫ ൪൩൨൧൦');
      await t.pump();
      expect(find.text('9876543210'), findsOneWidget);
      await _tap(t, word('inviteViaEmail'));
      expect(find.text('+91'), findsNothing);
      expect(find.text('9876543210'), findsNothing);
      await t.enterText(find.byType(TextField), '9876543210');
      await _tap(t, word('createInvitation'));
      expect(find.text(word('signinEmailInvalid')), findsOneWidget);
      await _tap(t, word('inviteViaWhatsApp'));
      expect(find.text('9876543210'), findsOneWidget);
      await _tap(t, word('createInvitation'));
      expect(api.writes.single, {
        'email': '+919876543210',
        'delivery': 'whatsapp',
        'role': 'member',
      });
      expect(find.text(word('openWhatsApp')), findsOneWidget);
      expect(find.text(word('copyLink')), findsOneWidget);
    },
  );

  testWidgets('WhatsApp can still invite a member who uses email', (t) async {
    final api = _Leader();
    final word = await _open(t, api);
    await _tap(t, word('inviteWhatsAppEmail'));
    expect(find.text('+91'), findsNothing);
    await t.enterText(find.byType(TextField), ' Member@Example.invalid ');
    await _tap(t, word('createInvitation'));
    expect(api.writes.single, {
      'email': 'member@example.invalid',
      'delivery': 'whatsapp',
      'role': 'member',
    });
  });

  testWidgets('copy shares only the link and the selected role is preserved', (
    t,
  ) async {
    final api = _Leader();
    final word = await _open(t, api);
    await _tap(t, word('member'));
    await t.tap(find.text(word('operator')).last);
    await t.pumpAndSettle();
    await _tap(t, word('inviteViaEmail'));
    await _tap(t, word('inviteViaWhatsApp'));
    await t.enterText(find.byType(TextField), '9876543210');
    await _tap(t, word('createInvitation'));
    expect(api.writes.single['role'], 'operator');
    final clipboard = <String>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add(call.arguments['text']);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _tap(t, word('copyLink'));
    expect(clipboard, [_link]);
    expect(find.text(word('linkCopied')), findsOneWidget);
    expect(api.writes, hasLength(1));
  });

  testWidgets(
    'lost acknowledgement reuses the request key and ignores duplicate taps',
    (t) async {
      final api = _Leader()..pending = Completer<Json>();
      final word = await _open(t, api);
      await t.enterText(find.byType(TextField), '9876543210');
      final button = find.text(word('createInvitation'));
      await t.ensureVisible(button);
      await t.tap(button);
      await t.tap(button);
      await t.pump();
      expect(api.writes, hasLength(1));
      api.pending!.completeError(const ApiIssue('request_failed', 503));
      await t.pumpAndSettle();
      expect(find.text(word('request_failed')), findsOneWidget);
      api.pending = null;
      await _tap(t, word('createInvitation'));
      expect(api.keys.first, isNotNull);
      expect(api.keys, [api.keys.first, api.keys.first]);
      expect(find.text(word('openWhatsApp')), findsOneWidget);
    },
  );

  testWidgets('a delayed invitation never appears under a different account', (
    t,
  ) async {
    final api = _Leader()..pending = Completer<Json>();
    final word = await _open(t, api);
    await t.enterText(find.byType(TextField), '9876543210');
    await t.tap(find.text(word('createInvitation')));
    await t.pump();
    expect(api.writes, hasLength(1));
    api.generation++;
    api.pending!.complete({'url': _link});
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsNothing);
  });

  testWidgets('a role change immediately hides the link and sharing actions', (
    t,
  ) async {
    final api = _Leader();
    final word = await _open(t, api);
    await t.enterText(find.byType(TextField), '9876543210');
    await _tap(t, word('createInvitation'));
    expect(find.byType(SelectableText), findsOneWidget);
    api.loseLeaderAccess();
    await t.pumpAndSettle();
    expect(find.text(word('session_changed')), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    expect(find.text(word('openWhatsApp')), findsNothing);
    expect(find.text(word('copyLink')), findsNothing);
  });

  for (final lang in Words.languageNames.keys) {
    testWidgets('large $lang text with keyboard at 320px stays scrollable', (
      t,
    ) async {
      final api = _Leader();
      final word = await _open(t, api, language: lang, scale: 2);
      t.view.viewInsets = const FakeViewPadding(bottom: 275);
      addTearDown(t.view.resetViewInsets);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '9876543210');
      await _tap(t, word('createInvitation'));
      expect(api.writes, hasLength(1));
      expect(find.text(word('openWhatsApp')), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}

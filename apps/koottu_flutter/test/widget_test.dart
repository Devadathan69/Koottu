import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/shared/forms.dart';
import 'package:koottu/features/leader.dart';
import 'package:koottu/features/onboarding.dart';
import 'package:koottu/features/utilities.dart';
import 'package:koottu/features/voice.dart';
import 'package:koottu/main.dart' show routes;

class _TestSession extends Session {
  Json? changes;
  Completer<Json>? speech;
  int registrations = 0;

  _TestSession() {
    token = 'test-only';
    me = {
      'role': 'member',
      'group': {'id': 'staging-fixture', 'name': 'Test group'},
      'profile': {
        'preferences': {'notify': true, 'quiet_start': 23, 'quiet_end': 7},
      },
    };
  }

  @override
  Future<void> configurePush(bool enabled) async {
    expect(enabled, isTrue);
    registrations++;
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
    if (path == '/speech/speak') return (speech = Completer<Json>()).future;
    if (path == '/groups/staging-fixture/business-type') {
      me!['group']['business_type'] = body!['business_type'];
      changes = body;
      return body;
    }
    expect(path, '/me/preferences');
    changes = body;
    return {};
  }

  @override
  Future<void> identity({bool renewSession = true}) async {}
}

class _InviteSession extends _TestSession {
  static const link = 'https://test.invalid/#/invite/test-invitation';
  final invites = <Json>[];

  _InviteSession() {
    me!['role'] = 'leader';
  }

  @override
  Future<Json> read(String path) async {
    expect(path, '/team');
    return {'items': [], 'invites': [], 'availability': []};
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
    expect(path, '/groups/staging-fixture/invites');
    invites.add(body!);
    return body['delivery'] == 'email'
        ? {'email_status': 'queued'}
        : {'url': link};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('A leader can email an invitation or prepare it for WhatsApp', (
    tester,
  ) async {
    rootBundle.evict('lib/l10n/app_en.arb');
    addTearDown(() => rootBundle.evict('lib/l10n/app_en.arb'));
    final session = _InviteSession();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionProvider.overrideWith((ref) => session)],
        child: MaterialApp(
          theme: theme(),
          locale: const Locale('en'),
          supportedLocales: Words.locales,
          localizationsDelegates: const [
            WordsDelegate(),
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: const Leader('team'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final channel in ['email', 'whatsapp']) {
      await tester.tap(find.text('Invite a member'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      if (channel == 'whatsapp') {
        await tester.tap(find.byType(DropdownButtonFormField<String>).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(find.text('WhatsApp').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }
      await tester.enterText(find.byType(TextFormField), 'member@test.invalid');
      await tester.tap(find.text('Create invitation'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(session.invites.last, {
        'email': 'member@test.invalid',
        'role': 'member',
        'delivery': channel,
      });
      if (channel == 'email') {
        expect(find.text('Invitation email queued'), findsOneWidget);
      } else {
        expect(find.text('Open WhatsApp composer'), findsOneWidget);
        expect(
          tester.widget<SelectableText>(find.byType(SelectableText)).data,
          contains(_InviteSession.link),
        );
        await tester.tap(find.text('Done'));
      }
      await tester.pumpAndSettle();
    }
    expect(session.invites, hasLength(2));
  });

  testWidgets(
    'Routing clears email callback credentials and hides error URLs',
    (tester) async {
      final session = Session();
      final router = routes(session);
      addTearDown(router.dispose);
      addTearDown(() => rootBundle.evict('lib/l10n/app_en.arb'));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWith((ref) => session)],
          child: MaterialApp.router(
            routerConfig: router,
            supportedLocales: Words.locales,
            localizationsDelegates: const [
              WordsDelegate(),
              ...GlobalMaterialLocalizations.delegates,
            ],
          ),
        ),
      );

      const callback =
          '/access_token=sample-access&refresh_token=sample-refresh';
      for (final location in [
        callback,
        '/loading?next=${Uri.encodeComponent(callback)}',
      ]) {
        router.go(location);
        await tester.pump();
        final uri = router.routerDelegate.currentConfiguration.uri;
        expect(uri.path, '/loading');
        expect(uri.queryParameters['next'], '/');
      }

      session.ready = true;
      router.refresh();
      await tester.pumpAndSettle();
      expect(find.byType(Welcome), findsOneWidget);

      session.token = 'sample-session';
      router.go('/unknown?detail=sample-route-detail');
      await tester.pumpAndSettle();
      expect(find.text('Page not found'), findsOneWidget);
      expect(find.textContaining('sample-route-detail'), findsNothing);
    },
  );

  test('rupee display preserves integer paise and Indian grouping', () {
    expect(parsePaise('₹१,३२०.५०'), 132050);
    expect(parsePaise('൩൨൦'), 32000);
    expect(parsePaise('4,00'), isNull);
    expect(money(132000), '₹1,320');
    expect(money(32000), '₹320');
    expect(money(1000050), '₹10,000.50');
  });

  for (final code in ['en', 'ml', 'hi']) {
    testWidgets('Four role choices fit a narrow phone at large text in $code', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: theme(),
            locale: Locale(code),
            supportedLocales: Words.locales,
            localizationsDelegates: const [
              WordsDelegate(),
              ...GlobalMaterialLocalizations.delegates,
            ],
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
            home: const Welcome(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final words = Localizations.of<Words>(
        tester.element(find.byType(Welcome)),
        Words,
      )!;
      for (final key in ['groupLeader', 'shgMember', 'buyer', 'cafe']) {
        expect(find.text(words.values[key]), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('A second phone can register and edit the saved quiet hours', (
    tester,
  ) async {
    rootBundle.evict('lib/l10n/app_en.arb');
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = _TestSession();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionProvider.overrideWith((ref) => session)],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: Words.locales,
          localizationsDelegates: const [
            WordsDelegate(),
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: const Utilities('settings'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final enable = find.text('Enable alerts on this device');
    expect(find.text('Edit business type'), findsNothing);
    expect(tester.takeException(), isNull);
    expect(enable, findsOneWidget);
    await tester.ensureVisible(enable);
    await tester.tap(enable);
    await tester.pumpAndSettle();
    expect(session.registrations, 1);
    expect(session.changes, isNull);
    final quiet = find.text('Quiet hours for notifications');
    await tester.ensureVisible(quiet);
    await tester.tap(quiet);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Asia/Kolkata'),
      'Asia/Colombo',
    );
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(session.changes, {
      'quiet_start': 23,
      'quiet_end': 7,
      'timezone': 'Asia/Colombo',
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('A leader can choose a business type or save a custom one', (
    tester,
  ) async {
    rootBundle.evict('lib/l10n/app_en.arb');
    final session = _TestSession();
    session.me!['role'] = 'leader';
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionProvider.overrideWith((ref) => session)],
        child: MaterialApp(
          supportedLocales: Words.locales,
          localizationsDelegates: const [
            WordsDelegate(),
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: const Utilities('settings'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final edit = find.text('Edit business type');
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ActionChip, 'Restaurant or catering'));
    await tester.pumpAndSettle();
    final input = find.byType(TextFormField);
    expect(
      tester.widget<TextFormField>(input).controller!.text,
      'Restaurant or catering',
    );
    await tester.enterText(input, 'Homemade snacks delivery');
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(session.changes, {'business_type': 'Homemade snacks delivery'});
    expect(find.text('Homemade snacks delivery'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'A late speech failure cannot read a cancelled or previous account aloud',
    (tester) async {
      rootBundle.evict('lib/l10n/app_en.arb');
      final session = _TestSession();
      const voice = MethodChannel('in.koottu/device_voice');
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(voice, (call) async {
        calls.add(call.method);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(voice, null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWith((ref) => session)],
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: [
              WordsDelegate(),
              ...GlobalMaterialLocalizations.delegates,
            ],
            home: Scaffold(body: ReadAloud('A private account explanation')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final stop in [true, false]) {
        await tester.tap(find.byIcon(Icons.volume_up_outlined));
        await tester.pump();
        if (stop) {
          await tester.tap(find.byIcon(Icons.stop));
        } else {
          session.generation++;
        }
        session.speech!.completeError(
          const ApiIssue('connection_unavailable', 503),
        );
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.volume_up_outlined), findsOneWidget);
      }
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}

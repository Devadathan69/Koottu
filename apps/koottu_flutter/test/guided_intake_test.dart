import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/guided_questions.dart';
import 'package:koottu/features/intake.dart';

const composer = ValueKey('guided-composer');
const recordChannel = MethodChannel('com.llfbandit.record/messages');

class TestWordsDelegate extends WordsDelegate {
  final Words words = Words(
    jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync()) as Json,
  );

  @override
  Future<Words> load(Locale locale) => SynchronousFuture(words);
}

class IntakeSession extends Session {
  final local = <String, String>{};
  final writes = <(String?, Json)>[];
  final interpretations = <Json>[];
  final create = Completer<Json>();
  String? voiceDraft;
  Json Function(Json)? interpret;

  IntakeSession([String business = 'Restaurant']) {
    token = 'test-only';
    me = {
      'role': 'leader',
      'group': {
        'id': 'group',
        'name': 'Intake test',
        'business_type': business,
      },
    };
  }

  @override
  Future<Json> draft(String name) async =>
      jsonDecode(local[name] ?? '{}') as Json;

  @override
  Future<void> saveDraft(String name, Json data) async {
    local[name] = jsonEncode(data);
  }

  @override
  Future<void> enqueueVoice(
    String name,
    String key, {
    String? recordedIn,
  }) async => voiceDraft = name;

  @override
  Future<void> synchronize({bool retryFailed = false}) async {
    expect(retryFailed, isTrue);
    final name = voiceDraft!;
    await saveDraft(name, {
      ...await draft(name),
      'media': 'private-media',
      'transcript': 'മന്തി 60 packs; ₹180 per pack',
    });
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
    if (path == '/orders/intake/interpret') {
      interpretations.add(body!);
      return interpret?.call(body) ?? {'provider': 'local_fallback'};
    }
    expect(path, '/orders');
    writes.add((key, body!));
    return create.future;
  }
}

Future<GoRouter> showIntake(
  WidgetTester tester,
  IntakeSession session,
  Size size,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final router = GoRouter(
    initialLocation: '/orders/new',
    overridePlatformDefaultLocation: true,
    routes: [
      GoRoute(
        path: '/welcome',
        builder: (_, _) => const Scaffold(body: Text('Welcome route')),
      ),
      GoRoute(path: '/orders/new', builder: (_, _) => const Intake()),
      GoRoute(
        path: '/orders/:id',
        builder: (_, state) =>
            Scaffold(body: Text('Order ${state.pathParameters['id']}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((ref) => session)],
      child: MaterialApp.router(
        theme: theme(),
        locale: const Locale('en'),
        supportedLocales: Words.locales,
        localizationsDelegates: [
          TestWordsDelegate(),
          ...GlobalMaterialLocalizations.delegates,
        ],
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

Future<void> tap(WidgetTester tester, String label) async {
  final matches = find.text(label);
  expect(
    matches,
    findsWidgets,
    reason: tester
        .widgetList<Text>(find.byType(Text))
        .map((w) => w.data)
        .join(' | '),
  );
  final control = matches.last;
  await tester.ensureVisible(control);
  await tester.tap(control);
  await tester.pumpAndSettle();
}

Future<void> reply(WidgetTester tester, String value) async {
  await tester.enterText(find.byKey(composer), value);
  await tester.tap(find.byTooltip('Send reply'));
  await tester.pumpAndSettle();
}

Json foodDraft([Json extra = const {}]) => {
  'version': 1,
  'business': 'food',
  'answers': {
    'title': 'College fest lunch',
    'product': 'Chicken mandhi',
    'quantity': 50,
    'unit': 'pack',
    'price_paise': 18000,
    'price_basis': 'unit',
    'price_status': 'agreed',
    'buyer_name': 'Test Buyer',
    'buyer_email': 'buyer@example.test',
    'due': '2026-12-13',
    'delivery_method': 'delivery',
    'due_time': '12:30',
    'advance_paise': 200000,
    'payment_terms': 'Balance on delivery',
    'criteria': 'Hot at handover',
  },
  ...extra,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('buyer numbers use one +91 and retain email or verified E.164', () {
    final contact = questionByField[AnswerField.contact]!;
    Object? parse(String value) => contact.direct(value, mayBeCompound: false);
    for (final value in [
      '9876543210',
      '09876543210',
      '91 98765-43210',
      '+91 (98765) 43210',
      '൯൮൭൬൫൪൩൨൧൦',
      '९८७६५४३२१०',
    ]) {
      expect(parse(value), '+919876543210');
    }
    expect(parse(' Buyer+tag@EXAMPLE.org '), 'buyer+tag@example.org');
    expect(parse('+12025550100'), '+12025550100');
    for (final value in [
      '1234567890',
      '+911234567890',
      '+91+919876543210',
      '98765432101',
      '9876543210; buyer@example.org',
      '9876543210 or 9876543211',
    ]) {
      expect(parse(value), isNull);
    }
  });

  testWidgets(
    'a buyer mobile is normalized before saving or switching to manual entry',
    (tester) async {
      final session = IntakeSession();
      final draft = foodDraft();
      (draft['answers'] as Json).remove('buyer_email');
      await session.saveDraft('order', {'key': 'test-buyer', 'guided': draft});
      await showIntake(tester, session, const Size(390, 820));
      expect(find.textContaining('We add +91'), findsOneWidget);
      await reply(tester, '98765 43210');
      expect(session.interpretations, isEmpty);
      final saved = (await session.draft('order'))['guided'];
      expect(saved['answers']['buyer_email'], '+919876543210');
      expect(find.textContaining('+919876543210'), findsOneWidget);
      await tap(tester, 'Enter manually');
      expect(
        (await session.draft('order'))['extracted']['buyer_email'],
        '+919876543210',
      );
      expect(session.writes, isEmpty);
    },
  );

  test('relevance, dependencies, already-filled fields and Other', () {
    expect(businessDefault('Restaurant and catering'), Business.food);
    expect(businessDefault('Bag making'), Business.bags);
    final food = GuidedDraft.fromJson(foodDraft());
    expect(food.nextQuestion, isNull);
    expect(
      food.applicable.map((q) => q.field),
      isNot(contains(AnswerField.material)),
    );
    final other = GuidedDraft.fromJson({
      'business': 'other',
      'answers': {'title': 'Order'},
    });
    expect(other.nextQuestion!.message(Business.other), 'intakeAskProduct');
    expect(
      other.applicable.map((q) => q.field),
      isNot(contains(AnswerField.time)),
    );
    expect(
      other.applicable.where((q) => q.field == AnswerField.specs),
      hasLength(1),
    );
    other.answers.addAll({
      'product': 'Plates',
      'quantity': 15,
      'unit': 'piece',
    });
    expect(other.nextQuestion!.field, AnswerField.price);
  });

  test('category and product changes retain common details for review', () {
    final food = GuidedDraft.fromJson(foodDraft());
    food.answers.addAll({
      'dietary_notes': 'Buyer requests no peanut garnish',
      'packaging': 'Boxes',
    });
    final stale = food.staleDetails(Business.bags);
    expect(stale, {
      AnswerField.packaging,
      AnswerField.diet,
      AnswerField.time,
      AnswerField.specs,
    });
    food.changeBusiness(Business.bags, stale);
    expect(food.answers['advance_paise'], 200000);
    expect(food.answers['buyer_name'], 'Test Buyer');
    expect(food.answers.containsKey('dietary_notes'), isFalse);
    expect(food.nextQuestion!.field, AnswerField.material);
  });

  test('exact dates, ambiguous units and integer price arithmetic', () {
    expect(exactDate('Friday'), isNull);
    expect(exactDate('31/02/2026'), isNull);
    expect(exactDate('13/12/2026'), '2026-12-13');
    expect(
      questionByField[AnswerField.unit]!.direct(
        'packs or boxes',
        mayBeCompound: false,
      ),
      isNull,
    );
    expect(
      questionByField[AnswerField.payment]!.direct(
        'Balance on delivery',
        mayBeCompound: false,
      ),
      'Balance on delivery',
    );
    final food = GuidedDraft.fromJson(foodDraft());
    expect(exactMoney(food.total!), '₹9,000');
    food.answers['price_basis'] = 'total';
    food.answers['price_paise'] = 1080000;
    expect(exactMoney(food.total!), '₹10,800');
    expect(food.unitPrice, 21600);
    food.answers['quantity'] = 7;
    expect(food.priceError, 'intake_total_precision');
  });

  testWidgets(
    'narrow chat restores input, keeps typed fallback and does not send dictation',
    (tester) async {
      final session = IntakeSession();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        recordChannel,
        (call) async => call.method == 'hasPermission' ? false : null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(recordChannel, null),
      );
      final router = await showIntake(tester, session, const Size(390, 820));
      expect(find.text('Food & catering'), findsOneWidget);
      await tap(tester, 'Continue');
      await reply(tester, 'College fest lunch');
      await tester.enterText(find.byKey(composer), 'Chicken mandhi');
      await tester.pumpAndSettle();
      router.go('/welcome');
      await tester.pumpAndSettle();
      expect(find.text('Welcome route'), findsOneWidget);
      router.go('/orders/new');
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byKey(composer)).controller!.text,
        'Chicken mandhi',
      );

      await tester.tap(find.byTooltip('Record by voice'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byKey(composer)).controller!.text,
        'Chicken mandhi',
      );
      final key = (await session.draft('order'))['key'];
      await session.saveDraft('audio:guided:$key:product', {
        'bytes': 'AAAA',
        'key': 'test-audio',
      });
      router.go('/welcome');
      await tester.pumpAndSettle();
      router.go('/orders/new');
      await tester.pumpAndSettle();
      await tap(tester, 'Retry saved recording');
      expect(
        tester.widget<TextField>(find.byKey(composer)).controller!.text,
        contains('മന്തി 60 packs'),
      );
      expect(session.interpretations, isEmpty);
      await tester.tap(find.byTooltip('Send reply'));
      await tester.pumpAndSettle();
      expect(session.interpretations, hasLength(1));
      expect(
        tester.widget<TextField>(find.byKey(composer)).controller!.text,
        contains('₹180 per pack'),
      );
      expect(session.writes, isEmpty);
      await tap(tester, 'Enter manually');
      expect(find.text('What did the buyer ask for?'), findsOneWidget);
      expect(
        (await session.draft('order'))['source'],
        contains('₹180 per pack'),
      );
    },
  );

  testWidgets(
    'desktop review recomputes after a correction and sends one frozen create',
    (tester) async {
      final session = IntakeSession();
      await session.saveDraft('order', {
        'key': 'same-create-key',
        'guided': foodDraft(),
      });
      await showIntake(tester, session, const Size(1170, 875));
      await tap(tester, 'Review order');
      expect(find.text('50 Packs × ₹180 = ₹9,000'), findsOneWidget);
      final editItems = find.text('Edit Items & specs');
      await tester.ensureVisible(editItems);
      await tester.tap(editItems);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tap(tester, 'Quantity');
      await reply(tester, '60');
      expect(find.textContaining('from 50 Packs to 60 Packs'), findsOneWidget);
      expect(
        (await session.draft('order'))['guided']['answers']['quantity'],
        50,
      );
      await tap(tester, 'Apply change');
      await tap(tester, 'Review order');
      expect(find.text('60 Packs × ₹180 = ₹10,800'), findsOneWidget);
      expect(session.writes, isEmpty);
      final button = find.text('Confirm & create order');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.tap(button);
      await tester.pump();
      expect(session.writes, hasLength(1));
      expect(session.writes.single.$1, 'same-create-key');
      expect(
        session.writes.single.$2['reviewed']['guided']['answers']['quantity'],
        60,
      );
      expect((await session.draft('order'))['guided_submission'], isNotNull);
      session.create.complete({'id': 'sample', 'version': 2});
      await tester.pumpAndSettle();
      expect(find.text('Order sample'), findsOneWidget);
      expect(await session.draft('order'), isEmpty);
    },
  );

  testWidgets('old manual draft still opens as entered', (tester) async {
    final session = IntakeSession();
    await session.saveDraft('order', {
      'title': 'Saved tote order',
      'source': 'Cotton tote with a zip',
    });
    await showIntake(tester, session, const Size(390, 840));
    final inputs = tester
        .widgetList<EditableText>(find.byType(EditableText))
        .map((input) => input.controller.text);
    expect(
      inputs,
      containsAll(['Saved tote order', 'Cotton tote with a zip']),
      reason: tester
          .widgetList<Text>(find.byType(Text))
          .map((w) => w.data)
          .join(' | '),
    );
    expect(find.byKey(composer), findsNothing);
    expect(session.writes, isEmpty);
  });
}

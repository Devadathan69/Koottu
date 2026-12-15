import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/intake.dart';
import 'package:koottu/features/order_starter.dart';
import 'package:koottu/features/voice.dart';
import 'guided_intake_test.dart'
    show IntakeSession, TestWordsDelegate, showIntake, foodDraft;

Future<void> tap(WidgetTester t, String label) async {
  final target = find.text(label).last;
  await t.pump();
  await t.ensureVisible(target);
  await t.pump();
  await t.tap(target);
  if (label == 'Recent buyers' || label == 'QA Canteen') {
    // The busy indicator stays active behind the two modal steps.
    await t.pump();
    await t.pump(const Duration(milliseconds: 420));
    await t.pump(const Duration(milliseconds: 420));
  } else {
    await t.pumpAndSettle();
  }
}

Json _previous() => {
  'id': 'lunch',
  'group_id': 'group',
  'revision': 3,
  'title': 'Lunch for 50 on 13 December',
  'source': 'Old source',
  'payments': [
    {'amount_paise': 12000},
  ],
  'draft': {
    'media_id': 'old',
    'intake': {'business_type': 'food'},
  },
  'spec': {
    'group_id': 'group',
    'order_id': 'lunch',
    'revision': 3,
    'fields': {...foodDraft()['answers'], 'unit_price_paise': 18000},
  },
};

class _Session extends IntakeSession {
  final reads = <String>[];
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
    if (method == 'POST') {
      return super.request(method, path, body: body, key: key);
    }
    expect(method, 'GET');
    reads.add(path);
    if (path == '/orders/intake/customers') {
      return {
        'items': [
          {'name': 'QA Canteen', 'email': 'canteen@example.test'},
          {'name': 'QA Shop', 'email': '+919000000008'},
        ],
      };
    }
    expect(path, '/orders/lunch');
    return _previous();
  }
}

Future<void> _open(
  WidgetTester t,
  _Session session, {
  String? repeat,
  double scale = 1,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(320, 690);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((ref) => session)],
      child: MaterialApp(
        theme: theme(),
        supportedLocales: Words.locales,
        localizationsDelegates: [
          TestWordsDelegate(),
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Intake(voiceFirst: repeat == null, repeatOrder: repeat),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  test('repeat uses the confirmed group revision only', () {
    expect(
      repeatFields(_previous(), 'group', 'lunch').keys,
      unorderedEquals([
        'buyer_name',
        'buyer_email',
        'product',
        'unit',
        'quantity',
      ]),
    );
    final stale = _previous();
    stale['spec']['revision'] = 2;
    for (final order in [
      stale,
      {..._previous(), 'group_id': 'different'},
      {..._previous(), 'id': 'unrelated'},
      {..._previous(), 'spec': null},
    ]) {
      expect(
        () => repeatFields(order, 'group', 'lunch'),
        throwsA(isA<ApiIssue>()),
      );
    }
  });

  testWidgets(
    'voice transcript can be corrected before questions and never submits',
    (t) async {
      final api = _Session();
      api.interpret = (body) => {
        'candidates': [
          {'field': 'product', 'value': 'Biryani'},
          {
            'field': 'quantity',
            'value': body['reply'].startsWith('65') ? 65 : 60,
          },
          {'field': 'unit', 'value': 'portion'},
          {'field': 'price_paise', 'value': 15000},
          {'field': 'price_basis', 'value': 'unit'},
          {'field': 'material', 'value': 'not for food'},
          {'field': 'due', 'value': '2027-01-01'},
        ],
        'ambiguities': {'due': 'exact_date'},
      };
      await _open(t, api);
      expect(find.byTooltip('Record by voice'), findsOneWidget);
      await t
          .widget<VoiceCapture>(find.byType(VoiceCapture))
          .result('60 പ്ലേറ്റ് ബിരിയാണി ഒന്നിന് 150 രൂപ', 'recording');
      await t.pumpAndSettle();
      expect(api.interpretations, isEmpty);
      await tap(t, 'Find order details');
      expect(find.text('60'), findsOneWidget);
      await tap(t, 'Edit message');
      await t.enterText(find.byType(TextField), '65 plates biryani, ₹150 each');
      await tap(t, 'Find order details');
      expect(find.text('65'), findsOneWidget);
      await tap(t, 'Continue');
      final draft = (await api.draft('order'))['guided'];
      expect(draft['answers']['quantity'], 65);
      expect(draft['answers']['due'], isNull);
      expect(draft['answers']['material'], isNull);
      expect(draft['turns'].first['reply'], '65 plates biryani, ₹150 each');
      expect(find.textContaining('Was that price'), findsOneWidget);
      expect(api.writes, isEmpty);
    },
  );

  testWidgets('repeating requests fresh terms and a valid new quantity', (
    t,
  ) async {
    final api = _Session();
    await _open(t, api, repeat: 'lunch');
    expect(api.reads, ['/orders/lunch']);
    expect(await api.draft('order'), isEmpty);
    await t.enterText(find.byType(TextField), '0');
    await tap(t, 'Use these details');
    expect(find.textContaining('positive whole number'), findsOneWidget);
    await t.enterText(find.byType(TextField), '72');
    await tap(t, 'Use these details');
    final saved = await api.draft('order');
    final fields = saved['guided']['answers'];
    expect(fields, {
      'title': 'Chicken mandhi · Test Buyer',
      'buyer_name': 'Test Buyer',
      'buyer_email': 'buyer@example.test',
      'product': 'Chicken mandhi',
      'quantity': 72,
      'unit': 'pack',
    });
    expect(saved['media'], isNull);
    expect(saved['key'], isNot('lunch'));
    expect(find.textContaining('What price'), findsOneWidget);
    expect(api.writes, isEmpty);
  });

  testWidgets('pending acknowledgements are never overwritten by a shortcut', (
    t,
  ) async {
    final api = _Session();
    final saved = {
      'key': 'retry',
      'guided': foodDraft(),
      'guided_submission': {'retry': true},
    };
    await api.saveDraft('order', saved);
    await _open(t, api, repeat: 'lunch');
    expect(find.text('Continue saved order'), findsOneWidget);
    expect(api.reads, isEmpty);
    expect(await api.draft('order'), saved);
  });

  testWidgets(
    'new draft arriving during review prevents an accidental replacement',
    (t) async {
      final api = _Session();
      await _open(t, api, repeat: 'lunch');
      await api.saveDraft('order', {'key': 'another', 'mode': 'manual'});
      await tap(t, 'Use these details');
      expect(find.text('You have a saved order'), findsOneWidget);
      expect((await api.draft('order'))['key'], 'another');
    },
  );

  testWidgets(
    'recent buyer selection requires confirmation and sets both fields',
    (t) async {
      final api = _Session();
      final saved = foodDraft();
      saved['answers'].remove('buyer_name');
      saved['answers'].remove('buyer_email');
      await api.saveDraft('order', {'key': 'draft', 'guided': saved});
      await showIntake(t, api, const Size(390, 840));
      expect(api.reads, isEmpty);
      await tap(t, 'Recent buyers');
      expect(api.reads, ['/orders/intake/customers']);
      await tap(t, 'QA Canteen');
      expect(find.text('Use this buyer?'), findsOneWidget);
      expect(
        (await api.draft('order'))['guided']['answers']['buyer_email'],
        isNull,
      );
      await tap(t, 'Confirm');
      final answers = (await api.draft('order'))['guided']['answers'];
      expect(answers['buyer_name'], 'QA Canteen');
      expect(answers['buyer_email'], 'canteen@example.test');
      expect(api.writes, isEmpty);
    },
  );

  for (final id in [null, 'lunch']) {
    testWidgets('320px and 180% text for ${id ?? "voice"}', (t) async {
      await _open(t, _Session(), repeat: id, scale: 1.8);
      expect(t.takeException(), isNull);
      expect(find.byType(TextField), findsOneWidget);
    });
  }
}

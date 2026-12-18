import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/member.dart';
import 'package:koottu/features/order_detail.dart';
import 'package:koottu/main.dart' show routes;
import 'package:koottu/shared/forms.dart';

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

  final second = Completer<Json>();
  final writes = <(String, Json)>[];
  Json page(String title, {String? cursor}) => {
    'items': [
      {
        'id': title,
        'title': title,
        'revision': 0,
        'status': 'draft',
        'completed': 0,
      },
    ],
    'next_cursor': cursor,
  };

  @override
  Future<Json> read(String path) async {
    if (path == '/orders') return page('Breakfast', cursor: 'after-breakfast');
    if (path == '/orders?cursor=after-breakfast') return second.future;
    if (path == '/orders/kitchen') {
      return {
        'id': 'kitchen',
        'title': 'Lunch',
        'version': 2,
        'revision': 1,
        'status': 'in_production',
        'payments': [
          for (final name in ['one', 'two'])
            {
              'id': name,
              'method': 'cash',
              'status': 'initiated',
              'direction': 'member_payment',
              'member_id': name,
              'reported_by': 'lead',
              'evidence': 'voucher-$name',
              'amount_paise': 1250,
            },
        ],
        'member_names': {'one': 'Anu', 'two': 'Binu'},
        'corrections': [],
        'settlements': [],
        'timeline': [
          {
            'kind': 'buyer_message',
            'created_at': '2026-12-15T00:00:00Z',
            'payload': {'text': 'Bring lunch by noon.'},
          },
        ],
      };
    }
    throw StateError('Unexpected read $path');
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
    return {};
  }
}

Future<void> _showScreen(
  WidgetTester tester,
  _Leader session,
  String path,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 800);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final router = routes(session)..go(path);
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((ref) => session)],
      child: MaterialApp.router(
        routerConfig: router,
        theme: theme(),
        supportedLocales: Words.locales,
        locale: const Locale('en'),
        localizationsDelegates: const [
          WordsDelegate(),
          ...GlobalMaterialLocalizations.delegates,
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test(
    'money, dates and integer inputs agree with API bounds in all supported scripts',
    () {
      for (final zero in [0x30, 0x0966, 0x0be6, 0x0c66, 0x0ce6, 0x0d66]) {
        String local(String text) => text.replaceAllMapped(
          RegExp('[0-9]'),
          (m) => String.fromCharCode(zero + int.parse(m[0]!)),
        );
        expect(parsePaise(local('₹1,23,456.09')), 12345609);
        expect(parseWhole(local('9876543210')), 9876543210);
        expect(validCalendarDay(local('2028-02-29')), isTrue);
        expect(validCalendarDay(local('2027-02-29')), isFalse);
        expect(validWastePercent(local('100.01')), isFalse);
        expect(validConsumption(local('15.125')), isTrue);
      }
      expect(parsePaise('₹൧,൨൩,൪൫൬.൦൯'), 12345609);
      expect(parsePaise('1,234,567.89'), 123456789);
      expect(parsePaise('123,45,678'), isNull);
      expect(parsePaise('10000000000.01'), isNull);
      expect(parsePaise('10000000000.00'), 1000000000000);
      expect(parseWhole('0x10'), isNull);
      expect(parseWhole('2.5'), isNull);
      expect(parseWhole('-१२'), isNull);
      expect(parseWhole('-१२', signed: true), -12);
      expect(validCalendarDay('२०२८-०२-२९'), isTrue);
      expect(validCalendarDay('2026-02-29'), isFalse);
      expect(validCalendarDay('0000-12-24'), isFalse);
      expect(validWastePercent('101'), isFalse);
      expect(validWastePercent('NaN'), isFalse);
      expect(validConsumption('0.00001'), isFalse);
    },
  );

  test('sample quantities multiply without floating point errors', () {
    expect(sampleConsumption('0.1', 3), '0.3');
    expect(sampleConsumption('.125', 8), '1');
    expect(sampleConsumption('൦.൨൫', 3), '0.75');
    expect(sampleConsumption('0.0001', 5000), '0.5');
    expect(() => sampleConsumption('NaN', 1), throwsA(isA<ApiIssue>()));
  });

  test(
    'negation, unfinished work and prices do not prefill completed units',
    () {
      for (final phrase in [
        '0 done',
        '5 left',
        'not 8',
        'ബാക്കി ൮',
        '₹12',
        '50%',
        '.5 kg',
      ]) {
        expect(progressCount(phrase), isNull, reason: phrase);
      }
      expect(progressCount('Packed १२'), '12');
    },
  );

  test(
    'review only offers evidence appropriate to the method and reviewer',
    () {
      final payment = {
        'reported_by': 'lead',
        'member_id': 'member',
        'method': 'cash',
        'direction': 'member_payment',
      };
      expect(verificationOptions(payment, 'lead', demo: false), isEmpty);
      expect(
        verificationOptions(payment, 'member', demo: false),
        contains('recipient'),
      );
      expect(verificationOptions(payment, 'second-lead', demo: false), [
        'cash_witness',
      ]);
      payment['method'] = 'upi';
      payment.remove('direction');
      expect(verificationOptions(payment, 'lead', demo: false), isEmpty);
      expect(verificationOptions(payment, 'second-lead', demo: false), [
        'bank_statement',
      ]);
      payment['method'] = 'other';
      expect(verificationOptions(payment, 'second-lead', demo: false), isEmpty);
    },
  );

  testWidgets(
    'leaders can see later orders and return without mixing the two pages',
    (tester) async {
      final session = _Leader();
      await _showScreen(tester, session, '/leader/orders');
      expect(find.text('Breakfast'), findsOneWidget);
      await tester.tap(find.text('Next page'));
      await tester.pump();
      expect(find.text('Breakfast'), findsNothing);
      session.second.complete(session.page('Older order'));
      await tester.pumpAndSettle();
      expect(find.text('Older order'), findsOneWidget);
      await tester.tap(find.text('Previous page'));
      await tester.pumpAndSettle();
      expect(find.text('Breakfast'), findsOneWidget);
    },
  );

  testWidgets('leader can read the buyer message in the order timeline', (
    tester,
  ) async {
    await _showScreen(tester, _Leader(), '/orders/kitchen');
    expect(find.text('Bring lunch by noon.'), findsOneWidget);
  });

  testWidgets(
    'failed payment review targets the selected row without inventing a witness',
    (tester) async {
      final session = _Leader();
      await _showScreen(tester, session, '/orders/kitchen/accounts');
      expect(find.text('Binu'), findsOneWidget);
      final review = find.text('Confirm reviewed evidence').last;
      await tester.ensureVisible(review);
      // The underlying page intentionally animates a busy indicator until
      // review finishes. Wait for the dialog transition only.
      Future<void> open(Finder target) async {
        await tester.tap(target);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
      }

      await open(review);
      expect(find.textContaining('voucher-two'), findsWidgets);
      await open(find.byType(DropdownButtonFormField<String>));
      expect(find.text('Independent cash witness'), findsNothing);
      await open(find.text('Failed').last);
      await tester.enterText(find.byType(TextField), 'Transfer returned');
      await open(find.text('Continue'));
      expect(session.writes, isEmpty);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(session.writes.single.$1, '/payments/two/record-evidence');
      expect(session.writes.single.$2, {
        'evidence': 'Transfer returned',
        'outcome': 'failed',
        'reviewed': true,
      });
    },
  );
}

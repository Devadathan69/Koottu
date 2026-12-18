import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/task_offer.dart';

class _Words extends WordsDelegate {
  const _Words();
  @override
  Future<Words> load(Locale locale) => SynchronousFuture(
    Words(
      jsonDecode(
            File('lib/l10n/app_${locale.languageCode}.arb').readAsStringSync(),
          )
          as Json,
    ),
  );
}

class _Leader extends Session {
  final offers = <Json>[];
  final receipts = <String>[];
  bool loseReceipt = false;
  bool? saved;
  _Leader() {
    token = 'test';
    me = {
      'role': 'leader',
      'profile': {'id': 'lead'},
      'group': {'id': 'group'},
      'steps': ['pack'],
    };
  }
  @override
  Future<Json> read(String path) async {
    expect(path, '/team');
    return {
      'items': [
        {'id': 'lead', 'name': 'Leader', 'role': 'leader'},
        {'id': 'member', 'name': 'Anu', 'role': 'member'},
        {'id': 'operator', 'name': 'Operator', 'role': 'operator'},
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
    expect(path, '/orders/order/assignments');
    offers.add(body!);
    receipts.add(key!);
    if (loseReceipt) {
      loseReceipt = false;
      throw const ApiIssue('request_failed', 502);
    }
    return {'assignment_id': 'new'};
  }

  void switchGroup() {
    selectedGroup = 'elsewhere';
    notifyListeners();
  }
}

Json _order([String kind = 'piece']) => {
  'id': 'order',
  'revision': 2,
  'version': 7,
  'group_id': 'group',
  'pay_kind': kind,
  'title': 'Chicken mandhi',
  'spec': {
    'fields': {
      'production_steps': ['Roast the chicken', 'pack'],
      'due': '2099-08-20',
      'unit': 'portion',
    },
  },
  'batches': <Json>[
    {'id': 'one', 'quantity': 100, 'counts': <String, dynamic>{}},
  ],
  'assignments': <Json>[],
};

Future<void> _tap(WidgetTester t, String label) async {
  await t.pumpAndSettle();
  final target = find.text(label).last;
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<Json> _open(
  WidgetTester t,
  _Leader api,
  Json order, {
  String? operation,
  String? batchId,
  String lang = 'en',
  double scale = 1,
}) async {
  t.view.physicalSize = const Size(320, 690);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    MaterialApp(
      theme: theme(),
      locale: Locale(lang),
      supportedLocales: Words.locales,
      localizationsDelegates: const [
        _Words(),
        ...GlobalMaterialLocalizations.delegates,
      ],
      builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () async {
              api.saved = await offerOrderTask(
                c,
                api,
                order,
                operation: operation,
                batchId: batchId,
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await _tap(t, 'Open');
  return (await const _Words().load(Locale(lang))).values;
}

void main() {
  final quantity = find.byKey(const ValueKey('offer-quantity'));
  final rate = find.byKey(const ValueKey('offer-rate'));

  test(
    'offers, accepted tasks and carry reserve only their batch, revision and task',
    () {
      final order = _order();
      final batch = order['batches'].first;
      batch['counts']['carried'] = {'pack': 7};
      const offer = {
        'status': 'accepted',
        'operation': 'pack',
        'revision': 2,
        'batch_id': 'one',
        'quantity': 10,
      };
      order['assignments'] = [
        offer,
        {...offer, 'batch_id': null, 'status': 'proposed'},
        {...offer, 'batch_id': 'two'},
        {...offer, 'operation': 'Roast the chicken'},
        {...offer, 'revision': 1},
        {...offer, 'status': 'declined'},
        {...offer, 'status': 'countered'},
      ];
      expect(remainingForTask(order, batch, 'pack'), 73);
    },
  );

  test('pay follows policy and signed 64-bit paise without floating point', () {
    expect(offerTotal('task', 100, 50000), BigInt.from(50000));
    expect(offerTotal('piece', 100, 50000), BigInt.from(5000000));
    expect(offerTotal('surplus', 100, 1), isNull);
    expect(offerTotal('surplus', 100, 0), BigInt.zero);
    expect(offerTotal('piece', 10000000, 1000000000000), isNull);
    expect(
      offerTotal('piece', 9999999, 99999999999),
      BigInt.parse('999999899990000001'),
    );
  });

  testWidgets(
    'one lot, live total, explicit send and retry after lost receipt',
    (t) async {
      final api = _Leader()..loseReceipt = true;
      await _open(t, api, _order());
      expect(find.text('Choose a batch'), findsNothing);
      await _tap(t, 'Choose a member');
      expect(find.text('Leader'), findsNothing);
      expect(find.text('Operator'), findsNothing);
      await _tap(t, 'Anu');
      await t.enterText(quantity, '१00');
      await t.enterText(rate, '₹500');
      await t.pumpAndSettle();
      expect(find.textContaining('₹500 × 100 = ₹50,000'), findsOneWidget);
      await _tap(t, 'Review offer');
      expect(api.offers, isEmpty);
      expect(find.textContaining('₹500 per accepted unit'), findsOneWidget);
      await _tap(t, 'Send work offer');
      expect(api.saved, isNull);
      await _tap(t, 'Send work offer');
      expect(api.receipts, hasLength(2));
      expect(api.receipts.first, api.receipts.last);
      expect(api.saved, isTrue);
      expect(api.offers.last, {
        'expected_version': 7,
        'expected_pay_kind': 'piece',
        'member_id': 'member',
        'batch_id': 'one',
        'operation': 'Roast the chicken',
        'quantity': 100,
        'rate_paise': 50000,
        'due': '2099-08-20',
      });
    },
  );

  testWidgets('named batch, batch deadline, full quantity and fixed total', (
    t,
  ) async {
    final api = _Leader(), order = _order('task');
    order['batches'].add(<String, dynamic>{
      'id': 'two',
      'quantity': 70,
      'counts': {
        'name': 'Second kitchen',
        'terms': {'due': '2099-08-17'},
        'carried': {'pack': 5},
      },
    });
    await _open(t, api, order, batchId: 'two', operation: 'pack');
    expect(find.textContaining('Second kitchen'), findsWidgets);
    await _tap(t, 'Choose a member');
    await _tap(t, 'Anu');
    await t.enterText(quantity, '66');
    await t.enterText(rate, '500.05');
    await _tap(t, 'Review offer');
    expect(find.textContaining('exceeds the work'), findsOneWidget);
    await _tap(t, 'Use remaining quantity');
    await _tap(t, 'Review offer');
    expect(find.textContaining('₹500.05 once all units'), findsOneWidget);
    expect(find.textContaining('×'), findsNothing);
    await _tap(t, 'Send work offer');
    expect(api.offers.single, containsPair('rate_paise', 50005));
    expect(api.offers.single, containsPair('due', '2099-08-17'));
    expect(api.offers.single, containsPair('quantity', 65));
    expect(api.offers.single, containsPair('batch_id', 'two'));
  });

  testWidgets('surplus is fixed to zero and a group switch prevents sending', (
    t,
  ) async {
    final api = _Leader();
    await _open(t, api, _order('surplus'));
    expect(rate, findsNothing);
    await _tap(t, 'Choose a member');
    await _tap(t, 'Anu');
    await _tap(t, 'Use remaining quantity');
    await _tap(t, 'Review offer');
    expect(find.textContaining('Share of the surplus'), findsOneWidget);
    api.switchGroup();
    await t.pumpAndSettle();
    expect(find.text('Send work offer'), findsNothing);
    expect(api.offers, isEmpty);
  });

  testWidgets('expired dates cannot be sent', (t) async {
    final api = _Leader(), order = _order();
    order['spec']['fields']['due'] = '2001-01-20';
    await _open(t, api, order);
    expect(find.textContaining('delivery date has passed'), findsOneWidget);
    expect(find.text('Review offer'), findsNothing);
  });

  testWidgets('calendar uses the order deadline and sends the chosen day', (
    t,
  ) async {
    final api = _Leader();
    await _open(t, api, _order('surplus'));
    await _tap(t, 'Choose a member');
    await _tap(t, 'Anu');
    await _tap(t, 'Use remaining quantity');
    final calendar = find.byIcon(Icons.calendar_today_outlined);
    await t.ensureVisible(calendar);
    await t.pumpAndSettle();
    await t.tap(calendar);
    await t.pumpAndSettle();
    final picker = t.widget<CalendarDatePicker>(
      find.byType(CalendarDatePicker),
    );
    expect(picker.lastDate, DateTime(2099, 8, 20));
    await _tap(t, '17');
    await _tap(t, 'OK');
    await _tap(t, 'Review offer');
    await _tap(t, 'Send work offer');
    expect(api.offers.single['due'], '2099-08-17');
  });

  for (final lang in Words.languageNames.keys.where((code) => code != 'en')) {
    testWidgets('320px with large type in $lang', (t) async {
      final api = _Leader();
      final words = await _open(
        t,
        api,
        _order('surplus'),
        lang: lang,
        scale: 2,
      );
      await _tap(t, words['offerChooseMember']);
      await _tap(t, 'Anu');
      for (final text in ['Anu', 'Roast the chicken']) {
        final value = find.text(text);
        final parent = find
            .ancestor(of: value, matching: find.byType(IndexedStack))
            .first;
        expect(
          t.getRect(value).top,
          greaterThanOrEqualTo(t.getRect(parent).top),
        );
        expect(
          t.getRect(value).bottom,
          lessThanOrEqualTo(t.getRect(parent).bottom),
        );
      }
      await _tap(t, words['offerUseAll']);
      await _tap(t, words['offerReview']);
      expect(api.offers, isEmpty);
      await _tap(t, words['offerSend']);
      expect(api.offers.single['rate_paise'], 0);
      expect(t.takeException(), isNull);
    });
  }
}

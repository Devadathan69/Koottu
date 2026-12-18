import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/order_detail.dart';
import 'package:koottu/features/order_flow.dart';
import 'package:koottu/features/portals.dart';

const _fields = <String, dynamic>{
  'product': 'Lunch',
  'quantity': 40,
  'unit': 'box',
  'bottleneck': 'cook',
  'unit_price_paise': 10000,
  'finish': 'Packed',
  'due': '2027-03-01',
  'payment_terms': 'Pay on delivery',
};

Json _order(String status) => {
  'id': 'lunch',
  'title': 'Canteen lunch',
  'status': status,
  'revision': 2,
  'spec': {'fields': _fields},
  'quote': {'status': 'approved'},
  'plan': {
    'result': {'status': 'confirmed'},
  },
  'batches': [
    {'id': 'A', 'quantity': 20, 'counts': {}},
    {
      'id': 'B',
      'quantity': 20,
      'counts': {
        'carried': {'cook': 4},
      },
    },
  ],
  'assignments': [
    {
      'revision': 2,
      'operation': 'cook',
      'batch_id': 'A',
      'quantity': 20,
      'status': 'accepted',
    },
    {
      'revision': 2,
      'operation': 'cook',
      'batch_id': 'B',
      'quantity': 16,
      'status': 'accepted',
    },
  ],
};

class _Fixture extends Session {
  _Fixture({this.buyer = false}) {
    ready = true;
    token = 'signed-in';
    me = {
      'role': buyer ? 'buyer' : 'leader',
      'profile': {'name': 'Meera', 'id': 'one'},
    };
  }
  final bool buyer;
  final writes = <Json>[];
  bool readOnly = false;
  String status = 'closed';
  Json localDraft = {};

  @override
  Future<Json> draft(String name) async => localDraft;

  @override
  Future<void> saveDraft(String name, Json data) async {
    localDraft = data;
  }

  @override
  Future<Json> read(String path) async {
    if (!buyer) return _order(status);
    expect(path, '/review/test');
    return {
      'fields': _fields,
      'subject': readOnly ? 'status' : 'change',
      'status': readOnly ? 'read_only' : 'awaiting_approval',
      'title': 'Canteen lunch',
      'order_status': 'in_production',
      'revision': 3,
      'spec_revision': 2,
      'request': 'Deliver a day earlier',
      'affected_quantity': 20,
      'original_value_paise': 400000,
      'revised_value_paise': 430000,
      'additional_paise': 30000,
      'revised_due': '2027-02-28',
      'changed_terms': <String, dynamic>{'payment_terms': 'On pickup'},
      if (writes.isNotEmpty) 'own_decision': writes.single,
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
    expect((method, path), ('POST', '/review/decision'));
    writes.add(body!);
    return {'status': 'recorded'};
  }
}

Future<GoRouter> _show(
  WidgetTester tester,
  _Fixture api, {
  String locale = 'en',
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 760);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) =>
            api.buyer ? const Buyer('test') : const OrderDetail('lunch'),
      ),
      GoRoute(
        path: '/orders/new',
        builder: (_, state) => Text(state.uri.queryParameters['repeat']!),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((ref) => api)],
      child: MaterialApp.router(
        theme: theme(),
        locale: Locale(locale),
        routerConfig: router,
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
  await tester.pumpAndSettle();
  return router;
}

Future<void> _tap(WidgetTester t, String label) async {
  final target = find.text(label).last;
  await t.ensureVisible(target);
  await t.pump();
  await t.tap(target);
}

void main() {
  test(
    'only confirmed quantities from the current revision and lot count toward release',
    () {
      final order = _order('agreed');
      expect(OrderFlow.forOrder(order)!.label, 'flowStart');
      order['assignments'][1]['revision'] = 1;
      expect(OrderFlow.forOrder(order)!.label, 'proposeWork');
      order['assignments'][1]['revision'] = 2;
      order['assignments'][1]['status'] = 'proposed';
      expect(OrderFlow.forOrder(order)!.label, 'flowReviewWork');
      order['assignments'][1]['status'] = 'accepted';
      order['assignments'][1]['batch_id'] = 'A';
      expect(OrderFlow.forOrder(order)!.destination, OrderDestination.plan);
      order['assignments'][1]['batch_id'] = 'B';
      order['plan'] = null;
      expect(OrderFlow.forOrder(order)!.label, 'checkPlan');
    },
  );

  test('open changes and samples override production shortcuts', () {
    final order = _order('in_production')
      ..['progress'] = [
        {'revision': 1, 'delta': 20, 'accepted': 10, 'rejected': 0},
      ];
    expect(OrderFlow.forOrder(order)!.label, 'track');
    order['progress'][0]['revision'] = 2;
    expect(OrderFlow.forOrder(order)!.label, 'flowInspect');
    order['sample_issue'] = 'buyer_rejected_sample';
    expect(OrderFlow.forOrder(order)!.label, 'sampleReview');
    order['changes'] = [
      {'status': 'declined_pending_review'},
    ];
    expect(OrderFlow.forOrder(order)!.destination, OrderDestination.changes);
    expect(OrderFlow.forOrder(_order('cancelled')), isNull);
  });

  test('declined delivery returns to review, not quotation or payment', () {
    final order = _order('paused')
      ..['approvals'] = [
        {'subject': 'delivery', 'version': 1, 'decision': 'approve'},
        {'subject': 'delivery', 'version': 2, 'decision': 'decline'},
      ];
    expect(OrderFlow.forOrder(order)!.stage, OrderStage.delivery);
    order['status'] = 'delivered';
    order['approvals'][1]['decision'] = 'approve';
    expect(OrderFlow.forOrder(order)!.stage, OrderStage.settlement);
    order['corrections'] = [
      {'status': 'pending'},
    ];
    expect(OrderFlow.forOrder(order)!.label, 'resolve');
  });

  testWidgets(
    'completed order offers an editable copy without posting a duplicate',
    (tester) async {
      final api = _Fixture()..simpleMode = true;
      final router = await _show(tester, api);
      expect(find.text('Order complete'), findsOneWidget);
      expect(find.text('More order actions'), findsOneWidget);
      expect(find.text('Cost & feasibility'), findsNothing);
      await _tap(tester, 'Repeat as a new draft');
      await tester.pumpAndSettle();
      expect(router.state.uri.toString(), '/orders/new?repeat=lunch');
      expect(api.writes, isEmpty);
    },
  );

  testWidgets(
    'buyer compares previous and amended terms and confirms the shown revision once',
    (t) async {
      final api = _Fixture(buyer: true);
      await _show(t, api);
      final local = MaterialLocalizations.of(
        t.element(find.byType(Scaffold).first),
      );
      for (final value in [
        local.formatShortDate(DateTime(2027, 3, 1)),
        local.formatShortDate(DateTime(2027, 2, 28)),
        'Pay on delivery',
        'On pickup',
      ]) {
        expect(find.text(value), findsWidgets);
      }
      await _tap(t, 'Approve change');
      await t.pump(const Duration(milliseconds: 400));
      expect(api.writes, isEmpty);
      await _tap(t, 'Cancel');
      await t.pumpAndSettle();
      expect(api.writes, isEmpty);
      await _tap(t, 'Approve change');
      await t.pump(const Duration(milliseconds: 400));
      await _tap(t, 'Confirm');
      await t.pumpAndSettle();
      expect(api.writes.single, {
        'token': 'test',
        'decision': 'approve',
        'revision': 3,
      });
      expect(find.textContaining('Decision recorded'), findsOneWidget);
      expect(find.text('Approve change'), findsNothing);
    },
  );

  testWidgets('read-only status cannot submit an approval', (t) async {
    final api = _Fixture(buyer: true)..readOnly = true;
    await _show(t, api);
    expect(find.text('Decline'), findsNothing);
    expect(find.text('Approve quotation'), findsNothing);
    expect(api.writes, isEmpty);
  });

  testWidgets('reviewing a draft preserves unrelated unsynced work', (t) async {
    final api = _Fixture()
      ..status = 'draft'
      ..localDraft = {'key': 'other', 'source': 'Pending'};
    final router = await _show(t, api);
    await _tap(t, 'Review and correct details');
    await t.pumpAndSettle();
    expect(find.textContaining('You have another draft'), findsOneWidget);
    expect(router.state.uri.path, '/');
    expect(api.localDraft, {'key': 'other', 'source': 'Pending'});
    expect(api.writes, isEmpty);
  });

  testWidgets('a changed account cannot confirm a previous buyer decision', (
    t,
  ) async {
    final api = _Fixture(buyer: true);
    await _show(t, api);
    await _tap(t, 'Decline');
    await t.pump(const Duration(milliseconds: 400));
    api.generation++;
    await _tap(t, 'Confirm');
    await t.pumpAndSettle();
    expect(api.writes, isEmpty);
  });

  for (final locale in Words.languageNames.keys.where((code) => code != 'en')) {
    testWidgets(
      'narrow large text stays usable for $locale review and completion',
      (t) async {
        await _show(t, _Fixture(buyer: true), locale: locale, scale: 2);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
        await _show(t, _Fixture(), locale: locale, scale: 2);
        expect(t.takeException(), isNull);
      },
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/order_detail.dart';
import 'package:koottu/features/work_board.dart';
import 'package:koottu/shared/product_art.dart';

Json _batch(String id) => {
  'id': id,
  'quantity': 100,
  'counts': <String, dynamic>{
    'name': id == 'x' ? 'First delivery' : 'Second delivery',
  },
};
Json _mandhi() => {
  'id': 'mandhi',
  'title': 'Lunch order',
  'revision': 1,
  'version': 5,
  'status': 'proposed',
  'work_plan_editable': true,
  'pay_kind': 'piece',
  'spec': {
    'fields': <String, dynamic>{
      'product': 'Chicken mandhi',
      'quantity': 200,
      'unit': 'portion',
      'due': '2027-03-01',
      'unit_price_paise': 18000,
      'production_steps': ['production', 'selling'],
      'bottleneck': 'production',
      'sample_required': false,
    },
  },
  'assignments': <Json>[
    {
      'operation': 'production',
      'revision': 1,
      'member_id': 'one',
      'batch_id': 'x',
      'quantity': 100,
      'status': 'proposed',
      'due': '2027-02-28',
      'pay_kind': 'piece',
      'rate_paise': 50000,
    },
  ],
  'member_names': {'one': 'Rekha'},
  'batches': <Json>[_batch('x'), _batch('y')],
};

class _Data extends Session {
  _Data() {
    ready = true;
    token = 'test';
    me = {
      'role': 'leader',
      'profile': {'id': 'me'},
    };
  }
  final order = _mandhi();
  @override
  Future<Json> read(String path) async => order;
}

Future<void> _show(
  WidgetTester tester,
  _Data fixture, {
  String lang = 'en',
  double scale = 1,
  String section = 'plan',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 735);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((ref) => fixture)],
      child: MaterialApp(
        theme: theme(),
        locale: Locale(lang),
        supportedLocales: Words.locales,
        localizationsDelegates: const [
          WordsDelegate(),
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: OrderDetail('mandhi', section: section),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('New orders offer a product plan before generic group tasks', (
    t,
  ) async {
    final api = _Data();
    api.order['assignments'] = <Json>[];
    api.order['task_steps'] = ['cut', 'stitch', 'deliver'];
    api.order['task_limit'] = 'stitch';
    await _show(t, api);
    expect(find.text('Suggest tasks'), findsOneWidget);
    expect(find.text('Cutting'), findsNothing);
    expect(find.text('Assign'), findsNothing);
    await t.ensureVisible(find.text('Show group tasks'));
    await t.pumpAndSettle();
    await t.tap(find.text('Show group tasks'));
    await t.pumpAndSettle();
    expect(find.text('Cutting'), findsNWidgets(2));
    expect(find.text('Assign'), findsNWidgets(6));
    expect(find.text('Make product'), findsNothing);
    expect(api.order['spec']['fields']['production_steps'], [
      'production',
      'selling',
    ]);
  });

  test(
    'An offer belongs to one task in one batch and never counts as progress',
    () {
      final o = _mandhi(),
          x = o['batches'][0] as Json,
          y = o['batches'][1] as Json;
      final first = TaskProgress.forTask(o, x, 'production');
      expect(first.approved, 0);
      expect(first.remaining, 0);
      expect(first.complete, isFalse);
      expect(TaskProgress.forTask(o, x, 'selling').remaining, 100);
      expect(TaskProgress.forTask(o, y, 'production').remaining, 100);
      expect(canDivideBatch(o, x), isFalse);
      expect(canDivideBatch(o, y), isTrue);
      x['counts'] = {
        'accepted': {'production': 60},
        'rejected': {'production': 10},
        'reported': {'production': 90},
      };
      final next = TaskProgress.forTask(o, x, 'production');
      expect(next.approved, 60);
      expect(next.pending, 20);
      o['assignments'][0]['status'] = 'declined';
      expect(TaskProgress.forTask(o, x, 'production').remaining, 100);
      expect(canDivideBatch(o, x), isFalse);
    },
  );

  testWidgets(
    'Mandhi separates batches from tasks and shows the real pay basis',
    (t) async {
      final fixture = _Data();
      await _show(t, fixture);
      expect(find.byType(ProductArt), findsOneWidget);
      expect(find.text('Production counts'), findsNothing);
      expect(find.text('Make product'), findsNWidgets(2));
      expect(find.text('Sell'), findsNWidgets(2));
      expect(find.text('Awaiting reply'), findsOneWidget);
      expect(find.textContaining('₹50,000'), findsOneWidget);
      expect(find.text('Assign'), findsNWidgets(3));
      expect(find.text('Sample review'), findsNothing);
      expect(find.text('Split into batches'), findsOneWidget);
      expect(find.text('Suggest tasks'), findsOneWidget);
      expect(find.text('Edit tasks'), findsOneWidget);
      final c = t.element(find.byType(WorkBoard));
      expect(taskLabel(c, 'production'), 'Make product');
      expect(taskLabel(c, 'payment'), 'payment');
      expect(taskLabel(c, 'member'), 'member');
      expect(taskLabel(c, 'Rice washing'), 'Rice washing');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'The overview offers task planning and a quantity-based order total',
    (t) async {
      await _show(t, _Data(), section: 'overview');
      expect(find.text('Plan tasks'), findsOneWidget);
      expect(find.text('Suggest tasks'), findsOneWidget);
      expect(find.textContaining('₹36,000'), findsOneWidget);
      expect(find.textContaining('Specification version'), findsNothing);
    },
  );
  testWidgets('A requested sample is reviewed before work begins', (t) async {
    final api = _Data();
    api.order['spec']['fields']['sample_required'] = true;
    api.order['sample_issue'] = 'sample_not_accepted';
    await _show(t, api);
    expect(find.text('Sample review'), findsOneWidget);
    expect(find.text('Start work'), findsNothing);
  });
  for (final lang in Words.languageNames.keys) {
    testWidgets('Parallel plan on a 320px screen, large type in $lang', (
      t,
    ) async {
      final api = _Data();
      api.order['spec']['fields']['work_phases'] = [
        ['Wash rice', 'Prepare chicken'],
        ['production'],
        ['selling'],
      ];
      api.order['status'] = 'in_production';
      api.order['work_plan_editable'] = false;
      api.order['batches'][0]['counts']['reported'] = {
        'Wash rice': 70,
        'Prepare chicken': 20,
      };
      api.order['batches'][0]['counts']['accepted'] = {
        'Wash rice': 60,
        'Prepare chicken': 20,
      };
      await _show(t, api, lang: lang, scale: 1.8);
      expect(find.text('Wash rice'), findsNWidgets(2));
      expect(
        find.textContaining('Wash rice + Prepare chicken'),
        findsNWidgets(2),
      );
      expect(find.text('Edit tasks'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
}

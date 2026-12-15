import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/payouts.dart';
import 'package:koottu/main.dart' show routes;

class _Accounts extends Session {
  _Accounts(String role) {
    ready = true;
    token = 'test-only';
    me = {
      'role': role,
      'profile': {'id': role == 'member' ? 'one' : 'lead'},
      'group': {'id': 'group', 'name': 'Group A'},
    };
  }

  bool enabled = false;
  final writes = <(String, Json)>[];
  int reads = 0;
  final pending = Completer<void>();
  final batches = <Json>[];
  final payments = <Json>[];

  Json batch() => {
    'id': 'batch',
    'order_id': 'order',
    'version': 1,
    'status': 'draft',
    'sandbox': demo,
    'lines': [
      for (final id in ['one', 'two'])
        {
          'id': 'line-$id',
          'name': 'Worker $id',
          'member_id': id,
          'status': 'draft',
          'amount_paise': id == 'one' ? 1234 : 4567,
        },
    ],
  };

  Json worker(String id, int amount) {
    final balances = {
      'approved_paise': amount,
      'outstanding_paise': amount,
      'payable_paise': amount,
      'reserved_paise': 0,
      'paid_paise': 0,
    };
    return {
      'member_id': id,
      'name': 'Worker $id',
      ...balances,
      'orders': [
        {
          'order_id': 'order',
          'title': 'Canvas bags',
          'version': 12,
          'settled': true,
          ...balances,
        },
      ],
    };
  }

  @override
  Future<Json> read(String path) async => fail('No offline payout snapshots');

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
    if (method == 'GET') {
      expect(path, '/payouts');
      reads++;
      return {
        'sandbox': demo,
        'enabled': enabled,
        'workers': [worker('one', 1234), worker('two', 4567)],
        'payments': payments,
        'batches': batches,
      };
    }
    expect(method, 'POST');
    writes.add((path, body!));
    await pending.future;
    if (path == '/orders/order/payments') {
      payments.add({'id': 'reference', 'order_id': 'order', ...body});
    } else if (path == '/payouts/batches') {
      batches.add(batch());
    } else if (path.startsWith('/payouts/batches/batch/')) {
      final status = switch (path.split('/').last) {
        'approve' => 'approved',
        'submit' => 'queued',
        'cancel' => 'cancelled',
        _ => fail('Unexpected action'),
      };
      final current = batches.single;
      expect(body['expected_version'], current['version']);
      current['version']++;
      current['status'] = status;
      for (final line in current['lines']) {
        if (line['status'] == 'excluded') continue;
        line['status'] = (body['excluded'] ?? []).contains(line['id'])
            ? 'excluded'
            : status;
      }
    } else {
      fail('Unexpected action $path');
    }
    return {};
  }
}

Future<void> _show(WidgetTester tester, _Accounts session, String path) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 720);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = routes(session)..go(path);
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((ref) => session)],
      child: MaterialApp.router(
        routerConfig: router,
        theme: theme(),
        locale: Locale(session.language),
        supportedLocales: Words.locales,
        localizationsDelegates: const [
          WordsDelegate(),
          ...GlobalMaterialLocalizations.delegates,
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(
  WidgetTester tester,
  String label, {
  bool first = false,
  bool twice = false,
}) async {
  final target = first ? find.text(label).first : find.text(label).last;
  await tester.ensureVisible(target);
  await tester.pump();
  final center = tester.getCenter(target);
  await tester.tap(target);
  if (twice) await tester.tapAt(center);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets(
    'Sandbox approval excludes one line, submission stays queued with no invented payment',
    (tester) async {
      final session = _Accounts('leader')
        ..demo = true
        ..enabled = true;
      await _show(tester, session, '/leader/payouts');
      await _tap(tester, 'Payout batches');
      await _tap(tester, 'Prepare a batch');
      await _tap(tester, 'Confirm');
      expect(session.writes.single.$2, {'order_id': 'order'});
      session.pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('Queue in sandbox'), findsNothing);
      expect(find.text(money(5801)), findsOneWidget);
      await _tap(tester, 'Worker two');
      expect(find.text(money(1234)), findsNWidgets(2));
      await _tap(tester, 'Approve and reserve', twice: true);
      expect(session.writes, hasLength(1));
      expect(find.textContaining('Worker one'), findsWidgets);
      await _tap(tester, 'Confirm');
      await tester.pumpAndSettle();
      expect(session.writes.last.$1, '/payouts/batches/batch/approve');
      expect(session.writes.last.$2, {
        'expected_version': 1,
        'reviewed': true,
        'excluded': ['line-two'],
      });
      expect(find.text('Queue in sandbox'), findsOneWidget);
      await _tap(tester, 'Queue in sandbox');
      expect(session.writes, hasLength(2));
      await _tap(tester, 'Confirm');
      await tester.pumpAndSettle();
      expect(session.writes, hasLength(3));
      expect(session.writes.last.$1, '/payouts/batches/batch/submit');
      expect(session.writes.last.$2, {'expected_version': 2, 'reviewed': true});
      expect(find.text('Queued'), findsOneWidget);
      expect(find.textContaining('Excluded'), findsOneWidget);
      expect(find.text('Cancel batch'), findsNothing);
      expect(find.text('Succeeded'), findsNothing);
      expect(session.payments, isEmpty);
    },
  );

  testWidgets('Disabled provider allows drafts and cancellation only', (
    tester,
  ) async {
    final session = _Accounts('leader')..pending.complete();
    await _show(tester, session, '/leader/payouts');
    await _tap(tester, 'Payout batches');
    await _tap(tester, 'Prepare a batch');
    await _tap(tester, 'Confirm');
    await tester.pumpAndSettle();
    expect(find.text('Approve and reserve'), findsNothing);
    expect(find.text('Queue in sandbox'), findsNothing);
    await _tap(tester, 'Cancel batch');
    await tester.enterText(find.byType(TextField), 'Stale evidence');
    await _tap(tester, 'Confirm');
    await tester.pumpAndSettle();
    expect(session.writes.last.$1, '/payouts/batches/batch/cancel');
    expect(session.writes.last.$2, {
      'expected_version': 1,
      'reason': 'Stale evidence',
    });
  });
  testWidgets(
    'Provider disabled allows dated manual entry, no duplicate or premature confirmation',
    (tester) async {
      final session = _Accounts('leader');
      await _show(tester, session, '/leader/more');
      await _tap(tester, 'Worker payouts');
      await _tap(tester, 'Record a manual payment', first: true, twice: true);
      await _tap(tester, 'Payment method');
      await _tap(tester, 'Cash');
      await tester.enterText(find.byType(TextField).at(0), '12.34');
      await tester.enterText(find.byType(TextField).at(1), '2026-04-01');
      await tester.enterText(find.byType(TextField).at(2), 'voucher-313');
      await _tap(tester, 'Continue');
      expect(session.writes, isEmpty);
      final beforeSave = session.reads;
      await _tap(tester, 'Confirm');
      expect(session.writes.single.$1, '/orders/order/payments');
      expect(session.writes.single.$2, {
        'method': 'cash',
        'amount_paise': 1234,
        'paid_on': '2026-04-01',
        'evidence': 'voucher-313',
        'member_id': 'one',
        'direction': 'member_payment',
        'expected_version': 12,
        'reviewed': true,
        'status': 'initiated',
      });
      session.pending.complete();
      await tester.pumpAndSettle();
      expect(session.reads, greaterThan(beforeSave));
      expect(session.writes, hasLength(1));
      expect(find.text('voucher-313'), findsOneWidget);
      final local = MaterialLocalizations.of(
        tester.element(find.byType(Scaffold).first),
      );
      expect(
        find.text(local.formatShortDate(DateTime(2026, 4, 1))),
        findsOneWidget,
      );
      expect(find.text('Confirm reviewed evidence'), findsOneWidget);
    },
  );

  testWidgets('Worker sees only own history and cannot approve or record', (
    tester,
  ) async {
    final session = _Accounts('member');
    session.batches.add(session.batch());
    for (final id in ['one', 'two']) {
      session.payments.add({
        'id': id,
        'order_id': 'order',
        'member_id': id,
        'status': 'reversed',
        'method': 'sandbox',
        'paid_on': '2026-04-01',
        'evidence': 'private-$id',
        'amount_paise': 1234,
      });
    }
    await _show(tester, session, '/member/payouts');
    expect(find.text('private-one'), findsOneWidget);
    expect(find.text('private-two'), findsNothing);
    expect(find.text('Worker two'), findsNothing);
    expect(find.text('Record a manual payment'), findsNothing);
    expect(find.text('Confirm reviewed evidence'), findsNothing);
    await _tap(tester, 'Payout batches');
    expect(find.text('Worker two'), findsNothing);
    expect(find.text('Worker one'), findsOneWidget);
    expect(find.text('Prepare a batch'), findsNothing);
    expect(find.text('Cancel batch'), findsNothing);
    expect(find.text('Approve and reserve'), findsNothing);
    expect(session.writes, isEmpty);
  });

  testWidgets('Buyer cannot open worker payout management', (tester) async {
    final session = _Accounts('buyer');
    await _show(tester, session, '/leader/payouts');
    expect(find.byType(WorkerPayouts), findsNothing);
    expect(session.reads, 0);
  });
}

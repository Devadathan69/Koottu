import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/financial_year.dart';
import 'package:koottu/main.dart' show routes;
import 'package:koottu_io/koottu_io.dart' as io;

const csv = 'ledger_id,worker,amount_paise\r\napproved-1,അനു,5001\r\n';

class _FinanceSession extends Session {
  _FinanceSession(String role) {
    ready = true;
    token = 'test-only';
    me = {
      'role': role,
      'profile': {'id': 'manager'},
      'group': {'id': 'group', 'name': 'Group A'},
    };
  }

  final reads = <String>[];
  final year = indianFinancialYear(DateTime.now());
  bool deny = false;

  @override
  Future<Json> read(String path) async =>
      fail('Reports must bypass offline snapshots');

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
    expect(method, 'GET');
    reads.add(path);
    if (deny) throw const ApiIssue('role_forbidden', 403);
    if (path.endsWith('.csv')) return {'text': csv};
    final selected = int.parse(path.split('/').last);
    const balances = {
      'opening_paise': 20001,
      'earned_paise': 5001,
      'adjustments_paise': -525,
      'paid_paise': 10000,
      'closing_paise': 14477,
    };
    return {
      'year': selected,
      'available_years': [year, year - 1],
      'start': '$selected-04-01',
      'end_exclusive': '${selected + 1}-04-01',
      'totals': balances,
      'workers': [
        {'member_id': 'worker', 'name': 'Worker $selected', ...balances},
      ],
      'buyer_receipts_paise': 4300,
      'sandbox': true,
      'excluded_payments': 2,
      'gaps': [
        if (selected == year)
          {
            'reason': 'missing_date',
            'ledger_id': 'gap-entry',
            'amount_paise': 200,
          },
      ],
    };
  }
}

Future<void> _show(
  WidgetTester tester,
  _FinanceSession session,
  String path, {
  String locale = 'en',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 740);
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
        locale: Locale(locale),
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

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label).last;
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

class _Loopback extends HttpOverrides {}

void main() {
  test('The transport preserves CSV and receipt text byte for byte', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.headers.contentType = ContentType(
        'text',
        request.uri.pathSegments.single,
        charset: 'utf-8',
      );
      request.response.write(csv);
      await request.response.close();
    });
    await HttpOverrides.runWithHttpOverrides(() async {
      for (final type in ['csv', 'plain']) {
        final response = await io.send(
          'GET',
          'http://127.0.0.1:${server.port}/$type',
          {},
        );
        expect(response.$1, 200);
        expect(response.$2['data']['text'], csv);
      }
    }, _Loopback());
  });

  test('Financial year rolls over on 1 April at midnight in Kolkata', () {
    expect(
      indianFinancialYear(DateTime.parse('2026-03-31T18:29:59.999Z')),
      2025,
    );
    expect(indianFinancialYear(DateTime.parse('2026-03-31T18:30:00Z')), 2026);
  });

  testWidgets(
    'Report includes signed amounts, flags gaps and downloads the selected year only',
    (tester) async {
      final session = _FinanceSession('leader');
      final year = session.year;
      final previous = year - 1;
      final saves = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('miguelruivo.flutter.plugins.filepicker'),
        (call) async {
          saves.add(call);
          return null;
        },
      );
      await _show(tester, session, '/leader/more');
      await _tap(tester, 'Financial year report');
      expect(
        find.text('$year-04-01 – ${year + 1}-03-31 · Asia/Kolkata'),
        findsOneWidget,
      );
      expect(find.textContaining('Sandbox'), findsOneWidget);
      expect(find.textContaining('Partial report'), findsOneWidget);
      expect(find.textContaining('gap-entry'), findsOneWidget);
      expect(find.text('Missing date'), findsOneWidget);
      expect(find.text(money(-525)), findsNWidgets(2));
      expect(find.text(money(14477)), findsNWidgets(2));
      expect(find.text(money(4300)), findsOneWidget);
      expect(find.text('Worker $year'), findsOneWidget);
      await _tap(tester, '$year–${year + 1}');
      await _tap(tester, '$previous–$year');
      expect(find.text('Worker $previous'), findsOneWidget);
      expect(find.text('Worker $year'), findsNothing);
      expect(find.textContaining('Partial report'), findsNothing);
      await _tap(tester, 'Download ledger CSV');
      expect(session.reads, [
        '/finance/years/$year',
        '/finance/years/$previous',
        '/finance/years/$previous.csv',
      ]);
      expect(saves.single.method, 'save');
      final args = saves.single.arguments as Map;
      expect(args['fileName'], 'Koottu-sandbox-FY-$previous-$year.csv');
      expect(utf8.decode(args['bytes']), csv);
    },
  );

  testWidgets('Buyer route is denied before the finance API is called', (
    tester,
  ) async {
    final session = _FinanceSession('buyer');
    await _show(tester, session, '/leader/finance');
    expect(find.byType(FinancialYearReport), findsNothing);
    expect(session.reads, isEmpty);
  });

  testWidgets(
    'A revoked leader cannot export or see stale balances on refresh',
    (tester) async {
      final session = _FinanceSession('leader');
      await _show(tester, session, '/leader/finance');
      session.deny = true;
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      expect(
        find.text('Your role cannot access this information.'),
        findsOneWidget,
      );
      expect(find.text('Download ledger CSV'), findsNothing);
      expect(find.textContaining('Worker ${session.year}'), findsNothing);
    },
  );

  for (final language in Words.languageNames.keys.where(
    (code) => code != 'en',
  )) {
    testWidgets('Narrow $language report includes a localized ledger warning', (
      tester,
    ) async {
      final session = _FinanceSession('leader')..language = language;
      await _show(tester, session, '/leader/finance', locale: language);
      expect(find.textContaining('gap-entry'), findsOneWidget);
      expect(find.text('fyPartial'), findsNothing);
      expect(money(-525, language), contains('-'));
      expect(find.text(money(-525, language)), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }
}

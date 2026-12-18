import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/experience.dart';
import 'package:koottu/main.dart' show routes;

class _Words extends WordsDelegate {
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

class _Session extends Session {
  _Session([String? role]) {
    ready = true;
    if (role != null) {
      token = 'test-only';
      me = {
        'role': role,
        'profile': {
          'id': role == 'member' ? 'worker' : 'manager',
          'name': 'Member',
        },
        'group': {'id': 'demo', 'name': 'Koottu group'},
      };
    }
  }
  String? approvedName;
  bool approved = true, revoked = false;
  int version = 1;
  String? reason;
  final links = <Json>[];
  final writes = <(String, Json)>[];
  String expiry = DateTime.now()
      .toUtc()
      .add(const Duration(days: 1))
      .toIso8601String();

  @override
  Future<Json> read(String path) async {
    if (path == '/me/work') return {'items': [], 'changes': []};
    if (path == '/team') {
      return {
        'items': [
          {'id': 'worker', 'name': 'Worker One', 'role': 'member'},
        ],
      };
    }
    if (path == '/orders/next') {
      return {
        'title': 'Next order',
        'status': 'proposed',
        'revision': 1,
        'spec': {
          'fields': {'unit': 'bag'},
        },
        'experience': {
          'skill': 'stitch',
          'workers': [
            {
              'member_id': 'worker',
              'name': 'Worker One',
              'available': null,
              'committed': 13,
              'completed_orders': 1,
            },
          ],
        },
      };
    }
    return super.read(path);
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
    if (method == 'GET') {
      if (path == '/capability-links') return {'items': links};
      expect(
        path,
        role == 'leader'
            ? '/members/worker/experience'
            : '/members/me/experience',
      );
      return {
        'member_id': 'worker',
        'name': 'Worker One',
        'declared_skills': ['cut'],
        'verified_skills': [
          if (approved)
            {
              'skill': 'stitch',
              'completed_orders': 1,
              'completed_assignments': 2,
              'points': 1,
            },
        ],
        'history': [
          {
            'assignment_id': 'task',
            'order_id': 'order',
            'title': 'Private bag order',
            'skill': 'stitch',
            'quantity': 60,
            'completed_at': '2026-12-14T10:30:00Z',
            'inspection_id': 'source-ref',
            'active': approved,
            'version': version,
            'reason': reason,
          },
        ],
        'display_name': approvedName,
        'links': links,
      };
    }
    expect(method, 'POST');
    writes.add((path, body!));
    switch (path) {
      case '/me/capability-consent':
        approvedName = body['display_name'];
        links.clear();
      case '/capability-links':
        links.add({
          'id': 'card',
          'member_id': body['member_id'],
          'expires_at': expiry,
        });
        return {
          'id': 'card',
          'url': 'https://example.org/#/capability/test-token',
          'expires_at': expiry,
        };
      case '/capability-links/card/revoke':
        links.clear();
      case '/assignments/task/experience':
        expect(body['version'], version);
        version++;
        approved = body['active'];
        reason = body['reason'];
      case '/capabilities/view':
        expect(renewSession, isFalse);
        expect(body, {'token': 'test-token'});
        if (revoked) throw const ApiIssue('capability_unavailable', 410);
        return {
          'group_name': 'Koottu group',
          'display_name': approvedName,
          'expires_at': expiry,
          'skills': [
            {'skill': 'stitch', 'completed_orders': 3, 'points': 99},
          ],
          'name': 'Worker One',
          'email': 'internal@example.org',
          'wages': 600,
          'notes': 'Private bag order',
        };
      default:
        fail('Unexpected request $path');
    }
    return {};
  }
}

Future<void> _open(
  WidgetTester tester,
  _Session session,
  String path, {
  String language = 'en',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 700);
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
        locale: Locale(language),
        supportedLocales: Words.locales,
        localizationsDelegates: [
          _Words(),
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
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  for (final path in [
    '/member/profile',
    '/leader/team/worker',
    '/leader/capabilities',
  ]) {
    testWidgets('Buyer cannot open $path', (tester) async {
      final session = _Session('buyer');
      await _open(tester, session, path);
      expect(find.byType(ExperiencePage), findsNothing);
      expect(find.text('Enter a review link'), findsOneWidget);
      expect(session.writes, isEmpty);
    });
  }

  testWidgets(
    'Worker sees private evidence and explicitly opts in and withdraws',
    (tester) async {
      final session = _Session('member');
      await _open(tester, session, '/member/work');
      await _tap(tester, 'Work profile');
      expect(find.text('Cutting'), findsOneWidget);
      expect(find.text('Stitching'), findsNWidgets(2));
      expect(find.text('source-ref'), findsOneWidget);
      expect(find.text('Exclude from experience'), findsNothing);
      expect(find.text('Share individual card'), findsNothing);
      await _tap(tester, 'Allow sharing my card');
      expect(session.writes, isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await tester.enterText(find.byType(TextField), 'Approved initials');
      await _tap(tester, 'Allow');
      await tester.pumpAndSettle();
      expect(find.text('Approved initials'), findsOneWidget);
      await _tap(tester, 'Stop sharing my card');
      await _tap(tester, 'Confirm');
      await tester.pumpAndSettle();
      expect(session.approvedName, isNull);
      expect(session.writes.map((e) => e.$2).toList(), [
        {'display_name': 'Approved initials'},
        {'display_name': null},
      ]);
    },
  );

  testWidgets(
    'Leader requires consent and records a versioned correction with a reason',
    (tester) async {
      final session = _Session('leader');
      await _open(tester, session, '/leader/team');
      await _tap(tester, 'Worker One');
      expect(find.text('Share individual card'), findsNothing);
      expect(find.text('Allow sharing my card'), findsNothing);
      await _tap(tester, 'Exclude from experience');
      await tester.enterText(find.byType(TextField), 'Reopened for inspection');
      await _tap(tester, 'Confirm');
      await tester.pumpAndSettle();
      expect(session.writes.single.$2, {
        'version': 1,
        'active': false,
        'reason': 'Reopened for inspection',
      });
      expect(find.text('Experience points'), findsNothing);
      expect(find.text('Reopened for inspection'), findsOneWidget);
      await _tap(tester, 'Restore experience');
      await tester.enterText(find.byType(TextField), 'Reviewed inspection');
      await _tap(tester, 'Confirm');
      await tester.pumpAndSettle();
      expect(session.writes.last.$2, {
        'version': 2,
        'active': true,
        'reason': 'Reviewed inspection',
      });
      expect(find.text('Experience points'), findsOneWidget);
    },
  );

  for (final aggregate in [true, false]) {
    testWidgets(
      'Leader creates and revokes ${aggregate ? "aggregate" : "opt-in"} link',
      (tester) async {
        final session = _Session('leader')..approvedName = 'Approved initials';
        await _open(tester, session, '/leader/team');
        await _tap(tester, aggregate ? 'Group skills' : 'Worker One');
        await _tap(
          tester,
          aggregate ? 'Share group skills' : 'Share individual card',
        );
        await _tap(tester, 'Create link');
        expect(session.writes.single.$2, {
          'days': 7,
          if (!aggregate) 'member_id': 'worker',
        });
        expect(find.byType(SelectableText), findsOneWidget);
        await _tap(tester, 'Done');
        await tester.pumpAndSettle();
        expect(find.textContaining('test-token'), findsNothing);
        await _tap(tester, 'Revoke link');
        await _tap(tester, 'Confirm');
        await tester.pumpAndSettle();
        expect(session.links, isEmpty);
      },
    );
  }

  testWidgets(
    'Feasibility preserves unknown availability beside commitments and links to history',
    (tester) async {
      final session = _Session('leader');
      await _open(tester, session, '/orders/next/feasibility');
      expect(find.text('Unknown'), findsOneWidget);
      expect(find.text('13'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('Calculate and save quotation'), findsOneWidget);
      await _tap(tester, 'Worker One');
      expect(find.text('source-ref'), findsOneWidget);
      expect(session.writes, isEmpty);
    },
  );

  testWidgets(
    'Public card is anonymous, read-only, and clears after revocation',
    (tester) async {
      final session = _Session();
      await _open(tester, session, '/capability/test-token');
      expect(find.byType(CapabilityCard), findsOneWidget);
      expect(find.text('Koottu group'), findsOneWidget);
      expect(find.text('Stitching'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      for (final text in [
        '99',
        '600',
        'Worker One',
        'Private bag order',
        'internal@example.org',
        'Experience points',
      ]) {
        expect(find.textContaining(text), findsNothing);
      }
      expect(find.byType(FilledButton), findsNothing);
      session.revoked = true;
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.text('Koottu group'), findsNothing);
      expect(find.textContaining('unavailable'), findsOneWidget);
    },
  );

  for (final language in Words.languageNames.keys.where(
    (code) => code != 'en',
  )) {
    testWidgets('$language opt-in card hides display name at expiry', (
      tester,
    ) async {
      final session = _Session()
        ..approvedName = 'Approved initials'
        ..expiry = DateTime.now()
            .toUtc()
            .add(const Duration(seconds: 12))
            .toIso8601String();
      await _open(
        tester,
        session,
        '/capability/test-token',
        language: language,
      );
      expect(find.text('Approved initials'), findsOneWidget);
      expect(find.text('Worker One'), findsNothing);
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();
      expect(find.text('Approved initials'), findsNothing);
    });
  }
}

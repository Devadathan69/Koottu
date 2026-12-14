import 'dart:async';
import 'dart:typed_data';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/notification_route.dart';
import 'package:koottu/core/notifications.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/main.dart' show routes;

const _id = 'eb0d725b-11f9-4acc-94f0-a3fa5b266d6c';
const _order = '9fac3538-160c-48a2-95d0-df74d1462f47';
const _message = RemoteMessage(
  data: {
    'task_id': _id,
    'order_id': 'untrusted-order',
    'url': 'https://untrusted.invalid',
  },
);

class _Inbox extends Session {
  _Inbox() {
    token = 'test';
    me = {
      'profile': {'id': 'member-1'},
      'group': {'id': 'group-1'},
      'role': 'leader',
    };
  }

  final task = <String, dynamic>{
    'id': _id,
    'order_id': _order,
    'kind': 'buyer_message',
    'status': 'open',
    'group_id': 'group-1',
    'assignee_id': 'member-1',
  };
  final requests = <String>[];
  ApiIssue? failure;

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
    requests.add('$method $path');
    if (failure != null) throw failure!;
    return task;
  }

  @override
  Future<Json> read(String path) async => switch (path) {
    '/orders/$_order' => {
      'title': 'Authorized order',
      'status': 'draft',
      'timeline': [],
    },
    '/me/tasks?view=active' => {'items': [], 'active_count': 0},
    _ => throw StateError('Unexpected screen $path'),
  };
}

void main() {
  testWidgets(
    'Cold tap waits for the session and warm tap handles stale tasks',
    (t) async {
      final session = _Inbox();
      final router = routes(session);
      addTearDown(router.dispose);
      final opened = StreamController<RemoteMessage>();
      addTearDown(opened.close);
      final taps = NotificationTaps(
        opened.stream,
        () async => _message,
        (id) => router.go(notificationLocation(id)),
      );
      addTearDown(taps.dispose);
      await t.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWith((_) => session)],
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
      await t.pump();
      expect(router.state.uri.path, '/loading');
      expect(session.requests, isEmpty);
      session.ready = true;
      router.refresh();
      await t.pumpAndSettle();
      expect(router.state.uri.path, '/orders/$_order');
      expect(find.text('Authorized order'), findsOneWidget);
      session.task['status'] = 'done';
      opened.add(_message);
      await t.pumpAndSettle();
      expect(router.state.uri.toString(), '/inbox');
      expect(session.requests, ['GET /me/tasks/$_id', 'GET /me/tasks/$_id']);
    },
  );

  test(
    'An old launch message cannot override a new tap or a disposed router',
    () async {
      for (final warm in [true, false]) {
        final initial = Completer<RemoteMessage?>();
        final opened = StreamController<RemoteMessage>(sync: true);
        final seen = <Object?>[];
        final taps = NotificationTaps(
          opened.stream,
          () => initial.future,
          seen.add,
        );
        if (warm) {
          opened.add(const RemoteMessage(data: {'task_id': _order}));
        } else {
          taps.dispose();
        }
        initial.complete(_message);
        await initial.future;
        if (warm) taps.dispose();
        opened.add(_message);
        await opened.close();
        expect(seen, [if (warm) _order]);
      }
    },
  );

  test(
    'A task ID alone cannot cross account, group or session boundaries',
    () async {
      final session = _Inbox();
      expect(notificationLocation('$_id&next=/settings'), '/inbox');
      expect(await resolveNotification(session, '../orders'), '/inbox');
      expect(session.requests, isEmpty);
      for (final field in ['id', 'group_id', 'assignee_id', 'order_id']) {
        final original = session.task[field];
        session.task[field] = '../other';
        expect(await resolveNotification(session, _id), '/inbox');
        session.task[field] = original;
      }
      session.failure = const ApiIssue('connection_unavailable', 0);
      expect(await resolveNotification(session, _id), '/inbox');
      session.failure = null;
      final result = resolveNotification(session, _id);
      session.generation++;
      expect(await result, '/');
      session.token = null;
      final before = session.requests.length;
      expect(await resolveNotification(session, _id), '/');
      expect(session.requests, hasLength(before));
    },
  );

  test('Task routing respects the current role and kind of work', () {
    String? target(String role, String kind) =>
        taskDestination(role, {'order_id': _order, 'kind': kind});
    expect(target('leader', 'change_requested'), '/orders/$_order/changes');
    expect(target('leader', 'progress_reported'), '/orders/$_order/production');
    expect(target('leader', 'settlement_proposed'), '/orders/$_order/accounts');
    expect(target('leader', 'daily_leader_digest'), isNull);
    expect(target('member', 'assignment_proposed'), '/member/work');
    expect(target('member', 'correction_resolved'), '/member/earnings');
    expect(target('member', 'assistance_consent_requested'), '/consent');
    expect(target('operator', 'change_requested'), isNull);
    expect(target('buyer', 'assignment_proposed'), isNull);
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu_io/koottu_io.dart' as io;

class _Records extends Fake implements io.LocalRecords {
  final stored = <String, String>{};
  void Function()? afterRead;

  @override
  Future<String?> read(String key) async {
    final previous = stored[key];
    afterRead?.call();
    return previous;
  }

  @override
  Future<void> write(String key, String value) async => stored[key] = value;
}

Json _profile(String group) => {
  'profile': {'id': 'worker'},
  'role': group == 'first' ? 'leader' : 'member',
  'group': {'id': group},
  'memberships': [
    {'group_id': 'first'},
    {'group_id': 'second'},
  ],
};

class _Session extends Session {
  _Session() {
    token = 'synthetic';
    selectedGroup = 'first';
    me = _profile('first');
  }

  @override
  final _Records syncStore = _Records();
  FutureOr<Json> Function(String?) respond = (group) =>
      _profile(group ?? 'first');
  final authAttempts = <String>[];
  final invites = <(Json, String)>[];
  final locales = <String>[];
  bool slow = false;
  bool adopted = false;

  @override
  String get base => 'https://test.invalid';

  @override
  Future<Json> fetchIdentity(
    String? group, {
    required bool renewSession,
  }) async => respond(group);

  @override
  Future<void> configuration() async {}

  @override
  Future<Json> auth(
    String method,
    String path,
    Json body, {
    String? bearer,
  }) async {
    generation++;
    authAttempts.add(path);
    return {'access_token': 'old-account'};
  }

  @override
  Future<void> useSession(Json result) async => adopted = true;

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
    if (path == '/me/preferences') {
      expect(method, 'POST');
      locales.add(body!['locale']);
      return body;
    }
    if (path == '/invites/respond') {
      invites.add((body!, key!));
      if (!slow) return {'group_id': 'second'};
    }
    throw const ApiIssue('connection_unavailable', 0);
  }
}

Matcher _issue(String code) =>
    throwsA(isA<ApiIssue>().having((e) => e.code, 'code', code));

void main() {
  test(
    'A language chosen before sign-in survives the default profile and a group switch',
    () async {
      final session = _Session()..token = null;
      session.respond = (group) => {
        ..._profile(group!),
        'profile': {'id': 'worker', 'locale': 'en'},
      };
      await session.setLanguage('ta');
      expect(session.syncStore.stored['language'], 'ta');
      expect(session.locales, isEmpty);
      session.token = 'signed-in';
      await session.identity();
      expect(session.language, 'ta');
      await session.setLanguage('kn');
      await session.selectGroup('second');
      expect(session.language, 'kn');
      await session.setLanguage('te');
      expect(session.locales, ['kn', 'te']);
      expect(session.syncStore.stored['language'], 'te');
      await expectLater(session.setLanguage('zz'), throwsArgumentError);
      expect(session.language, 'te');
      expect(session.locales, ['kn', 'te']);
    },
  );

  test('Use the profile language when no local preference exists', () async {
    final session = _Session();
    for (final code in ['ta', 'kn', 'te', 'unsupported']) {
      session.respond = (group) => {
        ..._profile(group!),
        'profile': {'id': 'worker', 'locale': code},
      };
      await session.identity();
      expect(session.language, code == 'unsupported' ? 'en' : code);
    }
  });

  test(
    'Simple mode saves a device preference without changing the account',
    () async {
      final session = _Session();
      var notifications = 0;
      session.addListener(() => notifications++);
      expect(session.simpleMode, isFalse);
      await session.setSimpleMode(true);
      await session.setSimpleMode(true);
      expect(session.syncStore.stored, {'simpleMode': 'true'});
      expect(session.simpleMode, isTrue);
      expect(notifications, 1);
      await session.setSimpleMode(false);
      expect(session.syncStore.stored, {'simpleMode': 'false'});
      expect(session.selectedGroup, 'first');
      expect(session.role, 'leader');
      expect(session.authAttempts, isEmpty);
    },
  );

  test(
    'Invitation retries use the same receipt after a lost reply or restart',
    () async {
      final token = 'invite_test-'.padRight(43, 'a');
      final first = _Session()..slow = true;
      await expectLater(
        first.respondToInvite(' ${first.base}/join#/invite/$token ', 'accept'),
        _issue('connection_unavailable'),
      );
      expect(first.selectedGroup, 'first');
      final reopened = _Session();
      await reopened.respondToInvite(token, 'accept');
      expect(reopened.invites.single.$2, first.invites.single.$2);
      expect(reopened.invites.single.$1, {
        'token': token,
        'decision': 'accept',
      });
      expect(reopened.selectedGroup, 'second');
      final declined = _Session();
      await declined.respondToInvite(
        '${declined.base}/#/invite/$token',
        'decline',
      );
      expect(declined.selectedGroup, 'first');
      expect(declined.invites.single.$2, isNot(first.invites.single.$2));
      final wrongHost = _Session();
      await expectLater(
        wrongHost.respondToInvite(
          'https://other.invalid/join#/invite/$token',
          'accept',
        ),
        _issue('invite_invalid'),
      );
      expect(wrongHost.invites, isEmpty);
    },
  );

  test('Malformed responses keep server retry semantics', () {
    expect(
      () => apiData(503, {'code': 503}),
      throwsA(isA<ApiIssue>().having((e) => e.status, 'status', 503)),
    );
    expect(
      () => apiData(200, {'data': []}),
      throwsA(isA<ApiIssue>().having((e) => e.status, 'status', 502)),
    );
    expect(apiData(204, {}), isEmpty);
    expect(
      apiData(200, {
        'data': {'ok': true},
      }),
      {'ok': true},
    );
  });

  test('A failed or forbidden group switch keeps the previous scope', () async {
    final session = _Session();
    for (final error in [
      const ApiIssue('connection_unavailable', 0),
      const ApiIssue('group_forbidden', 403),
    ]) {
      session.respond = (_) => throw error;
      await expectLater(session.selectGroup('second'), _issue(error.code));
      expect(session.selectedGroup, 'first');
      expect(session.role, 'leader');
      expect(session.generation, 0);
      expect(session.syncStore.stored, isEmpty);
    }
  });

  test(
    'Group selection applies only the most recent successful choice',
    () async {
      final pending = Completer<Json>();
      final session = _Session()
        ..respond = (group) =>
            group == 'third' ? pending.future : _profile(group!);
      final old = session.selectGroup('third');
      expect(session.selectedGroup, 'first');
      await session.selectGroup('second');
      pending.complete(_profile('third'));
      await expectLater(old, _issue('session_changed'));
      expect(session.selectedGroup, 'second');
      expect(session.role, 'member');
      expect(
        jsonDecode(session.syncStore.stored['identity']!)['group']['id'],
        'second',
      );
      expect(session.generation, 1);
    },
  );

  test('Lost membership cannot reappear if refresh goes offline', () async {
    final session = _Session()
      ..respond = (group) => throw group == null
          ? const ApiIssue('connection_unavailable', 0)
          : const ApiIssue('group_forbidden', 403);
    await expectLater(session.identity(), _issue('connection_unavailable'));
    expect(session.selectedGroup, isNull);
    expect(session.me!['group'], isNull);
    expect(session.role, 'buyer');
    final cached = jsonDecode(session.syncStore.stored['identity']!);
    expect(cached['group'], isNull);
    expect(cached['memberships'].single['group_id'], 'second');
  });

  test('A default group becomes pinned on first identity refresh', () async {
    final session = _Session()
      ..selectedGroup = null
      ..me = null;
    await session.identity();
    expect(session.selectedGroup, 'first');
    session.respond = (_) => _profile('second');
    await expectLater(session.identity(), _issue('session_changed'));
    expect(session.selectedGroup, 'first');
  });

  test(
    'Each offline result keeps its own timestamp after other reads',
    () async {
      final session = _Session();
      for (final path in ['team', 'orders']) {
        session.syncStore.stored['cache:worker:first:/$path'] = jsonEncode({
          'at': path == 'team' ? '2026-12-09T08:23' : '2026-12-10T16:00',
          'data': {'count': 2},
        });
      }
      final team = await session.read('/team');
      final orders = await session.read('/orders');
      expect(session.cachedAt(team), '2026-12-09T08:23');
      expect(session.cachedAt(orders), '2026-12-10T16:00');
      expect(session.cachedAt({'count': 2}), isNull);
      expect(team, {'count': 2});
    },
  );

  test(
    'In-flight drafts and offline reads cannot cross an account switch',
    () async {
      final session = _Session();
      await session.saveDraft('order', {'title': 'private draft'});
      session.syncStore.stored['cache:worker:first:/team'] = jsonEncode({
        'at': 'yesterday',
        'data': {'title': 'private cached data'},
      });
      session.syncStore.afterRead = () => session.generation++;
      await expectLater(session.draft('order'), _issue('session_changed'));
      await expectLater(session.read('/team'), _issue('session_changed'));
      expect(session.offlineAt, isNull);
    },
  );

  test(
    'A stale email OTP, password or recovery cannot replace a new login',
    () async {
      const address = 'test@example.invalid';
      final session = _Session();
      await expectLater(
        session.verifyCode(address, '000001'),
        _issue('session_changed'),
      );
      await expectLater(
        session.login(address, 'password'),
        _issue('session_changed'),
      );
      await expectLater(
        session.verifyCode(address, '000001', newPassword: 'replacement'),
        _issue('session_changed'),
      );
      expect(session.adopted, isFalse);
      expect(session.authAttempts, [
        'verify',
        'token?grant_type=password',
        'verify',
      ]);
    },
  );
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/session.dart';

const number = '+919000010015';
const original = {'id': 'leader', 'email_confirmed_at': '2026-12-14T10:30:00Z'};
const linked = {
  ...original,
  'phone': '919000010015',
  'phone_confirmed_at': '2026-12-14T10:34:00Z',
};

String _jwt(String uid) {
  final payload = base64Url.encode(utf8.encode(jsonEncode({'sub': uid})));
  return 'test.$payload.untrusted';
}

class _Session extends Session {
  _Session() {
    phoneEnabled = true;
  }

  final calls = <(String, String, Json, String?)>[];
  final answers = <Json>[];
  Json? adopted;
  void Function()? interrupt;

  void existingUser() {
    token = _jwt('leader');
    me = {
      'profile': {'id': 'leader'},
      'phone_linked': false,
    };
  }

  @override
  Future<void> configuration() async {}

  @override
  Future<Json> auth(
    String method,
    String path,
    Json body, {
    String? bearer,
  }) async {
    calls.add((method, path, body, bearer));
    interrupt?.call();
    return answers.removeAt(0);
  }

  @override
  Future<void> useSession(Json result) async => adopted = result;
}

Matcher _issue(String code) =>
    throwsA(isA<ApiIssue>().having((e) => e.code, 'code', code));

void main() {
  test('Disabled and demo modes never attempt SMS requests', () async {
    for (final s in [
      _Session()..phoneEnabled = false,
      _Session()..demo = true,
    ]) {
      await expectLater(s.sendCode(number), _issue('phone_unavailable'));
      await expectLater(
        s.verifyCode(number, '012345'),
        _issue('phone_unavailable'),
      );
      await expectLater(s.linkMobile(number), _issue('phone_unavailable'));
      expect(s.calls, isEmpty);
    }
  });

  test(
    'SMS requires the requested confirmed number and matching subject',
    () async {
      for (final profile in [
        original,
        {...linked, 'id': 'another-user'},
        {...linked, 'phone': '919000010016'},
        {...linked, 'phone_confirmed_at': null},
      ]) {
        final s = _Session();
        s.answers.add({'user': profile, 'access_token': _jwt('leader')});
        await expectLater(
          s.verifyCode(number, '012345'),
          _issue('sms_invalid_or_expired'),
        );
        expect(s.adopted, isNull);
      }
    },
  );

  test(
    'A stale result after an account switch cannot establish a session',
    () async {
      final s = _Session();
      s.answers.add({'user': linked, 'access_token': _jwt('leader')});
      s.interrupt = () => s.generation++;
      await expectLater(
        s.verifyCode(number, '012345'),
        _issue('session_changed'),
      );
      expect(s.adopted, isNull);
    },
  );

  test('Link requests require the current confirmed email identity', () async {
    for (final user in [
      {'id': 'leader'},
      {...original, 'id': 'different'},
    ]) {
      final s = _Session()..existingUser();
      s.answers.add(user);
      await expectLater(s.linkMobile(number), _issue('phone_reauthenticate'));
      expect(s.calls.single.$1, 'GET');
      expect(s.adopted, isNull);
    }
  });

  test('An existing phone cannot be silently replaced', () async {
    final s = _Session()..existingUser();
    s.answers.add({...linked, 'phone': '919000010016'});
    await expectLater(s.linkMobile(number), _issue('phone_already_registered'));
    expect(s.calls.single.$1, 'GET');
  });

  test(
    'Link never adopts a different user or trusts an unconfirmed reread',
    () async {
      for (final result in [
        linked,
        {...linked, 'id': 'other'},
      ]) {
        final s = _Session()..existingUser();
        s.answers.addAll([
          original,
          {'user': result, 'access_token': _jwt('other')},
          original,
        ]);
        await expectLater(
          s.linkMobile(number, code: '012345'),
          _issue('phone_link_failed'),
        );
        expect(s.adopted, isNull);
        expect(s.token, _jwt('leader'));
        expect(s.me!['phone_linked'], isFalse);
        expect(s.calls.every((call) => call.$4 == s.token), isTrue);
        expect(s.calls[1].$3, {
          'type': 'phone_change',
          'phone': number,
          'token': '012345',
        });
        expect(s.calls.length, result['id'] == 'leader' ? 3 : 2);
      }
    },
  );
}

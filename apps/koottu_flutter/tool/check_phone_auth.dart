// Offline contract checks. Run with dart tool/check_phone_auth.dart.
import 'dart:io';
import 'package:koottu/core/api_issue.dart';
import 'package:koottu/core/phone.dart';

void main() {
  var checks = 0;
  void check(bool condition) {
    checks++;
    if (!condition) throw StateError('Phone check $checks failed');
  }

  void rejects(String Function(String) parse, String input, String code) {
    try {
      parse(input);
      throw StateError('Invalid input accepted');
    } on ApiIssue catch (issue) {
      check(issue.code == code);
    }
  }

  const phone = '+919000010015';
  for (final value in [
    phone,
    ' 90000 10015 ',
    '91-90000-10015',
    '09000010015',
    '(+91) 9000010015',
  ]) {
    check(normalizeMobile(value) == phone);
  }
  for (final value in [
    '',
    '+1 9000010015',
    '1234567890',
    '900001001',
    '90000100150',
    '+91+919000010015',
    '9000010015@example.invalid',
    '9000O10015',
  ]) {
    rejects(normalizeMobile, value, 'invalid_mobile');
  }
  check(smsCode(' 001234 ') == '001234');
  for (final value in ['', '12345', '1234567', '00 1234', 'OO1234']) {
    rejects(smsCode, value, 'invalid_sms_code');
  }
  final user = {
    'id': 'worker',
    'phone': phone.substring(1),
    'phone_confirmed_at': '2026-12-14T10:30:00Z',
  };
  check(confirmedMobile(user, 'worker', phone));
  check(confirmedMobile({...user, 'phone': phone}, 'worker', phone));
  check(!confirmedMobile(user, 'leader', phone));
  check(!confirmedMobile(user, 'worker', '+919000010016'));
  for (final time in [null, '', 'not-a-date']) {
    check(
      !confirmedMobile({...user, 'phone_confirmed_at': time}, 'worker', phone),
    );
  }
  check(!confirmedMobile(null, 'worker', phone));
  check(
    smsIssue(const ApiIssue('otp_expired', 403)).code ==
        'sms_invalid_or_expired',
  );
  check(
    smsIssue(const ApiIssue('phone_exists', 422)).code ==
        'phone_already_registered',
  );
  check(smsIssue(const ApiIssue('error', 429)).code == 'sms_rate_limit');
  check(
    smsIssue(const ApiIssue('phone_provider_disabled', 400)).code ==
        'phone_unavailable',
  );
  check(smsIssue(const ApiIssue(phone, 502)).code == 'sms_unavailable');
  check(smsIssue(Exception(phone)).code == 'sms_unavailable');
  stdout.writeln('$checks mobile sign-in checks passed');
}

import 'api_issue.dart';
import 'digits.dart';

/// The pilot SMS route serves Indian mobile numbers. Keep the E.164 value stable
/// across sign-in, OTP verification and the contact attached to an invitation.
String normalizeMobile(String raw) {
  final value = normalizeDigits(raw.trim()).replaceAll(RegExp(r'[\s()-]'), '');
  final match = RegExp(r'^(?:\+?91|0)?([6-9][0-9]{9})$').firstMatch(value);
  if (match == null) throw const ApiIssue('invalid_mobile', 422);
  return '+91${match.group(1)!}';
}

/// Supabase may omit the leading + on its user record. A pending phone or
/// an email confirmation is never evidence that the mobile was verified.
bool confirmedMobile(dynamic user, String uid, String phone) =>
    user is Map<String, dynamic> &&
    uid.isNotEmpty &&
    user['id'] == uid &&
    user['phone_confirmed_at'] is String &&
    DateTime.tryParse(user['phone_confirmed_at']) != null &&
    (user['phone'] == phone || user['phone'] == phone.substring(1));

String smsCode(String raw) {
  final value = normalizeDigits(raw.trim());
  if (!RegExp(r'^[0-9]{6}$').hasMatch(value)) {
    throw const ApiIssue('invalid_sms_code', 422);
  }
  return value;
}

/// Keep provider responses, phone numbers and tokens out of UI errors.
ApiIssue smsIssue(Object error) {
  if (error is! ApiIssue) return const ApiIssue('sms_unavailable', 503);
  if (error.status == 429 ||
      const {
        'over_sms_send_rate_limit',
        'over_request_rate_limit',
      }.contains(error.code)) {
    return const ApiIssue('sms_rate_limit', 429);
  }
  return switch (error.code) {
    'otp_expired' ||
    'invalid_otp' ||
    'otp_invalid' => const ApiIssue('sms_invalid_or_expired', 422),
    'phone_exists' ||
    'identity_already_exists' ||
    'user_already_exists' => const ApiIssue('phone_already_registered', 409),
    'phone_provider_disabled' ||
    'otp_disabled' => const ApiIssue('phone_unavailable', 503),
    'invalid_mobile' ||
    'invalid_sms_code' ||
    'session_changed' ||
    'phone_already_registered' ||
    'phone_unavailable' ||
    'phone_link_failed' ||
    'phone_reauthenticate' ||
    'sms_rate_limit' ||
    'sms_invalid_or_expired' => error,
    _ => const ApiIssue('sms_unavailable', 503),
  };
}

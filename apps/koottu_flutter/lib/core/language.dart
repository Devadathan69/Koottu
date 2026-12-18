import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

class Words {
  final Map<String, dynamic> values;
  // An interrupted upgrade from the legacy web cache can leave a previous
  // dictionary beside this program. Keep the entry flows usable even when
  // the English asset itself is stale. Actual translations always win.
  static const _entry = {
    'loadingKoottu': 'Loading Koottu',
    'welcome': 'Welcome to Koottu',
    'welcomeTo': 'Welcome to',
    'tagline': 'Manage orders, work and payments together.',
    'rolePrompt': 'Continue as',
    'groupLeader': 'Group leader',
    'shgMember': 'SHG member',
    'buyer': 'Buyer',
    'cafe': 'JanAI Café',
    'leaderHint': 'Manage orders and your team',
    'memberHint': 'Update work and check earnings',
    'buyerHint': 'Review orders and changes',
    'assistedHint': 'Get help from an operator',
    'language': 'Language',
    'back': 'Back or menu',
    'signIn': 'Sign in',
    'email': 'Email address',
    'password': 'Password',
    'mobileNumber': 'Mobile number',
    'mobileDigits': '10-digit number',
    'smsSignInHelp': 'We’ll text you a one-time code.',
    'emailSignInHelp': 'We’ll send a one-time code to your email.',
    'signInOr': 'or',
    'useEmailInstead': 'Use email instead',
    'useMobileNumber': 'Use mobile number',
    'sendSmsCode': 'Send SMS code',
    'smsSentTo': 'Enter the SMS code sent to',
    'editNumber': 'Edit number',
    'resendCode': 'Resend code',
    'resendSeconds': 'Resend in {seconds}s',
    'verificationCode': 'One-time code',
    'verifyCode': 'Verify code',
    'sendCode': 'Send code',
    'linkPhoneHint':
        'Already use email? Sign in with it first, then link your number in Settings to keep your groups.',
    'emailCode': 'Sign in with a code',
    'passwordLogin': 'Use a password',
    'invalid_mobile': 'Enter a valid 10-digit Indian mobile number.',
    'invalid_sms_code': 'Enter the 6-digit SMS code.',
    'signinEmailInvalid': 'Enter a valid email address.',
    'sms_unavailable': 'SMS is unavailable. Try again later or use email.',
    'sms_rate_limit':
        'Too many SMS requests. Wait before trying again or use email.',
    'sms_invalid_or_expired':
        'This code is incorrect or expired. Check the latest SMS or request another code.',
    'invite': 'Invite a member',
    'inviteMethod': 'Send invitation by',
    'inviteViaWhatsApp': 'WhatsApp',
    'inviteViaEmail': 'Email',
    'invitePhoneHint': 'Enter phone number',
    'inviteEmailHint': 'Enter email address',
    'inviteWhatsAppEmail': 'Use their email for sign-in',
    'inviteWhatsAppPhone': 'Use their phone for sign-in',
    'inviteWhatsAppNote': 'You choose when to send the link in WhatsApp.',
    'copyLink': 'Copy link',
    'linkCopied': 'Link copied',
    'teamMembers': 'Team members',
    'createInvitation': 'Create invitation',
    'whatsAppInvitation':
        'You’re invited to join {group} on Koottu. Open the link and sign in with the contact this invitation was created for.',
    'openWhatsApp': 'Open WhatsApp composer',
    'done': 'Done',
    'role': 'Group role',
    'leader': 'Group leader',
    'member': 'Member',
    'operator': 'Assisted operator',
    'cancel': 'Cancel',
    'confirm': 'Confirm',
    'inviteMatchEmail':
        'This invitation was sent by email. Sign in with the invited email address to join directly.',
    'inviteMatchPhone':
        'This invitation is for a phone number. Sign in with that number to join directly.',
    'invitePrivacy':
        'Use the verified contact the leader invited. Accepting gives you the role assigned for this group.',
    'inviteRequestJoin': 'Request to join',
    'inviteRequestConsent':
        'Share your name and verified contact {contact} with group leaders so they can review your request?',
    'inviteRequestPending':
        'Your request is waiting for a group leader to review.',
    'inviteRequestDeclined': 'A group leader declined your request.',
    'inviteRequestApproved':
        'Your request was approved. Continue to open the group.',
    'inviteCheckStatus': 'Check status',
  };
  Words(Map<String, dynamic> labels)
    : values = {
        ..._entry,
        for (final item in labels.entries)
          if (item.value is String && (item.value as String).trim().isNotEmpty)
            item.key: item.value,
      };
  // Keep the picker and Flutter's locale resolution in sync. Each name is
  // always shown in its own script so users can switch back independently.
  static const languageNames = {
    'en': 'English',
    'ml': 'മലയാളം',
    'hi': 'हिन्दी',
    'ta': 'தமிழ்',
    'kn': 'ಕನ್ನಡ',
    'te': 'తెలుగు',
  };
  static final locales = List<Locale>.unmodifiable(
    languageNames.keys.map(Locale.new),
  );
  static String of(BuildContext context, String key) =>
      Localizations.of<Words>(context, Words)?.values[key]?.toString() ?? key;
}

class WordsDelegate extends LocalizationsDelegate<Words> {
  const WordsDelegate();
  @override
  bool isSupported(Locale locale) =>
      Words.languageNames.containsKey(locale.languageCode);
  Future<Map<String, dynamic>> _dictionary(String code) async {
    // Keep all dictionaries on the same loading path. loadString
    // switches to an isolate once a translated bundle crosses 50 KiB.
    try {
      final bytes = await rootBundle.load('lib/l10n/app_$code.arb');
      final text = utf8.decode(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
      final labels = jsonDecode(text);
      if (labels is Map<String, dynamic>) return labels;
    } on FlutterError {
      // An unavailable asset can still be recovered from the English bundle.
    } on FormatException {
      // A partially cached file is not a translation dictionary.
    }
    return const {};
  }

  @override
  Future<Words> load(Locale locale) async {
    final code = locale.languageCode;
    final labels = await _dictionary(code);
    if (code != 'en' && !Words._entry.keys.every(labels.containsKey)) {
      return Words({...await _dictionary('en'), ...labels});
    }
    return Words(labels);
  }

  @override
  bool shouldReload(WordsDelegate old) => false;
}

String tr(BuildContext c, String k) => Words.of(c, k);

/// Group and order task names are user data. They can also be dictionary
/// keys such as "production", "team" or "piece". Map legacy operations
/// explicitly and keep the original identifiers for requests and counts.
String taskLabel(BuildContext c, String operation) => switch (operation) {
  'production' || 'produce' => tr(c, 'opMakeProduct'),
  'selling' || 'sell' => tr(c, 'opSellProduct'),
  'prepare' || 'cut' || 'stitch' || 'pack' || 'deliver' => tr(c, operation),
  _ => operation,
};

/// Unit codes share names with operations and pay policies. Only translate
/// known units here so a group's own labels stay intact.
String orderUnit(BuildContext c, String unit, {bool plural = false}) {
  final key = switch (unit) {
    'bag' => plural ? 'bags' : 'bag',
    'piece' => plural ? 'intakePiece' : 'pieceUnit',
    'portion' => plural ? 'intakePortion' : 'unitPortion',
    'box' => plural ? 'intakeBox' : 'unitBox',
    'pack' => plural ? 'intakePack' : 'unitPack',
    'kg' => 'intakeKg',
    'set' => plural ? 'intakeSet' : 'unitSet',
    _ => null,
  };
  if (key == null) return unit;
  final value = tr(c, key);
  return Localizations.localeOf(c).languageCode == 'en'
      ? value.toLowerCase()
      : value;
}

String orderQuantity(BuildContext c, int? count, String? unit) {
  if (count == null) return '—';
  if (unit == null || unit.isEmpty) return '$count';
  return '$count ${orderUnit(c, unit, plural: count != 1)}';
}

String money(dynamic paise, [String code = 'en']) => paise == null
    ? '—'
    : NumberFormat.currency(
        locale: '${code}_IN',
        symbol: '₹',
        decimalDigits: (paise as num) % 100 == 0 ? 0 : 2,
      ).format(paise / 100);

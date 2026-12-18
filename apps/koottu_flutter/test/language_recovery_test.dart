import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('app bar and sign-in buttons use bundled scripts without web fonts', () {
    final colors = theme();
    for (final style in [
      colors.appBarTheme.titleTextStyle,
      colors.filledButtonTheme.style!.textStyle!.resolve({}),
      colors.outlinedButtonTheme.style!.textStyle!.resolve({}),
    ]) {
      expect(
        style!.fontFamilyFallback,
        containsAll([
          'Noto Sans Malayalam',
          'Noto Sans Devanagari',
          'Noto Sans Tamil',
          'Noto Sans Kannada',
          'Noto Sans Telugu',
        ]),
      );
    }
  });

  test('older dictionaries retain sign-in and member invitations', () {
    final labels = Words({
      'signIn': 'പ്രവേശിക്കുക',
      'mobileNumber': null,
      'mobileDigits': '  ',
    }).values;
    expect(labels['signIn'], 'പ്രവേശിക്കുക');
    expect(labels['mobileNumber'], 'Mobile number');
    expect(labels['mobileDigits'], '10-digit number');
    expect(labels['sendSmsCode'], 'Send SMS code');
    expect(labels['useEmailInstead'], 'Use email instead');
    expect(labels['invitePhoneHint'], 'Enter phone number');
    expect(labels['inviteViaWhatsApp'], 'WhatsApp');
    expect(labels['linkPhoneHint'], contains('email'));
    expect(labels['inviteRequestConsent'], contains('{contact}'));
    expect(labels['resendSeconds'], contains('{seconds}'));
  });

  test('recovery labels stay in sync with the English dictionary', () async {
    final bytes = await rootBundle.load('lib/l10n/app_en.arb');
    final strings =
        jsonDecode(
              utf8.decode(
                bytes.buffer.asUint8List(
                  bytes.offsetInBytes,
                  bytes.lengthInBytes,
                ),
              ),
            )
            as Map<String, dynamic>;
    for (final entry in Words({}).values.entries) {
      expect(entry.value, strings[entry.key], reason: entry.key);
    }
  });
}

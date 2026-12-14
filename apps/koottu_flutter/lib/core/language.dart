import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

class Words {
  final Map<String, dynamic> values;
  Words(this.values);
  static const locales = [Locale('en'), Locale('ml'), Locale('hi')];
  static String of(BuildContext context, String key) =>
      Localizations.of<Words>(context, Words)?.values[key]?.toString() ?? key;
}

class WordsDelegate extends LocalizationsDelegate<Words> {
  const WordsDelegate();
  @override
  bool isSupported(Locale locale) =>
      Words.locales.contains(Locale(locale.languageCode));
  @override
  Future<Words> load(Locale locale) async {
    // Keep all three small dictionaries on the same loading path. loadString
    // switches to an isolate once a translated bundle crosses 50 KiB.
    final bytes = await rootBundle.load(
      'lib/l10n/app_${locale.languageCode}.arb',
    );
    final text = utf8.decode(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
    return Words(jsonDecode(text) as Map<String, dynamic>);
  }

  @override
  bool shouldReload(WordsDelegate old) => false;
}

String tr(BuildContext c, String k) => Words.of(c, k);
String money(dynamic paise, [String code = 'en']) => paise == null
    ? '—'
    : NumberFormat.currency(
        locale: '${code}_IN',
        symbol: '₹',
        decimalDigits: (paise as num) % 100 == 0 ? 0 : 2,
      ).format(paise / 100);

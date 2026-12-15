import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/api_issue.dart';
import '../core/phone.dart';
import '../core/theme.dart';
import 'forms.dart' show normalizeDigits;

/// Normalize local digits without moving the caret. Only collapse a pasted
/// country code when the entire number is valid. Never truncate a bad entry.
class IndianMobileFormatter extends TextInputFormatter {
  const IndianMobileFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue value,
  ) {
    if (!value.composing.isCollapsed) return value;
    final digits = normalizeDigits(value.text);
    final normalized = digits == value.text
        ? value
        : value.copyWith(text: digits);
    if (digits.length <= 10) return normalized;
    try {
      final local = normalizeMobile(digits).substring(3);
      return TextEditingValue(
        text: local,
        selection: TextSelection.collapsed(offset: local.length),
      );
    } on ApiIssue {
      return normalized;
    }
  }
}

class MobilePrefix extends StatelessWidget {
  const MobilePrefix({super.key});

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.symmetric(horizontal: 12),
    child: Center(
      widthFactor: 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(right: BorderSide(color: KoottuColors.line)),
        ),
        child: Padding(
          padding: EdgeInsets.only(right: 12),
          child: Text(
            '+91',
            style: TextStyle(
              color: KoottuColors.word,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    ),
  );
}

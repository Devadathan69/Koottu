/// Convert decimal digits used by Koottu's supported Indian scripts. Preserve
/// separators, signs and all other characters for the field's own validator.
String normalizeDigits(String input) => String.fromCharCodes(
  input.runes.map((code) {
    if (code < 0x0966) return code;
    for (final zero in const [0x0966, 0x0be6, 0x0c66, 0x0ce6, 0x0d66]) {
      final digit = code - zero;
      if (digit >= 0 && digit <= 9) return 0x30 + digit;
    }
    return code;
  }),
);

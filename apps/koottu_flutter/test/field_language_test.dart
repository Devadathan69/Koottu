import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/member.dart';
import 'package:koottu/features/voice.dart';

class _WorkerSession extends Session {
  _WorkerSession(String code) {
    language = code;
    me = {'role': 'member'};
  }

  @override
  Future<Json> read(String path) async {
    expect(path, '/members/me/accounts');
    return {
      'approved_paise': 132000,
      'paid_paise': 100000,
      'outstanding_paise': 32000,
      'payments': [
        {'amount_paise': 32000, 'status': 'initiated', 'method': 'upi'},
      ],
      'corrections': [],
      'lines': [],
    };
  }
}

void main() {
  test(
    'Progress accepts local numerals and leaves ambiguous speech for review',
    () {
      expect(progressCount('൨൫ പാക്കുകൾ പൂർത്തിയാക്കി'), '25');
      expect(progressCount('२५ पैक पूरे किए'), '25');
      expect(progressCount('20 finished and 5 left'), isNull);
      expect(progressCount('10.5 kg'), isNull);
      expect(progressCount('-൫'), isNull);
    },
  );

  for (final (code, one, many) in [
    ('ml', '1 പാക്ക്', '60 പാക്കുകൾ'),
    ('hi', '1 पैक', '60 पैक'),
    ('en', '1 pack', '60 packs'),
    ('ta', '1 பொட்டலம்', '60 பொட்டலங்கள்'),
    ('kn', '1 ಪ್ಯಾಕ್', '60 ಪ್ಯಾಕ್‌ಗಳು'),
    ('te', '1 ప్యాకెట్', '60 ప్యాకెట్లు'),
  ]) {
    testWidgets(
      'Earnings and payment review fit narrow screens at 200% in $code',
      (t) async {
        t.view.physicalSize = const Size(320, 700);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              sessionProvider.overrideWith((_) => _WorkerSession(code)),
            ],
            child: MaterialApp(
              theme: theme(),
              locale: Locale(code),
              supportedLocales: Words.locales,
              localizationsDelegates: const [
                WordsDelegate(),
                ...GlobalMaterialLocalizations.delegates,
              ],
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(2)),
                child: child!,
              ),
              home: const Member('earnings'),
            ),
          ),
        );
        await t.pumpAndSettle();
        final c = t.element(find.byType(Member));
        expect(orderQuantity(c, 1, 'pack'), one);
        expect(orderQuantity(c, 60, 'pack'), many);
        expect(orderQuantity(c, 30, 'tray'), '30 tray');
        expect(orderQuantity(c, null, 'pack'), '—');
        final readback = t.widget<ReadAloud>(find.byType(ReadAloud));
        expect(
          readback.text,
          contains('${tr(c, 'outstanding')} ${money(32000, code)}'),
        );
        final review = find.text(tr(c, 'reviewEvidence'));
        await t.ensureVisible(review);
        await t.pumpAndSettle();
        expect(review.hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/digits.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/guided_questions.dart';
import 'package:koottu/features/intake.dart';
import 'package:koottu/features/voice.dart';

import 'guided_intake_test.dart' show IntakeSession;
import 'order_starter_test.dart' show tap;

void main() {
  for (final example in const [
    (
      language: 'ta',
      business: 'உணவகம்',
      tailoring: 'தையல்',
      message: '௨௦ தட்டுகள் பிரியாணி',
      item: 'பிரியாணி',
      count: '௨௦',
      date: '௩௧/௧௨/௨௦௨௭',
      unit: 'துணிப்பைகள்',
      uncertain: 'பொட்டலம் அல்லது பெட்டி',
      price: '௧௨.௫௦ ரூபாய்',
      pricePrefix: 'ரூ. ௧௨.௫௦',
      basis: 'ஒன்றுக்கு',
      noAdvance: 'முன்பணம் இல்லை',
      answer: 'வேண்டாம்',
    ),
    (
      language: 'kn',
      business: 'ಆಹಾರ ಸೇವೆ',
      tailoring: 'ಹೊಲಿಗೆ',
      message: '೨೦ ಪ್ಲೇಟ್ ಬಿರಿಯಾನಿ',
      item: 'ಬಿರಿಯಾನಿ',
      count: '೨೦',
      date: '೩೧/೧೨/೨೦೨೭',
      unit: 'ಬಟ್ಟೆ ಚೀಲಗಳು',
      uncertain: 'ಪ್ಯಾಕೆಟ್ ಅಥವಾ ಡಬ್ಬಿ',
      price: '೧೨.೫೦ ರೂಪಾಯಿ',
      pricePrefix: 'ರೂ. ೧೨.೫೦',
      basis: 'ಒಂದಕ್ಕೆ',
      noAdvance: 'ಮುಂಗಡ ಇಲ್ಲ',
      answer: 'ಬೇಡ',
    ),
    (
      language: 'te',
      business: 'భోజన సేవలు',
      tailoring: 'కుట్టు పని',
      message: '౨౦ ప్లేట్లు బిర్యానీ',
      item: 'బిర్యానీ',
      count: '౨౦',
      date: '౩౧/౧౨/౨౦౨౭',
      unit: 'గుడ్డ సంచులు',
      uncertain: 'ప్యాకెట్ లేదా పెట్టె',
      price: '౧౨.౫౦ రూపాయలు',
      pricePrefix: 'రూ. ౧౨.౫౦',
      basis: 'ఒక్కొక్కటి',
      noAdvance: 'అడ్వాన్స్ లేదు',
      answer: 'వద్దు',
    ),
  ]) {
    final code = example.language;
    test(
      'local answers in $code retain exact amounts and detect uncertainty',
      () {
        Object? parse(AnswerField field, String input) =>
            questionByField[field]!.direct(
              input,
              mayBeCompound: compoundReply.hasMatch(normalizeDigits(input)),
            );
        expect(businessDefault(example.business), Business.food);
        expect(businessDefault(example.tailoring), Business.bags);
        expect(parse(AnswerField.product, example.message), isNull);
        expect(parse(AnswerField.product, example.item), example.item);
        expect(parse(AnswerField.quantity, example.count), 20);
        expect(parse(AnswerField.date, example.date), '2027-12-31');
        expect(parse(AnswerField.unit, example.unit), 'piece');
        expect(parse(AnswerField.unit, example.uncertain), isNull);
        expect(parse(AnswerField.price, example.price), 1250);
        expect(parse(AnswerField.price, example.pricePrefix), 1250);
        expect(parse(AnswerField.price, '-${example.price}'), isNull);
        expect(parse(AnswerField.basis, example.basis), 'unit');
        expect(parse(AnswerField.advance, example.noAdvance), 0);
        expect(parse(AnswerField.sample, example.answer), isFalse);
      },
    );

    testWidgets('$code voice preview and guided chat use the same phrases', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 690);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final api = IntakeSession(example.business)
        ..language = code
        ..interpret = (body) => {
          'candidates': [
            {'field': 'product', 'value': example.item},
            {'field': 'quantity', 'value': 20},
            {'field': 'unit', 'value': 'portion'},
          ],
        };
      await t.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWith((ref) => api)],
          child: MaterialApp(
            theme: theme(),
            locale: Locale(code),
            supportedLocales: Words.locales,
            localizationsDelegates: const [
              WordsDelegate(),
              ...GlobalMaterialLocalizations.delegates,
            ],
            home: const Intake(voiceFirst: true),
          ),
        ),
      );
      await t.pumpAndSettle();
      final context = t.element(find.byType(Intake));
      String label(String key) => tr(context, key);
      expect(Localizations.localeOf(context).languageCode, code);
      final script = switch (code) {
        'ta' => RegExp(r'[\u0b80-\u0bff]'),
        'kn' => RegExp(r'[\u0c80-\u0cff]'),
        _ => RegExp(r'[\u0c00-\u0c7f]'),
      };
      expect(label('intakeAskPrice'), matches(script));
      final unit = questionByField[AnswerField.unit]!;
      // An accepted unit can fall outside a business's quick replies.
      expect(intakeValue(context, unit, 'set'), label('intakeSet'));
      expect(intakeValue(context, unit, 'tray'), 'tray');
      final manual = GuidedDraft.fromJson({
        'business': 'food',
        'answers': {'delivery_method': 'pickup', 'due_time': '12:30'},
      });
      expect(
        manual.forManual(translate: label)['criteria'],
        "${label('intakeDeliveryMethod')}: ${label('intakePickup')}\n"
        "${label('intakeTime')}: 12:30",
      );
      for (final question in questions) {
        for (final option in question.quickReplies(Business.food).entries) {
          expect(
            question.direct(
              label(option.value),
              mayBeCompound: false,
              translate: label,
            ),
            option.key,
          );
        }
      }

      await t
          .widget<VoiceCapture>(find.byType(VoiceCapture))
          .result(example.message, 'voice');
      await t.pumpAndSettle();
      await tap(t, label('startVoiceFind'));
      expect(api.interpretations.single['language'], code);
      expect(api.interpretations.single['reply'], example.message);
      expect(find.text(label('intakePortion')), findsOneWidget);
      await tap(t, label('continueLabel'));
      expect(find.text(label('intakeAskPrice')), findsOneWidget);
      final draft = (await api.draft('order'))['guided'];
      expect(draft['answers']['unit'], 'portion');
      expect(draft['answers']['product'], example.item);
      expect(api.writes, isEmpty);
      expect(t.takeException(), isNull);
    });
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/features/guided_questions.dart';
import 'package:koottu/features/voice.dart';

import 'guided_intake_test.dart'
    show IntakeSession, composer, foodDraft, reply, showIntake, tap;

class LegacyDraftSession extends IntakeSession {
  final int status;
  bool retried = false;
  bool replaced = false;

  LegacyDraftSession(this.status);

  @override
  Future<Json?> queued(String key) async => {
    'kind': 'draft',
    'id': key,
    'state': replaced ? 'superseded' : 'failed',
    if (retried) 'failure_status': status,
  };

  @override
  Future<void> synchronize({bool retryFailed = false}) async {
    retried = retryFailed;
  }

  @override
  Future<bool> abandonRejectedDraft(String key, Json queuedItem) async =>
      replaced = queuedItem['failure_status'] == 422;
}

void main() {
  test('switching to bags reopens any skipped sample requirement', () {
    final draft = GuidedDraft.fromJson(
      foodDraft({
        'skipped': ['sample_required'],
      }),
    );
    draft.changeBusiness(Business.bags, draft.staleDetails(Business.bags));
    draft.answers.addAll({
      'material': 'Cotton',
      'dimensions': '20 cm',
      'finish': 'Zip',
      'criteria': 'Approved sample',
    });
    expect(draft.nextQuestion?.field, AnswerField.sample);
    expect(draft.canReview, isFalse);
    final restored = GuidedDraft.fromJson({
      ...draft.toJson(),
      'skipped': ['sample_required'],
    });
    expect(restored.nextQuestion?.field, AnswerField.sample);
  });

  test('spoken prices and common units normalize during local entry', () {
    expect(businessDefault('College canteen'), Business.food);
    final price = questionByField[AnswerField.price]!;
    for (final amount in ['൧൨.൫൦ രൂപ', '12.50 rupees', '१२.५० रुपये']) {
      expect(price.direct(amount, mayBeCompound: false), 1250);
    }
    expect(normalizeUnit('plate'), 'portion');
    expect(normalizeUnit('meal'), 'portion');
    expect(normalizeUnit('പ്ലേറ്റ്'), 'portion');
    expect(normalizeUnit('എണ്ണം'), 'piece');
    expect(compoundReply.hasMatch('30 തുണിസഞ്ചി വേണം, ഒന്നിന് 50 രൂപ'), isTrue);
    expect(compoundReply.hasMatch('25 meals at 85 each'), isTrue);
  });

  testWidgets(
    'editing another field keeps unfinished replies on their question',
    (tester) async {
      final session = IntakeSession();
      final draft = foodDraft();
      (draft['answers'] as Json).remove('buyer_name');
      await session.saveDraft('order', {'key': 'draft', 'guided': draft});
      final router = await showIntake(tester, session, const Size(390, 820));
      await tester.enterText(find.byKey(composer), 'Canteen manager');
      await tester.pumpAndSettle();
      await tap(tester, 'View or edit details');
      final editItems = find.text('Edit Items & specs');
      await tester.ensureVisible(editItems);
      await tester.tap(editItems);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tap(tester, 'Quantity');
      String input() =>
          tester.widget<TextField>(find.byKey(composer)).controller!.text;
      expect(input(), isEmpty);
      router.go('/welcome');
      await tester.pumpAndSettle();
      router.go('/orders/new');
      await tester.pumpAndSettle();
      expect(input(), isEmpty);
      await reply(tester, '60');
      await tap(tester, 'Apply change');
      expect(input(), 'Canteen manager');
    },
  );

  testWidgets('long product corrections remain scrollable on a small phone', (
    tester,
  ) async {
    final session = IntakeSession();
    await session.saveDraft('order', {
      'key': 'long-correction',
      'guided': foodDraft({
        'corrections': [
          {'field': 'product', 'value': 'Rice and curry ' * 37},
        ],
      }),
    });
    await showIntake(tester, session, const Size(320, 540));
    expect(tester.takeException(), isNull);
    await tap(tester, 'Keep current answer');
    expect(find.text('Review order'), findsOneWidget);
  });

  testWidgets('manual voice retry preserves written instructions and photo', (
    tester,
  ) async {
    final session = IntakeSession();
    await session.saveDraft('order', {
      'mode': 'manual',
      'key': 'entry',
      'title': 'Canteen',
      'source': 'No peanuts',
      'media': 'saved-photo',
    });
    await showIntake(tester, session, const Size(390, 820));
    final capture = tester.widget<VoiceCapture>(find.byType(VoiceCapture));
    await capture.result('25 meals', 'voice-file');
    await tester.pumpAndSettle();
    await capture.result('25 meals', 'voice-file');
    await tester.pumpAndSettle();
    final order = await session.draft('order');
    expect(order['source'], 'No peanuts\n25 meals');
    expect(order['media'], 'saved-photo');
  });

  testWidgets('manual retry reprocesses a failed recording', (tester) async {
    final session = IntakeSession();
    await session.saveDraft('order', {
      'mode': 'manual',
      'key': 'entry',
      'source': 'No peanuts',
    });
    await session.saveDraft('audio:order', {
      'bytes': 'AAAA',
      'key': 'recording',
    });
    await showIntake(tester, session, const Size(390, 820));
    await tap(tester, 'Review or retry the saved recording');
    final order = await session.draft('order');
    expect(order['source'], 'No peanuts\nമന്തി 60 packs; ₹180 per pack');
    expect(order['media'], 'private-media');
  });

  testWidgets(
    'editing a restored message clears only unconfirmed suggestions',
    (tester) async {
      final session = IntakeSession();
      await session.saveDraft('order', {
        'mode': 'manual',
        'key': 'entry',
        'source': '25 meals',
        'extracted': {'buyer_name': 'Canteen', 'quantity': 25},
        'preview_base': {'buyer_name': 'Canteen'},
      });
      await showIntake(tester, session, const Size(390, 820));
      await tester.enterText(
        find.byType(TextField).last,
        'New quantity undecided',
      );
      await tester.pumpAndSettle();
      final saved = await session.draft('order');
      expect(saved['extracted'], {'buyer_name': 'Canteen'});
      expect(saved.containsKey('preview_base'), isFalse);
    },
  );

  for (final status in [422, 503]) {
    testWidgets('manual draft retry guards a prior HTTP $status', (
      tester,
    ) async {
      final session = LegacyDraftSession(status);
      await session.saveDraft('order', {
        'mode': 'manual',
        'key': 'old-request',
        'manual_submission': {
          'key': 'reviewed-request',
          'data': {'title': 'Corrected title'},
        },
      });
      session.create.complete({'id': 'created', 'version': 2});
      await showIntake(tester, session, const Size(390, 820));
      await tap(tester, 'Try again');
      expect(session.retried, isTrue);
      if (status == 422) {
        expect(session.replaced, isTrue);
        expect(session.writes.single.$1, 'reviewed-request');
        expect(find.text('Order created'), findsOneWidget);
      } else {
        expect(session.replaced, isFalse);
        expect(session.writes, isEmpty);
        expect((await session.draft('order'))['manual_submission'], isNotNull);
      }
    });
  }
}

import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/member.dart';
import 'package:koottu/features/member_progress.dart' show WorkCounts;
import 'package:koottu/features/voice.dart';

Json sample() => {
  'id': 'job',
  'batch_id': 'batch',
  'revision': 2,
  'quantity': 50,
  'title': 'Campus order',
  'operation': 'stitch',
  'due': '2026-09-15',
  'status': 'accepted',
  'order_status': 'in_production',
  'spec': {'unit': 'bag', 'finish': 'Green', 'criteria': 'No loose threads'},
  'rate_paise': 200,
  'reported': 12,
  'inspected_accepted': 10,
  'inspected_rejected': 1,
  'report_event_ids': ['one'],
};
Json event(String id, String state, int delta) => {
  'id': id,
  'batch_id': 'batch',
  'state': state,
  'progress': {
    'assignment_id': 'job',
    'event_id': id,
    'revision': 2,
    'delta': delta,
  },
};

class _Words extends WordsDelegate {
  const _Words();
  @override
  Future<Words> load(Locale locale) => SynchronousFuture(
    Words(
      jsonDecode(
            File('lib/l10n/app_${locale.languageCode}.arb').readAsStringSync(),
          )
          as Json,
    ),
  );
}

class _FakeMember extends Session {
  final jobs = [sample()];
  final updates = <Json>[];
  _FakeMember() {
    token = 'fake';
    me = {
      'profile': {'id': 'worker', 'name': 'Rekha'},
      'group': {'id': 'group'},
      'role': 'member',
    };
  }
  @override
  Future<Json> read(String path) async {
    if (path == '/me/work') return {'items': jobs, 'changes': <Json>[]};
    expect(path, '/members/me/accounts');
    return {
      'approved_paise': 2000,
      'paid_paise': 1200,
      'outstanding_paise': 800,
    };
  }

  @override
  Future<Json> draft(String name) async => {};
  @override
  Future<void> clearDraft(String name) async {}
  @override
  Future<List<Json>> queue() async => List.of(updates);
  @override
  Future<void> enqueueProgress(String batch, Json progress) async {
    updates.add({
      'batch_id': batch,
      'id': progress['event_id'],
      'state': 'queued',
      'progress': progress,
    });
  }

  @override
  Future<void> synchronize({bool retryFailed = false}) async {
    if (!retryFailed) return;
    for (final item in updates) {
      item['state'] = 'synced';
    }
    notifyListeners();
  }

  void changeAccount() {
    generation++;
    notifyListeners();
  }
}

Future<void> _open(
  WidgetTester t,
  _FakeMember api, {
  String language = 'en',
  double scale = 1,
}) async {
  const channel = MethodChannel('com.llfbandit.record/messages');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async => null);
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  t.view.physicalSize = const Size(320, 740);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith((ref) => api)],
      child: MaterialApp(
        theme: theme(),
        locale: Locale(language),
        supportedLocales: Words.locales,
        localizationsDelegates: const [
          _Words(),
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const Member('home'),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> tap(WidgetTester t, String label) async {
  final target = find.text(label).last;
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  test(
    'a lost receipt or delayed cache cannot double count local progress',
    () {
      final job = sample();
      final entries = [
        event('one', 'queued', 13),
        event('two', 'synced', 4),
        event('three', 'queued', 3),
        event('three', 'queued', 3),
        event('four', 'uploading', 2),
        event('five', 'conflict', 10),
        event('six', 'failed', 1),
        event('seven', 'queued', 2)..['progress']['revision'] = 1,
        event('eight', 'queued', 2)..['batch_id'] = 'other',
      ];
      final totals = WorkCounts(job, entries);
      expect(totals.reported, 16);
      expect(totals.local, 5);
      expect(totals.remaining, 29);
      expect(totals.accepted, 10);
      expect(totals.awaiting, 6);
      expect(totals.rejected, 1);
      expect(totals.blocked, 11);
      expect(totals.needsRefresh, isTrue);
      expect(totals.uploading, isTrue);
      final fresh = WorkCounts({
        ...job,
        'report_event_ids': ['one', 'two'],
        'reported': 16,
      }, entries);
      expect(fresh.remaining, totals.remaining);
      final legacy = WorkCounts({...job}..remove('report_event_ids'), entries);
      expect(legacy.needsRefresh, isTrue);
    },
  );

  test('suggest only unambiguous completed quantities', () {
    for (final speech in [
      'ഇന്ന് ഞാൻ 30 ബാഗ് തയ്ച്ചു',
      'മുപ്പത് ബാഗ് തയ്ച്ചു',
      '൩൦ തയ്ച്ചു',
      '३० बैग पूरे हुए',
    ]) {
      expect(progressCount(speech), '30');
    }
    for (final speech in [
      '20 out of 50',
      '30 രൂപ',
      '5 hours',
      '30 ബാക്കി',
      '30 അല്ല 3',
      '₹४',
      '5.5',
      '10%',
      '-1',
      '0',
      'നാലും അഞ്ചും',
    ]) {
      expect(progressCount(speech), isNull, reason: speech);
    }
  });

  testWidgets(
    'voice review accepts typed edits and saves only after confirmation',
    (t) async {
      final member = _FakeMember();
      await _open(t, member);
      expect(find.text('38 left to report'), findsOneWidget);
      expect(find.text('10 passed inspection'), findsOneWidget);
      expect(find.text('2 awaiting inspection'), findsOneWidget);
      await tap(t, 'Update progress');
      final mic = t.widget<VoiceCapture>(find.byType(VoiceCapture));
      await mic.result('ഇന്ന് ഞാൻ 30 ബാഗ് തയ്ച്ചു', 'voice');
      await t.pumpAndSettle();
      final field = find.byKey(const ValueKey('member-count'));
      expect(t.widget<TextField>(field).controller!.text, '30');
      await t.enterText(field, '40');
      await tap(t, 'Review and correct details');
      expect(find.textContaining('Enter only the new units'), findsOneWidget);
      await t.enterText(field, '൫');
      await mic.result('30 bags', 'late');
      await t.pumpAndSettle();
      await tap(t, 'Review and correct details');
      expect(find.textContaining('17 of 50'), findsOneWidget);
      expect(member.updates, isEmpty);
      await tap(t, 'Edit');
      await t.enterText(field, '7');
      await tap(t, 'Review and correct details');
      expect(find.textContaining('19 of 50'), findsOneWidget);
      await tap(t, 'Confirm');
      expect(member.updates.single['progress']['delta'], 7);
      expect(find.text('31 left to report'), findsOneWidget);
      expect(find.text('Saved on this device'), findsOneWidget);
      await tap(t, 'Sync now');
      expect(find.textContaining('19 of 50 reported'), findsOneWidget);
      expect(find.text('31 left to report'), findsOneWidget);
      expect(find.text('9 awaiting inspection'), findsOneWidget);
      expect(member.updates, hasLength(1));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('an account switch invalidates a pending confirmation', (
    t,
  ) async {
    final member = _FakeMember();
    await _open(t, member);
    await tap(t, 'Update progress');
    await t.enterText(find.byKey(const ValueKey('member-count')), '5');
    await tap(t, 'Review and correct details');
    member.changeAccount();
    await t.pumpAndSettle();
    expect(find.text('Confirm'), findsNothing);
    expect(find.textContaining('account or group changed'), findsOneWidget);
    expect(member.updates, isEmpty);
  });

  for (final lang in ['en', 'hi', 'ml']) {
    testWidgets('narrow large-text member review in $lang', (t) async {
      final strings = (await const _Words().load(Locale(lang))).values;
      final member = _FakeMember()
        ..simpleMode = true
        ..language = lang;
      await _open(t, member, language: lang, scale: 2);
      await tap(t, strings['updateProgress']);
      await t.enterText(find.byKey(const ValueKey('member-count')), '३०');
      await tap(t, strings['reviewFields']);
      expect(find.text(strings['confirmProgress']), findsOneWidget);
      await tap(t, strings['cancel']);
      expect(member.updates, isEmpty);
      expect(t.takeException(), isNull);
    });
  }
}

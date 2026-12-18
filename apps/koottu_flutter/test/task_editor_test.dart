import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/task_editor.dart';

const Json _order = {
  'id': 'order',
  'version': 2,
  'group_id': 'kitchen',
  'revision': 1,
  'work_plan_editable': true,
  'spec': {
    'fields': {
      'product': 'Chicken mandhi',
      'quantity': 100,
      'unit': 'portion',
      'production_steps': ['production', 'Serve'],
      'bottleneck': 'production',
    },
  },
  'assignments': [
    {'revision': 1, 'operation': 'production', 'status': 'proposed'},
    {'revision': 1, 'operation': 'Serve', 'status': 'declined'},
    {'revision': 0, 'operation': 'Wash dishes', 'status': 'accepted'},
  ],
};

const Json _suggestion = {
  'phases': [
    ['Rinse rice', 'Prepare chicken'],
    ['production'],
    ['Pack food'],
  ],
  'bottleneck': 'production',
  'retained_tasks': {'production': 'Cook mandhi'},
  'source': 'template',
};

class _Leader extends Session {
  _Leader() {
    token = 'test';
    me = {
      'profile': {'id': 'user'},
      'group': {'id': 'kitchen'},
      'role': 'leader',
    };
  }

  Json suggestion = _suggestion;
  Completer<Json>? pending;
  final previews = <Json>[];
  final saves = <Json>[];
  final keys = <String?>[];
  bool fail = false;
  bool? result;

  void changeGroup() {
    selectedGroup = 'other';
    notifyListeners();
  }

  @override
  Future<Json> request(
    String method,
    String path, {
    Json? body,
    String? key,
    Uint8List? bytes,
    String? mime,
    bool renewSession = true,
  }) async {
    expect(method, 'POST');
    if (path == '/orders/order/suggest-tasks') {
      previews.add(body!);
      if (pending != null) return pending!.future;
      return suggestion;
    }
    expect(path, '/orders/order/work-plan');
    saves.add(body!);
    keys.add(key);
    if (fail) throw const ApiIssue('request_failed', 0);
    return {
      'id': 'order',
      'version': 3,
      'work_phases': body['phases'],
      'bottleneck': body['bottleneck'],
    };
  }
}

Future<String Function(String)> _open(
  WidgetTester t,
  _Leader leader, {
  bool suggest = false,
  double scale = 1,
  String language = 'en',
  Json order = _order,
}) async {
  leader.language = language;
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(320, 650);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    MaterialApp(
      theme: theme(),
      supportedLocales: Words.locales,
      locale: Locale(language),
      localizationsDelegates: const [
        WordsDelegate(),
        ...GlobalMaterialLocalizations.delegates,
      ],
      builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () async {
              leader.result = await editOrderTasks(
                c,
                leader,
                order,
                suggest: suggest,
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  final c = t.element(find.text('Open'));
  await t.tap(find.text('Open'));
  if (leader.pending == null) {
    await t.pumpAndSettle();
  } else {
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
  }
  return (key) => tr(c, key);
}

Future<void> _tap(WidgetTester t, Finder finder) async {
  await Scrollable.ensureVisible(t.element(finder), alignment: .5);
  await t.pumpAndSettle();
  await t.tap(finder);
  await t.pumpAndSettle();
}

void main() {
  for (final language in Words.languageNames.keys) {
    testWidgets(
      '$language review retains the offered raw operation at 320px and 180% text',
      (t) async {
        final leader = _Leader();
        final word = await _open(
          t,
          leader,
          suggest: true,
          scale: 1.8,
          language: language,
        );
        expect(t.takeException(), isNull);
        expect(find.text('Chicken mandhi'), findsOneWidget);
        expect(find.textContaining('100 '), findsOneWidget);
        expect(find.text(word('flowEditTemplate')), findsOneWidget);
        expect(find.text('Cook mandhi'), findsOneWidget);
        expect(find.text(word('opMakeProduct')), findsWidgets);
        final first = word('flowEditStage').replaceAll('{n}', '1');
        expect(
          find.text('$first · ${word('flowEditParallel')}'),
          findsOneWidget,
        );
        expect(leader.previews.single, {
          'expected_version': 2,
          'language': language,
        });
        await _tap(t, find.text(word('flowEditReview')));
        expect(leader.saves, isEmpty);
        expect(find.text('Cook mandhi'), findsOneWidget);
        expect(find.text(word('flowEditAdd')), findsNothing);
        await _tap(t, find.text(word('flowEditSubmit')));
        expect(leader.result, isTrue);
        expect(leader.saves.single, {
          'expected_version': 2,
          'phases': _suggestion['phases'],
          'bottleneck': 'production',
        });
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('manual changes preserve offers and validate parallel stages', (
    t,
  ) async {
    final leader = _Leader();
    final word = await _open(t, leader);
    Future<void> act(String key) => _tap(t, find.text(word(key)).last);
    Future<void> menu(String task) =>
        _tap(t, find.byTooltip('${word('more')} · $task'));
    Future<void> input(String value) async {
      await t.enterText(find.byType(TextField), value);
      await act('confirm');
    }

    await act('flowEditSide');
    await input('  SeRVE ');
    expect(find.text(word('flowEditUnique')), findsOneWidget);
    await input('Pack food');
    expect(find.text(word('flowEditFinish')), findsOneWidget);
    await act('flowEditReview');
    expect(find.text(word('flowEditSubmit')), findsNothing);
    await menu('Pack food');
    await act('flowEditSplit');
    await menu('Serve');
    await act('flowEditRename');
    await input('Prepare plates');
    await menu('Prepare plates');
    await act('flowEditMerge');
    expect(find.textContaining(word('flowEditParallel')), findsOneWidget);
    await menu(word('opMakeProduct'));
    expect(find.text(word('flowEditRemove')), findsNothing);
    expect(find.text(word('flowEditRename')), findsNothing);
    await act('flowEditSplit');
    await _tap(t, find.byTooltip('${word('flowEditEarlier')} · Stage 2'));
    await act('flowEditAdd');
    await input('Clean up');
    await menu('Clean up');
    await act('flowEditRemove');
    await _tap(t, find.byType(DropdownButtonFormField<String>));
    await _tap(t, find.text('Pack food').last);
    await act('flowEditReview');
    expect(leader.saves, isEmpty);
    await act('flowEditSubmit');
    expect(leader.result, isTrue);
    expect(leader.saves.single, {
      'expected_version': 2,
      'phases': [
        ['production'],
        ['Prepare plates'],
        ['Pack food'],
      ],
      'bottleneck': 'Pack food',
    });
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'a preview missing a committed task cannot overwrite the existing plan',
    (t) async {
      final leader = _Leader()
        ..suggestion = {
          ..._suggestion,
          'phases': [
            ['Lost'],
          ],
          'bottleneck': 'Lost',
        };
      final word = await _open(t, leader, suggest: true);
      expect(find.text(word('work_plan_commitments')), findsOneWidget);
      expect(find.text('Serve'), findsWidgets);
      expect(find.text('Lost'), findsNothing);
      expect(leader.saves, isEmpty);
      leader.suggestion = {..._suggestion, 'source': 'ai'};
      await _tap(t, find.text(word('flowEditSuggest')));
      expect(find.text(word('flowEditAi')), findsOneWidget);
      await _tap(t, find.byTooltip(word('flowEditUndo')));
      expect(find.text('Serve'), findsWidgets);
      expect(find.text('Pack food'), findsNothing);
      await _tap(t, find.byTooltip(word('cancel')));
      expect(leader.result, isFalse);
      expect(leader.saves, isEmpty);
    },
  );

  testWidgets(
    'an unconfirmed save keeps the draft and retries with the same key',
    (t) async {
      final leader = _Leader()..fail = true;
      final word = await _open(t, leader, suggest: true);
      await _tap(t, find.text(word('flowEditReview')));
      await _tap(t, find.text(word('flowEditSubmit')));
      expect(find.text(word('flowEditReceipt')), findsOneWidget);
      expect(leader.result, isNull);
      leader.fail = false;
      await _tap(t, find.text(word('flowEditSubmit')));
      expect(leader.result, isTrue);
      expect(leader.saves.first, leader.saves.last);
      expect(leader.keys.first, isNotNull);
      expect(leader.keys.last, leader.keys.first);
    },
  );

  testWidgets('another group cannot open the editor', (t) async {
    final leader = _Leader()..changeGroup();
    await _open(t, leader, suggest: true);
    expect(leader.result, isFalse);
    expect(leader.previews, isEmpty);
    expect(find.text('Chicken mandhi'), findsNothing);
  });

  testWidgets(
    'manual edits started before a suggestion arrives take priority',
    (t) async {
      final leader = _Leader()..pending = Completer<Json>();
      final word = await _open(
        t,
        leader,
        suggest: true,
        language: 'ml',
        scale: 1.8,
      );
      final add = find.text(word('flowEditAdd'));
      await Scrollable.ensureVisible(t.element(add), alignment: .5);
      await t.pump();
      await t.tap(add);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Clean up');
      leader.pending!.complete(_suggestion);
      await t.pumpAndSettle();
      await _tap(t, find.text(word('confirm')));
      expect(find.text('Clean up'), findsWidgets);
      expect(find.text('Rinse rice'), findsNothing);
      await _tap(t, find.text(word('flowEditReview')));
      await _tap(t, find.text(word('flowEditSubmit')));
      expect(leader.saves.single['phases'], [
        ['production'],
        ['Serve'],
        ['Clean up'],
      ]);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'saved phases reopen unchanged and bad suggestions leave them intact',
    (t) async {
      final leader = _Leader()
        ..suggestion = {
          ..._suggestion,
          'phases': [
            ['production', 'Wash'],
            ['  WASH  '],
          ],
        };
      final word = await _open(
        t,
        leader,
        order: {
          ..._order,
          'spec': {
            'fields': {
              ..._order['spec']['fields'] as Json,
              'work_phases': _suggestion['phases'],
              'bottleneck': 'Rinse rice',
            },
          },
        },
      );
      await _tap(t, find.text(word('flowEditSuggest')));
      expect(find.text(word('flowEditUnavailable')), findsOneWidget);
      expect(find.textContaining(word('flowEditParallel')), findsOneWidget);
      await _tap(t, find.text(word('flowEditReview')));
      await _tap(t, find.text(word('flowEditSubmit')));
      expect(leader.saves.single['phases'], _suggestion['phases']);
      expect(leader.saves.single['bottleneck'], 'Rinse rice');
    },
  );

  testWidgets('a late suggestion cannot leak across groups', (t) async {
    final leader = _Leader()..pending = Completer<Json>();
    final word = await _open(t, leader, suggest: true);
    expect(leader.previews, hasLength(1));
    leader.changeGroup();
    leader.pending!.complete(_suggestion);
    await t.pumpAndSettle();
    expect(find.text('Chicken mandhi'), findsNothing);
    expect(find.text('Rinse rice'), findsNothing);
    await _tap(t, find.text(word('done')));
    expect(leader.result, isFalse);
    expect(leader.saves, isEmpty);
  });
}

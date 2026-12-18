import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu_io/koottu_io.dart' as io;

// The SQLite integration test covers atomic compare-and-set on disk.
// Here we can interrupt each storage operation at a deterministic point.
class _Records extends Fake implements io.LocalRecords {
  final rows = <String, String>{};
  void Function(String key)? afterRead;
  void Function(String key)? afterReplace;

  @override
  Future<List<String>> valuesFor(String prefix) async => [
    for (final entry in rows.entries)
      if (entry.key.startsWith(prefix)) entry.value,
  ];

  @override
  Future<String?> read(String key) async {
    final snapshot = rows[key];
    afterRead?.call(key);
    return snapshot;
  }

  @override
  Future<void> insertOnce(String key, String value) async {
    rows.putIfAbsent(key, () => value);
  }

  @override
  Future<int> replace(String key, String previous, String value) async {
    if (rows[key] != previous) return 0;
    rows[key] = value;
    afterReplace?.call(key);
    return 1;
  }
}

const _ok = {'id': 'progress', 'status': 'accepted_for_review'};
const _audioDraft = 'draft:person:group:audio:order';
const _orderDraft = 'draft:person:group:order';

class _Session extends Session {
  _Session() {
    token = 'test';
    me = {
      'profile': {'id': 'person'},
      'group': {'id': 'group'},
    };
  }

  final records = _Records();
  @override
  io.LocalRecords get syncStore => records;

  final calls = <(String, String?)>[];
  FutureOr<Json> Function(String path) reply = (_) => _ok;

  Future<void> add(String id) => enqueueProgress('batch', {
    'event_id': id,
    'delta': 3,
    'revision': 1,
    'assignment_id': 'task',
  });

  Future<void> record({String bytes = 'AQID'}) async {
    records.rows[_audioDraft] = jsonEncode({'key': 'clip', 'bytes': bytes});
    await enqueueVoice('audio:order', 'clip');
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
    calls.add((path, key));
    return reply(path);
  }
}

class _Loopback extends HttpOverrides {}

void main() {
  test(
    'Voice notes retain their recording language across a language switch',
    () async {
      final session = _Session()..language = 'kn';
      await session.enqueueVoice('audio:order', 'draft', recordedIn: 'ta');
      await session.enqueueVoice('audio:progress', 'legacy');
      session.language = 'te';
      expect((await session.queued('draft'))?['language'], 'ta');
      expect((await session.queued('legacy'))?['language'], 'kn');
    },
  );

  test(
    'a second offline attempt refreshes a queue opened during its lease',
    () async {
      final session = _Session();
      await session.add('retry-offline');
      session.reply = (_) => throw const ApiIssue('connection_unavailable', 0);
      await session.synchronize();
      final before = (await session.queue()).single;
      expect(before['state'], 'queued');
      final started = Completer<void>(), response = Completer<Json>();
      session.reply = (_) {
        started.complete();
        return response.future;
      };
      final sync = session.synchronize();
      await started.future;
      expect((await session.queue()).single['state'], 'uploading');
      var refreshed = false;
      session.addListener(() => refreshed = true);
      response.completeError(const ApiIssue('connection_unavailable', 0));
      await sync;
      expect((await session.queue()).single, before);
      expect(refreshed, isTrue);
    },
  );

  test('Proxy HTML retains HTTP failure status for bounded retries', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.statusCode = int.parse(request.uri.pathSegments.single);
      request.response.headers.contentType = ContentType.html;
      request.response.write('<html>proxy</html>');
      await request.response.close();
    });
    await HttpOverrides.runWithHttpOverrides(() async {
      for (final status in [429, 503, 200]) {
        final result = await io.send(
          'POST',
          'http://127.0.0.1:${server.port}/$status',
          {},
        );
        expect(result.$1, status == 200 ? 502 : status);
        expect(result.$2['code'], 'request_failed');
      }
    }, _Loopback());
  });

  test('Sync now during upload processes new and failed events once', () async {
    final session = _Session();
    await session.add('retry');
    session.reply = (_) => throw const ApiIssue('request_failed', 422);
    await session.synchronize();
    expect((await session.queued('retry'))?['state'], 'failed');
    await session.add('first');
    final started = Completer<void>(), receipt = Completer<Json>();
    session.reply = (_) {
      if (started.isCompleted) return _ok;
      started.complete();
      return receipt.future;
    };
    final first = session.synchronize();
    await started.future;
    await session.add('later');
    final overlap = session.synchronize();
    final manual = session.synchronize(retryFailed: true);
    receipt.complete(_ok);
    await Future.wait([first, overlap, manual]);
    expect(session.calls.map((call) => call.$2), [
      'retry',
      'first',
      'retry',
      'later',
    ]);
    expect(
      (await session.queue()).map((row) => row['state']),
      everyElement('synced'),
    );
  });

  test(
    'A group switch during lease acquisition releases the old job',
    () async {
      final session = _Session();
      await session.add('first');
      session.records.afterReplace = (_) {
        session.records.afterReplace = null;
        session.generation++;
        session.me!['group'] = {'id': 'other'};
      };
      await session.synchronize();
      expect(session.calls, isEmpty);
      expect(await session.queue(), isEmpty);
      session.me!['group'] = {'id': 'group'};
      session.generation++;
      expect((await session.queued('first'))?['state'], 'queued');
      await session.synchronize();
      expect(session.calls.single, ('/sync/events', 'first'));
    },
  );

  test('A session switch during recording lookup prevents uploading', () async {
    final session = _Session();
    await session.record();
    session.records.afterRead = (key) {
      if (key == _audioDraft) session.generation++;
    };
    await session.synchronize();
    expect(session.calls, isEmpty);
    expect((await session.queued('clip'))?['state'], 'queued');
  });

  test('An incomplete progress receipt is retried with the same id', () async {
    final session = _Session();
    await session.add('work');
    session.reply = (_) => {};
    await session.synchronize();
    final pending = await session.queued('work');
    expect(pending?['state'], 'queued');
    expect(pending?['attempts'], 1);
    expect(pending?['retry_at'], isNotNull);
    await session.synchronize();
    expect(session.calls, hasLength(1));
    session.reply = (_) => {'id': 'existing', 'status': 'duplicate'};
    await session.synchronize(retryFailed: true);
    expect(session.calls.map((call) => call.$2), ['work', 'work']);
    expect((await session.queued('work'))?['state'], 'synced');
  });

  test('Damaged local data cannot stall unrelated work', () async {
    final session = _Session();
    session.records.rows['progress:person:group:bad'] = '{broken';
    await session.record(bytes: 'invalid!');
    await session.add('good');
    await session.synchronize();
    expect(session.calls.single, ('/sync/events', 'good'));
    expect((await session.queue()).map((row) => row['state']), [
      'failed',
      'failed',
      'synced',
    ]);
    expect(session.records.rows['progress:person:group:bad'], '{broken');
  });

  test(
    'Only the exact rejected draft can be abandoned after correction',
    () async {
      final session = _Session();
      await session.enqueueDraft('invalid', {'title': ' '});
      await session.add('work');
      session.reply = (_) => throw const ApiIssue('invalid_input', 422);
      await session.synchronize();
      final rejected = (await session.queued('invalid'))!;
      final work = (await session.queued('work'))!;
      expect(rejected['failure_status'], 422);
      expect(await session.abandonRejectedDraft('work', work), isFalse);
      expect(await session.abandonRejectedDraft('wrong', rejected), isFalse);
      expect(
        await session.abandonRejectedDraft('invalid', {
          ...rejected,
          'body': {'title': 'other'},
        }),
        isFalse,
      );
      expect(await session.abandonRejectedDraft('invalid', rejected), isTrue);
      expect((await session.queued('invalid'))?['state'], 'superseded');
      expect(await session.abandonRejectedDraft('invalid', rejected), isFalse);
      expect((await session.queued('work'))?['state'], 'failed');
    },
  );

  test(
    'A retry with an uncertain outcome invalidates an old rejection',
    () async {
      final session = _Session();
      await session.enqueueDraft('order', {'title': 'sample'});
      session.reply = (_) => throw const ApiIssue('invalid_input', 422);
      await session.synchronize();
      final rejected = (await session.queued('order'))!;
      session.reply = (_) => throw const ApiIssue('connection_unavailable', 0);
      await session.synchronize(retryFailed: true);
      expect(await session.abandonRejectedDraft('order', rejected), isFalse);
      final pending = (await session.queued('order'))!;
      expect(pending['state'], 'queued');
      expect(pending.containsKey('failure_status'), isFalse);
    },
  );

  test(
    'Transient errors stop after five attempts and allow manual recovery',
    () async {
      final session = _Session();
      await session.add('progress');
      session.reply = (_) => throw const ApiIssue('request_failed', 408);
      const key = 'progress:person:group:progress';
      for (var count = 1; count <= 5; count++) {
        await session.synchronize();
        final current = (await session.queued('progress'))!;
        expect(current['attempts'], count);
        expect(current['state'], count == 5 ? 'failed' : 'queued');
        // Simulate the scheduled retry becoming due.
        if (count < 5) {
          session.records.rows[key] = jsonEncode({
            ...current,
            'retry_at': '2000-01-01T00:00:00Z',
          });
        }
      }
      await session.synchronize();
      expect(session.calls, hasLength(5));
      session.reply = (_) => _ok;
      await session.synchronize(retryFailed: true);
      final recovered = (await session.queued('progress'))!;
      expect(recovered['state'], 'synced');
      expect(recovered.containsKey('failure_status'), isFalse);
    },
  );

  test('Saving a draft receipt preserves concurrently edited fields', () async {
    final session = _Session();
    session.records.rows[_orderDraft] = '{"key":"key","title":"before"}';
    await session.enqueueDraft('key', {'title': 'before'});
    session.reply = (_) => {'id': 'order', 'version': 1};
    session.records.afterRead = (key) {
      if (key == _orderDraft) {
        session.records.rows[key] = '{"key":"key","title":"after"}';
        session.records.afterRead = null;
      }
    };
    await session.synchronize();
    await session.synchronize(retryFailed: true);
    expect(jsonDecode(session.records.rows[_orderDraft]!), {
      'key': 'key',
      'title': 'after',
      'order': 'order',
      'version': 1,
    });
    expect(session.calls.map((call) => call.$2), ['key', 'key']);
  });

  test('Discarded voice notes are not transcribed after upload', () async {
    final session = _Session();
    await session.record();
    session.reply = (path) {
      if (path == '/media/upload-intent') return {'id': 'file'};
      if (path == '/media/file/content') {
        session.records.rows.remove(_audioDraft);
        return {'id': 'file', 'status': 'uploaded'};
      }
      fail('Unexpected request $path');
    };
    await session.synchronize();
    expect((await session.queued('clip'))?['state'], 'superseded');
    expect(session.records.rows.containsKey(_audioDraft), isFalse);
  });

  test(
    'A missing audio receipt retries without losing the voice note',
    () async {
      final session = _Session();
      await session.record();
      var uploaded = false;
      session.reply = (path) => switch (path) {
        '/media/upload-intent' => {'id': 'file'},
        '/media/file/content' =>
          uploaded ? {'id': 'file', 'status': 'uploaded'} : {},
        '/speech/transcribe' => {'transcript': '30 bags'},
        _ => fail('Unexpected request $path'),
      };
      await session.synchronize();
      expect((await session.queued('clip'))?['state'], 'queued');
      expect(session.calls, hasLength(2));
      expect(jsonDecode(session.records.rows[_audioDraft]!)['bytes'], 'AQID');
      uploaded = true;
      await session.synchronize(retryFailed: true);
      expect((await session.queued('clip'))?['state'], 'synced');
      expect(
        jsonDecode(session.records.rows[_audioDraft]!)['transcript'],
        '30 bags',
      );
      expect(session.calls.first, session.calls[2]);
    },
  );
}

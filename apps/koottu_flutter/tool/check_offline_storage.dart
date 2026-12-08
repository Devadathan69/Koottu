// Run with dart run tool/check_offline_storage.dart from the Flutter project.
import 'dart:convert';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:koottu/core/sync_policy.dart';
import 'package:koottu_io/local_records.dart';

void expectValue(Object? actual, Object? expected) {
  if (actual != expected) throw StateError('Expected $expected, got $actual');
}

Future<void> main() async {
  final folder = await Directory.systemTemp.createTemp('koottu-offline-test-');
  final file = File('${folder.path}/offline.sqlite3');
  var db = LocalRecords(NativeDatabase(file));
  final now = DateTime.utc(2026, 11, 29, 8);
  const event = 'progress:member:group:first';
  const draft = 'draft:member:group:voice';
  const other = 'progress:other:group:pending';
  try {
    await db.insertOnce(event, 'pending');
    await db.insertOnce(event, 'second-copy');
    await db.write(draft, 'original recording');
    await db.write(other, 'other account');
    await db.write('identity', 'private');
    await db.write('cache:member:group:/account', 'private balance');
    expectValue(await db.replace(event, 'pending', 'uploading'), 1);
    expectValue(await db.replace(event, 'pending', 'uploading'), 0);
    await db.close();
    db = LocalRecords(NativeDatabase(file));
    expectValue(await db.read(event), 'uploading');
    final lease = {
      'state': 'uploading',
      'lease_until': now.add(const Duration(minutes: 3)).toIso8601String(),
    };
    expectValue(canSyncItem(lease, now, retryFailed: true), false);
    expectValue(
      canSyncItem(
        lease,
        now.add(const Duration(minutes: 4)),
        retryFailed: false,
      ),
      true,
    );
    expectValue(
      canSyncItem({'state': 'failed'}, now, retryFailed: false),
      false,
    );
    expectValue(canSyncItem({'state': 'failed'}, now, retryFailed: true), true);
    expectValue(
      canSyncItem({'state': 'conflict'}, now, retryFailed: true),
      false,
    );
    final delayed = {
      'state': 'queued',
      'retry_at': now.add(const Duration(seconds: 20)).toIso8601String(),
    };
    expectValue(canSyncItem(delayed, now, retryFailed: false), false);
    expectValue(
      canSyncItem(
        delayed,
        now.add(const Duration(seconds: 20)),
        retryFailed: false,
      ),
      true,
    );
    await db.forgetSession('member', discardWork: false);
    expectValue(await db.read('identity'), null);
    expectValue(await db.read('cache:member:group:/account'), null);
    expectValue(
      (await db.valuesFor('progress:other:group:')).single,
      'other account',
    );
    await db.forgetSession('other', discardWork: true);
    expectValue(await db.read(other), null);
    expectValue(
      (await db.valuesFor('progress:member:group:')).single,
      'uploading',
    );
    expectValue(await db.read(draft), 'original recording');
    expectValue(await db.replace(event, 'uploading', 'synced'), 1);
    expectValue(await db.replace(event, 'uploading', 'synced'), 0);
    await db.forgetSession('member', discardWork: true);
    expectValue(await db.read(event), null);
    expectValue(await db.read(draft), null);
    final claims = base64Url
        .encode(utf8.encode('{"sub":"member"}'))
        .replaceAll('=', '');
    expectValue(sessionSubject('header.$claims.signature'), 'member');
    expectValue(sessionSubject('invalid'), null);
    stdout.writeln(
      'PASS SQLite restart, idempotent updates, upload lease, bounded retry and account isolation.',
    );
  } finally {
    await db.close();
    await folder.delete(recursive: true);
  }
}

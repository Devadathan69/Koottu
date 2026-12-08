import 'package:drift/drift.dart';

class LocalRecords extends GeneratedDatabase {
  LocalRecords(super.executor);

  @override
  int get schemaVersion => 1;
  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) => customStatement(
      'CREATE TABLE local_records (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    ),
  );

  Future<String?> read(String key) async {
    final row = await customSelect(
      'SELECT value FROM local_records WHERE key=?',
      variables: [Variable.withString(key)],
    ).getSingleOrNull();
    return row?.read<String>('value');
  }

  Future<void> write(String key, String value) => customStatement(
    'INSERT INTO local_records(key,value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value',
    [key, value],
  );

  Future<void> forgetSession(
    String owner, {
    required bool discardWork,
  }) => transaction(() async {
    await customStatement(
      "DELETE FROM local_records WHERE key IN ('identity','selectedGroup','demo') OR substr(key,1,6)='cache:'",
    );
    if (discardWork && owner.isNotEmpty) {
      for (final prefix in ['draft:$owner:', 'progress:$owner:']) {
        await customStatement(
          'DELETE FROM local_records WHERE substr(key,1,length(?))=?',
          [prefix, prefix],
        );
      }
    }
  });

  Future<List<String>> valuesFor(String prefix) async {
    final records = await customSelect(
      'SELECT value FROM local_records WHERE substr(key,1,length(?))=? ORDER BY rowid',
      variables: [Variable.withString(prefix), Variable.withString(prefix)],
    ).get();
    return records.map((row) => row.read<String>('value')).toList();
  }

  Future<void> insertOnce(String key, String value) => customStatement(
    'INSERT INTO local_records(key,value) VALUES (?,?) ON CONFLICT(key) DO NOTHING',
    [key, value],
  );

  Future<int> replace(String key, String previous, String value) =>
      customUpdate(
        'UPDATE local_records SET value=? WHERE key=? AND value=?',
        variables: [
          Variable.withString(value),
          Variable.withString(key),
          Variable.withString(previous),
        ],
      );
}

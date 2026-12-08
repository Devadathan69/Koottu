import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';

QueryExecutor connection() => LazyDatabase(() async {
  final result = await WasmDatabase.open(
    databaseName: 'koottu',
    sqlite3Uri: Uri.parse('sqlite3.wasm'),
    driftWorkerUri: Uri.parse('drift_worker.js'),
  );
  if (result.chosenImplementation == WasmStorageImplementation.inMemory) {
    await result.resolvedExecutor.close();
    throw StateError('persistent_storage_unavailable');
  }
  return result.resolvedExecutor;
});

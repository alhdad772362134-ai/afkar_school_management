import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:afkar_school_management/core/database/app_database.dart';
import 'package:afkar_school_management/core/sync/sync_queue_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late SyncQueueRepository repository;

  setUp(() {
    database = AppDatabase();
    repository = SyncQueueRepository(database);
  });

  tearDown(() async {
    await database.close();
  });

  Future<void> enqueue(String id, {int maxRetries = 2}) {
    return database
        .into(database.syncQueueTable)
        .insert(
          SyncQueueTableCompanion.insert(
            id: id,
            targetTable: 'local_organizations',
            recordId: 'record-$id',
            operation: 'INSERT',
            payload: '{"id":"record-$id"}',
            maxRetries: Value(maxRetries),
            createdAt: Value(DateTime.utc(2026, 1, 1)),
          ),
        );
  }

  test('claims pending entries and changes their state to SYNCING', () async {
    await enqueue('q-1');
    await enqueue('q-2');

    final claimed = await repository.claimPending(limit: 1);

    expect(claimed, hasLength(1));
    expect(claimed.single.id, 'q-1');
    expect(claimed.single.status, 'SYNCING');
    expect(await repository.countByStatus('PENDING'), 1);
  });

  test('completed item cannot be claimed again', () async {
    await enqueue('q-1');

    final claimed = await repository.claimPending();
    await repository.markCompleted(claimed.single.id);

    expect(await repository.countByStatus('COMPLETED'), 1);
    expect(await repository.claimPending(), isEmpty);
  });

  test('failed item is retried until maxRetries then marked FAILED', () async {
    await enqueue('q-1', maxRetries: 2);

    var claimed = await repository.claimPending();
    await repository.markFailed(claimed.single.id, 'temporary error');
    expect(await repository.countByStatus('PENDING'), 1);

    claimed = await repository.claimPending();
    await repository.markFailed(claimed.single.id, 'second error');
    expect(await repository.countByStatus('FAILED'), 1);
    expect(await repository.claimPending(), isEmpty);
  });

  test('rejects invalid claim batch size', () async {
    expect(() => repository.claimPending(limit: 0), throwsArgumentError);
    expect(() => repository.claimPending(limit: 101), throwsArgumentError);
  });
}

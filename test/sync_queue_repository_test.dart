import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:afkar_school_management/core/database/app_database.dart';
import 'package:afkar_school_management/core/sync/sync_queue_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late SyncQueueRepository repository;
  late DateTime now;

  setUp(() {
    database = AppDatabase();
    now = DateTime.utc(2026, 1, 1);
    repository = SyncQueueRepository(database, clock: () => now);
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

  test(
    'concurrent claim callers receive disjoint queue entries atomically',
    () async {
      await enqueue('q-1');
      await enqueue('q-2');

      final claims = await Future.wait([
        repository.claimPending(limit: 1),
        repository.claimPending(limit: 1),
      ]);

      expect(claims[0], hasLength(1));
      expect(claims[1], hasLength(1));
      expect(claims[0].single.id, isNot(claims[1].single.id));
      expect({claims[0].single.id, claims[1].single.id}, {'q-1', 'q-2'});
      expect(await repository.countByStatus('SYNCING'), 2);
      expect(await repository.countByStatus('PENDING'), 0);
    },
  );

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

    expect(await repository.claimPending(), isEmpty);
    now = now.add(const Duration(seconds: 5));
    claimed = await repository.claimPending();
    await repository.markFailed(claimed.single.id, 'second error');
    expect(await repository.countByStatus('FAILED'), 1);
    expect(await repository.claimPending(), isEmpty);
  });

  test(
    'persists capped exponential retry schedule across repository instances',
    () async {
      await enqueue('q-backoff', maxRetries: 4);

      var claimed = await repository.claimPending();
      await repository.markFailed(claimed.single.id, 'first error');

      // First retry is delayed by five seconds and is not claimable early.
      expect(await repository.claimPending(), isEmpty);
      now = now.add(const Duration(seconds: 4));
      expect(await repository.claimPending(), isEmpty);

      // A newly-created repository sees the same durable schedule.
      repository = SyncQueueRepository(database, clock: () => now);
      now = now.add(const Duration(seconds: 1));
      claimed = await repository.claimPending();
      expect(claimed.single.id, 'q-backoff');
      await repository.markFailed(claimed.single.id, 'second error');

      // Second retry uses ten seconds, not the original five.
      now = now.add(const Duration(seconds: 9));
      expect(await repository.claimPending(), isEmpty);
      now = now.add(const Duration(seconds: 1));
      expect(await repository.claimPending(), hasLength(1));
    },
  );

  test('startup recovery restores abandoned claims without changing identity or retries', () async {
    await enqueue('q-syncing');
    await enqueue('q-completed');
    await enqueue('q-failed', maxRetries: 1);

    final initialClaims = await repository.claimPending(limit: 3);
    expect(initialClaims, hasLength(3));

    await repository.markCompleted('q-completed');
    await repository.markFailed('q-failed', 'permanent for this test');

    final before = await (database.select(
      database.syncQueueTable,
    )..where((row) => row.id.equals('q-syncing'))).getSingle();

    final recovered = await repository.recoverAbandonedClaims();

    final after = await (database.select(
      database.syncQueueTable,
    )..where((row) => row.id.equals('q-syncing'))).getSingle();

    expect(recovered, 1);
    expect(after.status, 'PENDING');
    expect(after.id, before.id);
    expect(after.targetTable, before.targetTable);
    expect(after.recordId, before.recordId);
    expect(after.operation, before.operation);
    expect(after.payload, before.payload);
    expect(after.createdAt, before.createdAt);
    expect(after.retryCount, before.retryCount);
    expect(after.maxRetries, before.maxRetries);
    expect(after.errorMessage, contains('previous process stopped'));

    expect(await repository.countByStatus('COMPLETED'), 1);
    expect(await repository.countByStatus('FAILED'), 1);
  });

  test('recovery is a no-op when no abandoned claims exist', () async {
    await enqueue('q-pending');

    expect(await repository.recoverAbandonedClaims(), 0);
    expect(await repository.countByStatus('PENDING'), 1);
  });

  test('rejects invalid claim batch size', () async {
    expect(() => repository.claimPending(limit: 0), throwsArgumentError);
    expect(() => repository.claimPending(limit: 101), throwsArgumentError);
  });
}

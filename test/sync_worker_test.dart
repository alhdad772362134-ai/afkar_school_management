import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart' hide isNull;
import 'package:afkar_school_management/core/database/app_database.dart';
import 'package:afkar_school_management/core/sync/sync_queue_repository.dart';
import 'package:afkar_school_management/core/sync/sync_worker.dart';

class _FakeRemoteSyncAdapter implements RemoteSyncAdapter {
  final List<String> appliedIds = [];
  final Set<String> failingIds = {};
  Completer<void>? gate;
  Future<void> Function(SyncQueueTableData operation)? afterApply;

  @override
  Future<void> apply(SyncQueueTableData operation) async {
    appliedIds.add(operation.id);
    await gate?.future;
    if (failingIds.contains(operation.id)) {
      throw StateError('simulated remote failure');
    }
    await afterApply?.call(operation);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late SyncQueueRepository queue;
  late _FakeRemoteSyncAdapter adapter;

  setUp(() {
    database = AppDatabase();
    queue = SyncQueueRepository(database);
    adapter = _FakeRemoteSyncAdapter();
  });

  tearDown(() async {
    await database.close();
  });

  Future<void> enqueue(String id, {int maxRetries = 2}) async {
    await database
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

  test('requires initialization before processing', () {
    final worker = SyncWorker(queue: queue, adapter: adapter);

    expect(() => worker.syncPending(), throwsStateError);
  });

  test('initializes once and processes pending items to completion', () async {
    await enqueue('q-1');
    await enqueue('q-2');
    final worker = SyncWorker(queue: queue, adapter: adapter);

    expect(await worker.initialize(), 0);
    expect(await worker.initialize(), 0);
    expect(await worker.syncPending(), 2);

    expect(adapter.appliedIds, ['q-1', 'q-2']);
    expect(await queue.countByStatus('COMPLETED'), 2);
    expect(await queue.countByStatus('PENDING'), 0);
  });

  test('remote failure is recorded and later items still process', () async {
    await enqueue('q-fail');
    await enqueue('q-ok');
    adapter.failingIds.add('q-fail');
    final worker = SyncWorker(queue: queue, adapter: adapter);
    await worker.initialize();

    expect(await worker.syncPending(), 1);
    expect(await queue.countByStatus('PENDING'), 1);
    expect(await queue.countByStatus('COMPLETED'), 1);

    final failedAttempt = await (database.select(
      database.syncQueueTable,
    )..where((row) => row.id.equals('q-fail'))).getSingle();
    expect(failedAttempt.retryCount, 1);
    expect(failedAttempt.errorMessage, contains('simulated remote failure'));
  });

  test('completion persistence failure is not recorded as a remote failure '
      'and later items still process', () async {
    await enqueue('q-persist-fail');
    await enqueue('q-ok');
    adapter.afterApply = (operation) async {
      if (operation.id == 'q-persist-fail') {
        // Simulate another state transition between remote success and the
        // worker persisting COMPLETED, causing markCompleted to reject it.
        await (database.update(database.syncQueueTable)
              ..where((row) => row.id.equals(operation.id)))
            .write(const SyncQueueTableCompanion(status: Value('PENDING')));
      }
    };
    final worker = SyncWorker(queue: queue, adapter: adapter);
    await worker.initialize();

    await expectLater(worker.syncPending(), throwsStateError);

    final first = await (database.select(
      database.syncQueueTable,
    )..where((row) => row.id.equals('q-persist-fail'))).getSingle();
    expect(first.status, 'PENDING');
    expect(first.retryCount, 0);
    expect(first.errorMessage, null);

    final second = await (database.select(
      database.syncQueueTable,
    )..where((row) => row.id.equals('q-ok'))).getSingle();
    expect(second.status, 'COMPLETED');
    expect(second.retryCount, 0);
  });

  test('does not overlap concurrent batch runs', () async {
    await enqueue('q-1');
    adapter.gate = Completer<void>();
    final worker = SyncWorker(queue: queue, adapter: adapter);
    await worker.initialize();

    final firstRun = worker.syncPending();
    await Future<void>.delayed(Duration.zero);
    final overlappingRun = worker.syncPending();
    expect(adapter.appliedIds, ['q-1']);

    adapter.gate!.complete();
    expect(await firstRun, 1);
    expect(await overlappingRun, 1);
    expect(await queue.countByStatus('COMPLETED'), 1);
  });

  test('respects configured batch size', () async {
    await enqueue('q-1');
    await enqueue('q-2');
    final worker = SyncWorker(queue: queue, adapter: adapter, batchSize: 1);
    await worker.initialize();

    expect(await worker.syncPending(), 2);
    expect(await queue.countByStatus('PENDING'), 0);
    expect(await queue.countByStatus('COMPLETED'), 2);
  });

  test('drains successive full batches until the queue is empty', () async {
    for (var i = 1; i <= 5; i++) {
      await enqueue('q-$i');
    }
    final worker = SyncWorker(queue: queue, adapter: adapter, batchSize: 2);
    await worker.initialize();

    expect(await worker.syncPending(), 5);
    expect(adapter.appliedIds, ['q-1', 'q-2', 'q-3', 'q-4', 'q-5']);
    expect(await queue.countByStatus('COMPLETED'), 5);
    expect(await queue.countByStatus('PENDING'), 0);
  });

  test('coalesced trigger is not lost while a batch is running', () async {
    await enqueue('q-1');
    adapter.gate = Completer<void>();
    final worker = SyncWorker(queue: queue, adapter: adapter, batchSize: 1);
    await worker.initialize();

    final firstRun = worker.syncPending();
    await Future<void>.delayed(Duration.zero);
    final overlappingRun = worker.syncPending();
    expect(identical(firstRun, overlappingRun), isFalse);

    await enqueue('q-2');
    adapter.gate!.complete();

    expect(await firstRun, 2);
    expect(await overlappingRun, 2);
    expect(adapter.appliedIds, ['q-1', 'q-2']);
    expect(await queue.countByStatus('COMPLETED'), 2);
  });

  test(
    'stops after a failed batch instead of retrying in a tight loop',
    () async {
      await enqueue('q-fail');
      await enqueue('q-later');
      adapter.failingIds.add('q-fail');
      final worker = SyncWorker(queue: queue, adapter: adapter, batchSize: 1);
      await worker.initialize();

      expect(await worker.syncPending(), 0);
      expect(adapter.appliedIds, ['q-fail']);
      expect(await queue.countByStatus('PENDING'), 2);
    },
  );

  test('rejects invalid batch size', () {
    expect(
      () => SyncWorker(queue: queue, adapter: adapter, batchSize: 0),
      throwsArgumentError,
    );
  });
}

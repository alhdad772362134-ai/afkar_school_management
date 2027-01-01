import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:afkar_school_management/core/database/app_database.dart';
import 'package:afkar_school_management/core/sync/sync_lifecycle_coordinator.dart';
import 'package:afkar_school_management/core/sync/sync_queue_repository.dart';
import 'package:afkar_school_management/core/sync/sync_worker.dart';

class _FakeConnectivity implements SyncConnectivity {
  final bool initialOnline = false;
  final StreamController<bool> _changes = StreamController<bool>.broadcast();

  @override
  Future<bool> get isOnline async => initialOnline;

  @override
  Stream<bool> get onConnectivityChanged => _changes.stream;

  void emit(bool online) => _changes.add(online);

  Future<void> dispose() => _changes.close();
}

class _FakeAdapter implements RemoteSyncAdapter {
  final List<String> appliedIds = [];
  final Completer<void> firstApply = Completer<void>();

  @override
  Future<void> apply(SyncQueueTableData operation) async {
    appliedIds.add(operation.id);
    if (!firstApply.isCompleted) firstApply.complete();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late SyncQueueRepository queue;
  late _FakeAdapter adapter;

  setUp(() {
    database = AppDatabase();
    queue = SyncQueueRepository(database);
    adapter = _FakeAdapter();
  });

  tearDown(() async {
    await database.close();
  });

  Future<void> enqueue(String id) async {
    await database
        .into(database.syncQueueTable)
        .insert(
          SyncQueueTableCompanion.insert(
            id: id,
            targetTable: 'local_organizations',
            recordId: 'record-$id',
            operation: 'INSERT',
            payload: '{"id":"record-$id"}',
            createdAt: Value(DateTime.utc(2026, 1, 1)),
          ),
        );
  }

  test('waits for both connectivity and app resume before syncing', () async {
    await enqueue('q-1');
    final connectivity = _FakeConnectivity();
    final worker = SyncWorker(queue: queue, adapter: adapter);
    final coordinator = SyncLifecycleCoordinator(
      worker: worker,
      connectivity: connectivity,
    );

    await coordinator.start();
    coordinator.didChangeAppLifecycleState(AppLifecycleState.paused);
    connectivity.emit(true);
    await Future<void>.delayed(Duration.zero);

    expect(adapter.appliedIds, isEmpty);

    coordinator.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await adapter.firstApply.future.timeout(const Duration(seconds: 2));

    expect(adapter.appliedIds, ['q-1']);

    // The adapter signals from inside apply(), just before the worker persists
    // the COMPLETED state. Wait for that persistence instead of asserting in
    // the small asynchronous gap between the two operations.
    final completionDeadline = DateTime.now().add(const Duration(seconds: 2));
    while (await queue.countByStatus('COMPLETED') == 0 &&
        DateTime.now().isBefore(completionDeadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(await queue.countByStatus('COMPLETED'), 1);

    await coordinator.dispose();
    await connectivity.dispose();
  });

  test('does not process queued work while offline', () async {
    await enqueue('q-1');
    final connectivity = _FakeConnectivity();
    final worker = SyncWorker(queue: queue, adapter: adapter);
    final coordinator = SyncLifecycleCoordinator(
      worker: worker,
      connectivity: connectivity,
    );

    await coordinator.start();
    await Future<void>.delayed(Duration.zero);

    expect(adapter.appliedIds, isEmpty);
    expect(await queue.countByStatus('PENDING'), 1);

    await coordinator.dispose();
    await connectivity.dispose();
  });
}

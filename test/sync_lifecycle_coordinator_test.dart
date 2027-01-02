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

class _FakeTimer implements Timer {
  _FakeTimer(this.delay, this.callback);

  final Duration delay;
  final void Function() callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() => _active = false;

  void fire() {
    if (!_active) return;
    _active = false;
    callback();
  }
}

class _DelayedInitializeWorker extends SyncWorker {
  _DelayedInitializeWorker({required super.queue, required super.adapter});

  final Completer<void> initialization = Completer<void>();
  int syncCalls = 0;

  @override
  Future<int> initialize() async {
    await initialization.future;
    return 0;
  }

  @override
  Future<int> syncPending() async {
    syncCalls++;
    return 0;
  }
}

class _FakeAdapter implements RemoteSyncAdapter {
  final List<String> appliedIds = [];
  final Completer<void> firstApply = Completer<void>();
  bool failNextApply = false;

  @override
  Future<void> apply(SyncQueueTableData operation) async {
    appliedIds.add(operation.id);
    if (!firstApply.isCompleted) firstApply.complete();
    if (failNextApply) {
      failNextApply = false;
      throw StateError('simulated network interruption');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late SyncQueueRepository queue;
  late _FakeAdapter adapter;
  late DateTime now;

  setUp(() {
    database = AppDatabase();
    now = DateTime.utc(2026, 1, 1);
    queue = SyncQueueRepository(database, clock: () => now);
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

  test(
    'network recovery retries pending work on the next online event',
    () async {
      await enqueue('q-network');
      final connectivity = _FakeConnectivity();
      adapter.failNextApply = true;
      final worker = SyncWorker(queue: queue, adapter: adapter);
      final coordinator = SyncLifecycleCoordinator(
        worker: worker,
        connectivity: connectivity,
      );

      await coordinator.start();
      connectivity.emit(true);
      await adapter.firstApply.future.timeout(const Duration(seconds: 2));

      final retryDeadline = DateTime.now().add(const Duration(seconds: 2));
      SyncQueueTableData? afterFailure;
      while (DateTime.now().isBefore(retryDeadline)) {
        afterFailure = await (database.select(
          database.syncQueueTable,
        )..where((row) => row.id.equals('q-network'))).getSingle();
        if (afterFailure.status == 'PENDING' && afterFailure.retryCount == 1) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(afterFailure?.status, 'PENDING');
      expect(afterFailure?.retryCount, 1);

      // Connectivity recovery must respect the durable five-second backoff.
      now = now.add(const Duration(seconds: 5));
      connectivity.emit(false);
      final cancellationDeadline = DateTime.now().add(
        const Duration(seconds: 2),
      );
      while (timers[0].isActive &&
          DateTime.now().isBefore(cancellationDeadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(timers[0].isActive, isFalse);

      connectivity.emit(true);

      final completionDeadline = DateTime.now().add(const Duration(seconds: 2));
      while (DateTime.now().isBefore(completionDeadline)) {
        if (await queue.countByStatus('COMPLETED') == 1) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(adapter.appliedIds, ['q-network', 'q-network']);
      expect(await queue.countByStatus('COMPLETED'), 1);
      expect(await queue.countByStatus('PENDING'), 0);

      await coordinator.dispose();
      await connectivity.dispose();
    },
  );

  test(
    'does not subscribe or sync if disposed during initialization',
    () async {
      final connectivity = _FakeConnectivity();
      final worker = _DelayedInitializeWorker(queue: queue, adapter: adapter);
      final coordinator = SyncLifecycleCoordinator(
        worker: worker,
        connectivity: connectivity,
      );

      final starting = coordinator.start();
      await Future<void>.delayed(Duration.zero);

      await coordinator.dispose();
      worker.initialization.complete();
      await starting;

      connectivity.emit(true);
      await Future<void>.delayed(Duration.zero);

      expect(worker.syncCalls, 0);

      await connectivity.dispose();
    },
  );

  test(
    'automatically wakes when a durable retry deadline is reached',
    () async {
      now = DateTime.now().toUtc();
      await enqueue('q-timed-retry');
      final connectivity = _FakeConnectivity();
      adapter.failNextApply = true;
      _FakeTimer? scheduledTimer;
      final worker = SyncWorker(queue: queue, adapter: adapter);
      final coordinator = SyncLifecycleCoordinator(
        worker: worker,
        connectivity: connectivity,
        timerFactory: (delay, callback) {
          scheduledTimer = _FakeTimer(delay, callback);
          return scheduledTimer!;
        },
      );

      await coordinator.start();
      connectivity.emit(true);
      await adapter.firstApply.future.timeout(const Duration(seconds: 2));

      final scheduleDeadline = DateTime.now().add(const Duration(seconds: 2));
      while (scheduledTimer == null &&
          DateTime.now().isBefore(scheduleDeadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(scheduledTimer, isNotNull);
      expect(
        scheduledTimer!.delay,
        lessThanOrEqualTo(const Duration(seconds: 5)),
      );
      expect(scheduledTimer!.delay, greaterThan(const Duration(seconds: 4)));
      expect(await queue.countByStatus('PENDING'), 1);

      // Fire the injected timer as if the five-second deadline had elapsed.
      now = now.add(const Duration(seconds: 5));
      scheduledTimer!.fire();

      final completionDeadline = DateTime.now().add(const Duration(seconds: 2));
      while (DateTime.now().isBefore(completionDeadline)) {
        if (await queue.countByStatus('COMPLETED') == 1) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(adapter.appliedIds, ['q-timed-retry', 'q-timed-retry']);
      expect(await queue.countByStatus('COMPLETED'), 1);

      await coordinator.dispose();
      await connectivity.dispose();
    },
  );

  test('cancels and reschedules retry wake-up across connectivity and lifecycle changes', () async {
    now = DateTime.now().toUtc();
    await enqueue('q-cancel-timer');
    final connectivity = _FakeConnectivity();
    adapter.failNextApply = true;
    final timers = <_FakeTimer>[];
    final worker = SyncWorker(queue: queue, adapter: adapter);
    final coordinator = SyncLifecycleCoordinator(
      worker: worker,
      connectivity: connectivity,
      timerFactory: (delay, callback) {
        final timer = _FakeTimer(delay, callback);
        timers.add(timer);
        return timer;
      },
    );

    await coordinator.start();
    connectivity.emit(true);

    final firstTimerDeadline = DateTime.now().add(const Duration(seconds: 2));
    while (timers.isEmpty && DateTime.now().isBefore(firstTimerDeadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(timers, hasLength(1));
    expect(timers.single.isActive, isTrue);

    connectivity.emit(false);
    expect(timers[0].isActive, isFalse);

    connectivity.emit(true);
    final secondTimerDeadline = DateTime.now().add(const Duration(seconds: 2));
    while (timers.length < 2 && DateTime.now().isBefore(secondTimerDeadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(timers, hasLength(2));
    expect(timers[1].isActive, isTrue);

    coordinator.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(timers[1].isActive, isFalse);

    coordinator.didChangeAppLifecycleState(AppLifecycleState.resumed);
    final thirdTimerDeadline = DateTime.now().add(const Duration(seconds: 2));
    while (timers.length < 3 && DateTime.now().isBefore(thirdTimerDeadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(timers, hasLength(3));
    expect(timers[2].isActive, isTrue);

    await coordinator.dispose();
    expect(timers[2].isActive, isFalse);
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

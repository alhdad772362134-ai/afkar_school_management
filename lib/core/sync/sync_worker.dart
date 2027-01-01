import '../database/app_database.dart';
import 'sync_queue_repository.dart';

/// Boundary for applying one queued operation to a remote system.
///
/// Implementations must treat [SyncQueueTableData.id] as an idempotency key.
/// This interface deliberately contains no Supabase dependency so the worker
/// can be tested without network access or hosted infrastructure.
abstract interface class RemoteSyncAdapter {
  Future<void> apply(SyncQueueTableData operation);
}

/// Processes the local outbox sequentially and records each remote outcome.
///
/// Call [initialize] once after the database is ready and before processing.
/// The worker drains successive batches in one run, but stops after a batch
/// containing a remote failure so retryable items are not retried in a tight
/// loop. Application lifecycle/scheduling remains a separate concern.
class SyncWorker {
  SyncWorker({
    required this.queue,
    required this.adapter,
    this.batchSize = 20,
  }) {
    if (batchSize < 1 || batchSize > 100) {
      throw ArgumentError.value(
        batchSize,
        'batchSize',
        'Must be between 1 and 100.',
      );
    }
  }

  final SyncQueueRepository queue;
  final RemoteSyncAdapter adapter;
  final int batchSize;

  bool _initialized = false;
  Future<int>? _activeRun;
  bool _rerunRequested = false;

  /// Recovers claims left by a previous process. Must be called once at startup
  /// before any worker starts processing.
  Future<int> initialize() async {
    if (_initialized) return 0;
    final recovered = await queue.recoverAbandonedClaims();
    _initialized = true;
    return recovered;
  }

  /// Drains pending work in batches and returns the number successfully applied.
  ///
  /// Concurrent calls are coalesced into the active run and request another
  /// queue check. This closes the lost-wakeup window where a connectivity or
  /// lifecycle event arrives while a batch is still being processed.
  Future<int> syncPending() {
    if (!_initialized) {
      throw StateError('SyncWorker.initialize() must be called first.');
    }

    final activeRun = _activeRun;
    if (activeRun != null) {
      _rerunRequested = true;
      return activeRun;
    }

    final run = _drainPending();
    _activeRun = run;
    return run.whenComplete(() {
      if (identical(_activeRun, run)) _activeRun = null;
    });
  }

  Future<int> _drainPending() async {
    var completed = 0;

    while (true) {
      _rerunRequested = false;
      final items = await queue.claimPending(limit: batchSize);

      if (items.isEmpty) {
        if (_rerunRequested) continue;
        return completed;
      }

      var batchHadRemoteFailure = false;
      String? persistenceFailure;

      for (final item in items) {
        try {
          await adapter.apply(item);
        } catch (error) {
          batchHadRemoteFailure = true;
          try {
            await queue.markFailed(item.id, error.toString());
          } catch (recordError) {
            persistenceFailure ??=
                'Could not record remote failure for ${item.id}: $recordError';
          }
          continue;
        }

        try {
          await queue.markCompleted(item.id);
          completed++;
        } catch (error) {
          persistenceFailure ??=
              'Remote operation ${item.id} succeeded, but its queue outcome '
              'could not be recorded: $error';
        }
      }

      if (persistenceFailure != null) {
        throw StateError(persistenceFailure);
      }

      // Do not immediately reclaim retryable failures. A later connectivity,
      // lifecycle, or explicit trigger can start the next attempt.
      if (batchHadRemoteFailure) return completed;

      // A full batch may have more work behind it. Always perform another
      // claim; the empty-queue check also closes enqueue-vs-drain races.
    }
  }
}

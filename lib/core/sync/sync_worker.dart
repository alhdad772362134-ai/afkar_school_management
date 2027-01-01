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
/// The worker intentionally does not schedule timers or background tasks;
/// application lifecycle/scheduling can be wired separately.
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
  bool _isRunning = false;

  /// Recovers claims left by a previous process. Must be called once at startup
  /// before any worker starts processing this database.
  Future<int> initialize() async {
    if (_initialized) return 0;
    final recovered = await queue.recoverAbandonedClaims();
    _initialized = true;
    return recovered;
  }

  /// Processes one batch. Returns the number of successfully applied items.
  ///
  /// Adapter failures are recorded using the queue retry policy. Failures
  /// while persisting an outcome are kept distinct from remote failures:
  /// they are reported after the rest of the claimed batch has been handled,
  /// and are never incorrectly converted into another remote retry.
  Future<int> syncPending() async {
    if (!_initialized) {
      throw StateError('SyncWorker.initialize() must be called first.');
    }
    if (_isRunning) return 0;

    _isRunning = true;
    try {
      final items = await queue.claimPending(limit: batchSize);
      var completed = 0;
      String? persistenceFailure;

      for (final item in items) {
        try {
          await adapter.apply(item);
        } catch (error) {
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
      return completed;
    } finally {
      _isRunning = false;
    }
  }
}

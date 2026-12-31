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
    required SyncQueueRepository queue,
    required RemoteSyncAdapter adapter,
    this.batchSize = 20,
  }) : _queue = queue,
       _adapter = adapter {
    if (batchSize < 1 || batchSize > 100) {
      throw ArgumentError.value(
        batchSize,
        'batchSize',
        'Must be between 1 and 100.',
      );
    }
  }

  final SyncQueueRepository _queue;
  final RemoteSyncAdapter _adapter;
  final int batchSize;

  bool _initialized = false;
  bool _isRunning = false;

  /// Recovers claims left by a previous process. Must be called once at startup
  /// before any worker starts processing this database.
  Future<int> initialize() async {
    if (_initialized) return 0;
    final recovered = await _queue.recoverAbandonedClaims();
    _initialized = true;
    return recovered;
  }

  /// Processes one batch. Returns the number of successfully applied items.
  ///
  /// Remote failures are persisted through the queue retry policy and do not
  /// prevent later items in the claimed batch from being attempted.
  Future<int> syncPending() async {
    if (!_initialized) {
      throw StateError('SyncWorker.initialize() must be called first.');
    }
    if (_isRunning) return 0;

    _isRunning = true;
    try {
      final items = await _queue.claimPending(limit: batchSize);
      var completed = 0;

      for (final item in items) {
        try {
          await _adapter.apply(item);
          await _queue.markCompleted(item.id);
          completed++;
        } catch (error) {
          await _queue.markFailed(item.id, error.toString());
        }
      }

      return completed;
    } finally {
      _isRunning = false;
    }
  }
}

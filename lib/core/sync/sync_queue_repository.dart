import 'package:drift/drift.dart';

import '../database/app_database.dart';

/// Coordinates local sync work only. It never contacts Supabase.
///
/// A worker must claim an item before sending it and mark the result after the
/// remote operation has completed. Remote writes should use the queue item's
/// stable [SyncQueueTableData.id] as an idempotency key where supported.
class SyncQueueRepository {
  SyncQueueRepository(
    this._database, {
    DateTime Function()? clock,
    this.baseRetryDelay = const Duration(seconds: 5),
    this.maxRetryDelay = const Duration(hours: 1),
  }) : _clock = clock ?? DateTime.now {
    if (baseRetryDelay.inMilliseconds < 1) {
      throw ArgumentError.value(baseRetryDelay, 'baseRetryDelay');
    }
    if (maxRetryDelay < baseRetryDelay) {
      throw ArgumentError.value(maxRetryDelay, 'maxRetryDelay');
    }
  }

  final AppDatabase _database;
  final DateTime Function() _clock;
  final Duration baseRetryDelay;
  final Duration maxRetryDelay;

  /// Recovers claims abandoned when the previous application process stopped.
  ///
  /// This must run exactly once during startup, after opening/migrating the
  /// database and before creating the single sync worker. It is not a lease
  /// mechanism and must never run while a worker may still be processing items.
  /// The original queue ID, payload, operation, creation time, and retry count
  /// are preserved so a replay uses the same idempotency key.
  Future<int> recoverAbandonedClaims() {
    return _database.transaction(() {
      return (_database.update(
        _database.syncQueueTable,
      )..where((row) => row.status.equals('SYNCING'))).write(
        const SyncQueueTableCompanion(
          status: Value('PENDING'),
          errorMessage: Value(
            'Recovered abandoned claim after the previous process stopped.',
          ),
        ),
      );
    });
  }

  /// Atomically claims due pending items in creation order.
  ///
  /// Retry timestamps live in a local side table and survive app restarts.
  Future<List<SyncQueueTableData>> claimPending({int limit = 20}) async {
    if (limit < 1 || limit > 100) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 100.');
    }

    return _database.transaction(() async {
      final now = _clock().toUtc();
      final candidateRows = await _database
          .customSelect(
            '''
            SELECT queue.id
            FROM sync_queue_table AS queue
            LEFT JOIN sync_queue_retry_schedule AS retry
              ON retry.queue_id = queue.id
            WHERE queue.status = 'PENDING'
              AND (retry.next_attempt_at IS NULL OR retry.next_attempt_at <= ?)
            ORDER BY queue.created_at ASC
            LIMIT ?
            ''',
            variables: [
              Variable<int>(now.millisecondsSinceEpoch),
              Variable<int>(limit),
            ],
          )
          .get();
      final ids = candidateRows
          .map((row) => row.read<String>('id'))
          .toList(growable: false);

      if (ids.isEmpty) return <SyncQueueTableData>[];

      await (_database.update(
        _database.syncQueueTable,
      )..where((row) => row.id.isIn(ids) & row.status.equals('PENDING'))).write(
        const SyncQueueTableCompanion(
          status: Value('SYNCING'),
          errorMessage: Value(null),
        ),
      );

      return (_database.select(_database.syncQueueTable)
            ..where((row) => row.id.isIn(ids) & row.status.equals('SYNCING'))
            ..orderBy([
              (row) => OrderingTerm(
                expression: row.createdAt,
                mode: OrderingMode.asc,
              ),
            ]))
          .get();
    });
  }

  Future<void> markCompleted(String id) async {
    await _database.transaction(() async {
      final changed =
          await (_database.update(_database.syncQueueTable)..where(
                (row) => row.id.equals(id) & row.status.equals('SYNCING'),
              ))
              .write(
                const SyncQueueTableCompanion(
                  status: Value('COMPLETED'),
                  errorMessage: Value(null),
                ),
              );

      if (changed != 1) {
        throw StateError('Queue item $id is not currently being processed.');
      }

      await _database.customStatement(
        'DELETE FROM sync_queue_retry_schedule WHERE queue_id = ?',
        [id],
      );
    });
  }

  /// Records a failed attempt and schedules capped exponential backoff.
  ///
  /// Delays are base * 2^(retryCount - 1), capped at [maxRetryDelay]. Items
  /// reaching maxRetries become FAILED and are not scheduled again.
  Future<void> markFailed(String id, String message) async {
    await _database.transaction(() async {
      final item =
          await (_database.select(_database.syncQueueTable)..where(
                (row) => row.id.equals(id) & row.status.equals('SYNCING'),
              ))
              .getSingleOrNull();

      if (item == null) {
        throw StateError('Queue item $id is not currently being processed.');
      }

      final nextRetryCount = item.retryCount + 1;
      final isExhausted = nextRetryCount >= item.maxRetries;
      final nextStatus = isExhausted ? 'FAILED' : 'PENDING';

      await (_database.update(_database.syncQueueTable)
            ..where((row) => row.id.equals(id) & row.status.equals('SYNCING')))
          .write(
            SyncQueueTableCompanion(
              retryCount: Value(nextRetryCount),
              status: Value(nextStatus),
              errorMessage: Value(message),
            ),
          );

      if (isExhausted) {
        await _database.customStatement(
          'DELETE FROM sync_queue_retry_schedule WHERE queue_id = ?',
          [id],
        );
      } else {
        final delay = _retryDelay(nextRetryCount);
        final nextAttemptAt = _clock().toUtc().add(delay);
        await _database.customStatement(
          '''
          INSERT INTO sync_queue_retry_schedule (queue_id, next_attempt_at)
          VALUES (?, ?)
          ON CONFLICT(queue_id) DO UPDATE
            SET next_attempt_at = excluded.next_attempt_at
          ''',
          [id, nextAttemptAt.millisecondsSinceEpoch],
        );
      }
    });
  }

  Duration _retryDelay(int retryCount) {
    var milliseconds = baseRetryDelay.inMilliseconds;
    final maximum = maxRetryDelay.inMilliseconds;
    for (var attempt = 1; attempt < retryCount; attempt++) {
      if (milliseconds >= maximum / 2) return maxRetryDelay;
      milliseconds *= 2;
    }
    return Duration(
      milliseconds: milliseconds > maximum ? maximum : milliseconds,
    );
  }


  /// Returns the earliest persisted retry deadline for pending queue items.
  ///
  /// The lifecycle coordinator uses this to schedule an in-process wake-up.
  /// The durable timestamp remains authoritative across process restarts.
  Future<DateTime?> nextRetryAt() async {
    final row = await _database.customSelect('''
      SELECT MIN(retry.next_attempt_at) AS next_attempt_at
      FROM sync_queue_table AS queue
      INNER JOIN sync_queue_retry_schedule AS retry
        ON retry.queue_id = queue.id
      WHERE queue.status = 'PENDING'
    ''').getSingle();
    final timestamp = row.read<int?>('next_attempt_at');
    if (timestamp == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true);
  }

  Future<int> countByStatus(String status) {
    final count = _database.syncQueueTable.id.count();
    final query = _database.selectOnly(_database.syncQueueTable)
      ..addColumns([count])
      ..where(_database.syncQueueTable.status.equals(status));
    return query.map((row) => row.read(count) ?? 0).getSingle();
  }
}

import 'package:drift/drift.dart';

import '../database/app_database.dart';

/// Coordinates local sync work only. It never contacts Supabase.
///
/// A worker must claim an item before sending it and mark the result after the
/// remote operation has completed. Remote writes should use the queue item's
/// stable [SyncQueueTableData.id] as an idempotency key where supported.
class SyncQueueRepository {
  SyncQueueRepository(this._database);

  final AppDatabase _database;

  /// Recovers claims abandoned when the previous application process stopped.
  ///
  /// This must run exactly once during startup, after opening/migrating the
  /// database and before creating the single sync worker. It is not a lease
  /// mechanism and must never run while a worker may still be processing items.
  /// The original queue ID, payload, operation, creation time, and retry count
  /// are preserved so a replay uses the same idempotency key.
  Future<int> recoverAbandonedClaims() {
    return _database.transaction(() {
      return (_database.update(_database.syncQueueTable)
            ..where((row) => row.status.equals('SYNCING')))
          .write(
            const SyncQueueTableCompanion(
              status: Value('PENDING'),
              errorMessage: Value(
                'Recovered abandoned claim after the previous process stopped.',
              ),
            ),
          );
    });
  }

  /// Atomically claims the oldest pending items so two local workers do not
  /// process the same queue entries at the same time.
  Future<List<SyncQueueTableData>> claimPending({int limit = 20}) async {
    if (limit < 1 || limit > 100) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 100.');
    }

    return _database.transaction(() async {
      final candidates =
          await (_database.select(_database.syncQueueTable)
                ..where((row) => row.status.equals('PENDING'))
                ..orderBy([
                  (row) => OrderingTerm(
                    expression: row.createdAt,
                    mode: OrderingMode.asc,
                  ),
                ])
                ..limit(limit))
              .get();

      if (candidates.isEmpty) return <SyncQueueTableData>[];

      final ids = candidates.map((item) => item.id).toList(growable: false);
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
    final changed =
        await (_database.update(
              _database.syncQueueTable,
            )..where((row) => row.id.equals(id) & row.status.equals('SYNCING')))
            .write(
              SyncQueueTableCompanion(
                status: const Value('COMPLETED'),
                errorMessage: const Value(null),
              ),
            );

    if (changed != 1) {
      throw StateError('Queue item $id is not currently being processed.');
    }
  }

  /// Records a failed attempt. Items are returned to PENDING until their
  /// configured retry limit is reached, then moved to FAILED for inspection.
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
      final nextStatus = nextRetryCount >= item.maxRetries
          ? 'FAILED'
          : 'PENDING';

      await (_database.update(_database.syncQueueTable)
            ..where((row) => row.id.equals(id) & row.status.equals('SYNCING')))
          .write(
            SyncQueueTableCompanion(
              retryCount: Value(nextRetryCount),
              status: Value(nextStatus),
              errorMessage: Value(message),
            ),
          );
    });
  }

  Future<int> countByStatus(String status) {
    final count = _database.syncQueueTable.id.count();
    final query = _database.selectOnly(_database.syncQueueTable)
      ..addColumns([count])
      ..where(_database.syncQueueTable.status.equals(status));
    return query.map((row) => row.read(count) ?? 0).getSingle();
  }
}

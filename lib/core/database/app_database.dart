import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'connection/unsupported.dart'
    if (dart.library.io) 'connection/native.dart'
    if (dart.library.html) 'connection/web.dart'
    as conn;

part 'app_database.g.dart';

class LocalOrganizations extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get code => text()();
  TextColumn get settings => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

class LocalBranches extends Table {
  TextColumn get id => text()();
  TextColumn get organizationId => text()();
  TextColumn get name => text()();
  TextColumn get code => text()();
  TextColumn get address => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

class SyncQueueTable extends Table {
  TextColumn get id => text()();
  TextColumn get targetTable => text()();
  TextColumn get recordId => text()();
  TextColumn get operation => text()(); // INSERT, UPDATE, DELETE
  TextColumn get payload => text()(); // JSON string
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  IntColumn get maxRetries => integer().withDefault(const Constant(5))();
  TextColumn get status => text().withDefault(
    const Constant('PENDING'),
  )(); // PENDING, SYNCING, COMPLETED, FAILED
  TextColumn get errorMessage => text().nullable()();
  DateTimeColumn get createdAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(tables: [LocalOrganizations, LocalBranches, SyncQueueTable])
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(conn.openConnection());

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      await migrator.createAll();
      await _createSyncRetrySchedule();
    },
    onUpgrade: (migrator, from, to) async {
      if (from < 2) {
        await _createSyncRetrySchedule();
      }
    },
  );

  /// Local-only durable retry metadata, separate from the generated queue model.
  Future<void> _createSyncRetrySchedule() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS sync_queue_retry_schedule (
        queue_id TEXT PRIMARY KEY NOT NULL,
        next_attempt_at INTEGER NOT NULL
      )
    ''');
  }

  /// Atomic transaction combining local database write and sync queue insertion.
  /// Rolls back both if any error occurs.
  Future<void> performOperationWithSync({
    required String tableName,
    required String recordId,
    required String operation,
    required String payload,
    required Future<void> Function() dbAction,
  }) async {
    const uuid = Uuid();
    await transaction(() async {
      // 1. Execute local database mutation
      await dbAction();

      // 2. Queue sync operation atomically in local drift database
      await into(syncQueueTable).insert(
        SyncQueueTableCompanion.insert(
          id: uuid.v4(),
          targetTable: tableName,
          recordId: recordId,
          operation: operation,
          payload: payload,
          retryCount: const Value(0),
          maxRetries: const Value(5),
          status: const Value('PENDING'),
          createdAt: Value(DateTime.now()),
        ),
      );
    });
  }
}

// Riverpod Provider for AppDatabase with proper lifecycle disposal
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() {
    db.close();
  });
  return db;
});

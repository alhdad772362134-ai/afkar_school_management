import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'dart:io';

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
  TextColumn get status => text().withDefault(const Constant('PENDING'))(); // PENDING, SYNCING, COMPLETED, FAILED
  TextColumn get errorMessage => text().nullable()();
  DateTimeColumn get createdAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(tables: [LocalOrganizations, LocalBranches, SyncQueueTable])
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(_openConnection());

  @override
  int get schemaVersion => 1;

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

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    // Check if running in test environment
    final isTest = Platform.environment.containsKey('FLUTTER_TEST') ||
        Platform.executable.contains('test');

    if (isTest) {
      return NativeDatabase.memory();
    }

    // Production / Normal run: strictly enforce local file storage
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'afkar_school.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}

// Riverpod Provider for AppDatabase with proper lifecycle disposal
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() {
    db.close();
  });
  return db;
});

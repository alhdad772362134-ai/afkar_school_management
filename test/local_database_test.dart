import 'package:flutter_test/flutter_test.dart';
import 'package:afkar_school_management/core/database/app_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase database;

  setUp(() {
    database = AppDatabase();
  });

  tearDown(() async {
    await database.close();
  });

  test('Drift atomic transaction and local sync queue test', () async {
    // Perform operation with sync inside atomic transaction
    await database.performOperationWithSync(
      tableName: 'local_organizations',
      recordId: 'org-uuid-123',
      operation: 'INSERT',
      payload: '{"name": "Test School"}',
      dbAction: () async {
        await database.into(database.localOrganizations).insert(
              LocalOrganizationsCompanion.insert(
                id: 'org-uuid-123',
                name: 'Test School',
                code: 'SCH-01',
              ),
            );
      },
    );

    // Verify local organization was inserted
    final orgs = await database.select(database.localOrganizations).get();
    expect(orgs.length, 1);
    expect(orgs.first.name, 'Test School');

    // Verify sync queue item was inserted atomically
    final queueItems = await database.select(database.syncQueueTable).get();
    expect(queueItems.length, 1);
    expect(queueItems.first.targetTable, 'local_organizations');
    expect(queueItems.first.status, 'PENDING');
  });
}

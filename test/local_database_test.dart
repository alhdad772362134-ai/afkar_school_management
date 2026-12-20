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

  test('Drift atomic transaction and local sync queue success test', () async {
    await database.performOperationWithSync(
      tableName: 'local_organizations',
      recordId: 'org-uuid-123',
      operation: 'INSERT',
      payload: '{"name": "Test School"}',
      dbAction: () async {
        await database
            .into(database.localOrganizations)
            .insert(
              LocalOrganizationsCompanion.insert(
                id: 'org-uuid-123',
                name: 'Test School',
                code: 'SCH-01',
              ),
            );
      },
    );

    final orgs = await database.select(database.localOrganizations).get();
    expect(orgs.length, 1);
    expect(orgs.first.name, 'Test School');

    final queueItems = await database.select(database.syncQueueTable).get();
    expect(queueItems.length, 1);
    expect(queueItems.first.targetTable, 'local_organizations');
    expect(queueItems.first.status, 'PENDING');
  });

  test('Drift atomic transaction rollback test on dbAction failure', () async {
    bool exceptionThrown = false;

    try {
      await database.performOperationWithSync(
        tableName: 'local_organizations',
        recordId: 'org-uuid-fail',
        operation: 'INSERT',
        payload: '{"name": "Fail School"}',
        dbAction: () async {
          await database
              .into(database.localOrganizations)
              .insert(
                LocalOrganizationsCompanion.insert(
                  id: 'org-uuid-fail',
                  name: 'Fail School',
                  code: 'SCH-FAIL',
                ),
              );
          throw Exception('Simulated DB failure');
        },
      );
    } catch (e) {
      exceptionThrown = true;
    }

    expect(exceptionThrown, isTrue);

    // Verify local organization was rolled back
    final orgs = await database.select(database.localOrganizations).get();
    expect(orgs.length, 0);

    // Verify sync queue item was rolled back
    final queueItems = await database.select(database.syncQueueTable).get();
    expect(queueItems.length, 0);
  });
}

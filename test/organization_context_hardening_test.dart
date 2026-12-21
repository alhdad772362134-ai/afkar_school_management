// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:afkar_school_management/features/auth/data/auth_repository.dart';
import 'package:afkar_school_management/features/dashboard/data/organization_context_repository.dart';
import 'package:afkar_school_management/features/dashboard/presentation/organization_context_screen.dart';

void main() {
  test('active context is valid only for its owning authenticated user', () {
    const branch = OrganizationBranch(id: 'branch-1', name: 'Main', code: 'M');
    const membership = MembershipContext(
      membershipId: 'membership-1',
      organizationId: 'organization-1',
      organizationName: 'School',
      organizationCode: 'SCH',
      branchId: 'branch-1',
      roleName: 'Admin',
      branches: [branch],
      permissions: [],
    );
    const context = ActiveSchoolContext(
      userId: 'user-a',
      membership: membership,
      branch: branch,
    );

    expect(isActiveSchoolContextForUser(context, 'user-a'), isTrue);
    expect(isActiveSchoolContextForUser(context, 'user-b'), isFalse);
    expect(isActiveSchoolContextForUser(context, null), isFalse);
    expect(isActiveSchoolContextForUser(null, 'user-a'), isFalse);
  });

  testWidgets('inactive organization membership never shows first setup form', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUserIdProvider.overrideWith((ref) => 'user-a'),
          organizationContextProvider.overrideWith(
            (ref) async => const OrganizationContextData(
              fullName: 'User',
              email: 'user@example.test',
              memberships: [],
              hasActiveMemberships: true,
            ),
          ),
        ],
        child: const MaterialApp(home: OrganizationContextScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('لا توجد مؤسسة نشطة متاحة'), findsOneWidget);
    expect(find.text('تهيئة المؤسسة الأولى'), findsNothing);
  });

  testWidgets('role grants are labelled as assigned permissions', (
    tester,
  ) async {
    const branch = OrganizationBranch(id: 'branch-1', name: 'Main', code: 'M');
    const membership = MembershipContext(
      membershipId: 'membership-1',
      organizationId: 'organization-1',
      organizationName: 'School',
      organizationCode: 'SCH',
      branchId: 'branch-1',
      roleName: 'Admin',
      branches: [branch],
      permissions: [
        {'code': 'students.view', 'name': 'عرض الطلاب', 'module': 'students'},
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUserIdProvider.overrideWith((ref) => 'user-a'),
          organizationContextProvider.overrideWith(
            (ref) async => const OrganizationContextData(
              fullName: 'User',
              email: 'user@example.test',
              memberships: [membership],
              hasActiveMemberships: true,
            ),
          ),
        ],
        child: const MaterialApp(home: OrganizationContextScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('الصلاحيات المسندة للدور'), findsOneWidget);
    expect(find.text('الصلاحيات الفعلية للدور'), findsNothing);
  });

  testWidgets('entering context selection clears the previous active context', (
    tester,
  ) async {
    const branch = OrganizationBranch(id: 'branch-1', name: 'Main', code: 'M');
    const membership = MembershipContext(
      membershipId: 'membership-1',
      organizationId: 'organization-1',
      organizationName: 'School',
      organizationCode: 'SCH',
      branchId: 'branch-1',
      roleName: 'Admin',
      branches: [branch],
      permissions: [],
    );
    const staleContext = ActiveSchoolContext(
      userId: 'user-a',
      membership: membership,
      branch: branch,
    );
    final container = ProviderContainer(
      overrides: [
        currentUserIdProvider.overrideWith((ref) => 'user-a'),
        activeSchoolContextProvider.overrideWith((ref) => staleContext),
        organizationContextProvider.overrideWith(
          (ref) async => const OrganizationContextData(
            fullName: 'User',
            email: 'user@example.test',
            memberships: [membership],
            hasActiveMemberships: true,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: OrganizationContextScreen()),
      ),
    );

    expect(container.read(activeSchoolContextProvider), isNull);
    await tester.pumpAndSettle();
    expect(find.text('اختيار المؤسسة والفرع'), findsOneWidget);
  });
}

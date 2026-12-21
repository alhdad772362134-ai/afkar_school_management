// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:afkar_school_management/features/auth/data/auth_repository.dart';
import 'package:afkar_school_management/features/dashboard/data/organization_context_repository.dart';
import 'package:afkar_school_management/features/dashboard/presentation/organization_context_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'initial setup explains database allowlist, not a local allowlist',
    (tester) async {
      const data = OrganizationContextData(
        fullName: 'Test User',
        email: 'test@example.test',
        memberships: [],
        hasActiveMemberships: false,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserIdProvider.overrideWith((ref) => 'user-a'),
            organizationContextProvider.overrideWith((ref) async => data),
          ],
          child: const MaterialApp(home: OrganizationContextScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('تهيئة المؤسسة الأولى'), findsOneWidget);
      expect(
        find.textContaining('قائمة السماح المعتمدة في قاعدة البيانات'),
        findsOneWidget,
      );
      expect(find.textContaining('قائمة السماح المحلية'), findsNothing);
    },
  );

  testWidgets(
    'membership with available branches requires explicit branch selection',
    (tester) async {
      const branch = OrganizationBranch(
        id: 'branch-1',
        name: 'فرع صنعاء',
        code: 'SNA',
      );
      const membership = MembershipContext(
        membershipId: 'membership-1',
        organizationId: 'organization-1',
        organizationName: 'مدارس أفكار',
        organizationCode: 'AFKAR',
        branchId: null,
        roleName: 'مدير المؤسسة',
        branches: [branch],
        permissions: [],
      );
      const data = OrganizationContextData(
        fullName: 'Test User',
        email: 'test@example.test',
        memberships: [membership],
        hasActiveMemberships: true,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserIdProvider.overrideWith((ref) => 'user-a'),
            organizationContextProvider.overrideWith((ref) async => data),
          ],
          child: const MaterialApp(home: OrganizationContextScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('مدارس أفكار — مدير المؤسسة'), findsOneWidget);

      final openDashboard = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'فتح لوحة التحكم'),
      );
      expect(openDashboard.onPressed, isNull);

      await tester.tap(find.byType(DropdownButtonFormField<String>).at(1));
      await tester.pumpAndSettle();
      expect(find.text('فرع صنعاء (SNA)'), findsOneWidget);
      await tester.tap(find.text('فرع صنعاء (SNA)').last);
      await tester.pumpAndSettle();

      final enabledDashboard = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'فتح لوحة التحكم'),
      );
      expect(enabledDashboard.onPressed, isNotNull);
    },
  );

  testWidgets('switching memberships applies the membership branch scope', (
    tester,
  ) async {
    const allBranches = [
      OrganizationBranch(id: 'branch-a', name: 'فرع أ', code: 'A'),
      OrganizationBranch(id: 'branch-b', name: 'فرع ب', code: 'B'),
    ];
    const scopedBranch = OrganizationBranch(
      id: 'branch-c',
      name: 'فرع ج',
      code: 'C',
    );
    const allBranchesMembership = MembershipContext(
      membershipId: 'membership-a',
      organizationId: 'organization-a',
      organizationName: 'المؤسسة الأولى',
      organizationCode: 'ORG-A',
      branchId: null,
      roleName: 'مدير',
      branches: allBranches,
      permissions: [],
    );
    const scopedMembership = MembershipContext(
      membershipId: 'membership-b',
      organizationId: 'organization-b',
      organizationName: 'المؤسسة الثانية',
      organizationCode: 'ORG-B',
      branchId: 'branch-c',
      roleName: 'مدير فرع',
      branches: [scopedBranch],
      permissions: [],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUserIdProvider.overrideWith((ref) => 'user-a'),
          organizationContextProvider.overrideWith(
            (ref) async => const OrganizationContextData(
              fullName: 'Test User',
              email: 'test@example.test',
              memberships: [allBranchesMembership, scopedMembership],
              hasActiveMemberships: true,
            ),
          ),
        ],
        child: const MaterialApp(home: OrganizationContextScreen()),
      ),
    );
    await tester.pumpAndSettle();

    final membershipDropdown = find
        .byType(DropdownButtonFormField<String>)
        .at(0);
    await tester.tap(membershipDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('المؤسسة الثانية — مدير فرع').last);
    await tester.pumpAndSettle();

    final branchDropdown = tester.widget<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>).at(1),
    );
    expect(branchDropdown.initialValue, 'branch-c');
    expect(find.text('فرع ج (C)'), findsOneWidget);
  });
}

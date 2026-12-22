import 'package:flutter_test/flutter_test.dart';

import 'package:afkar_school_management/features/dashboard/data/organization_context_repository.dart';
import 'package:afkar_school_management/features/dashboard/presentation/dashboard_screen.dart';
import 'package:afkar_school_management/features/dashboard/presentation/organization_context_screen.dart';

void main() {
  const branch = OrganizationBranch(
    id: 'branch-1',
    name: 'Main',
    code: 'MAIN',
  );
  const membership = MembershipContext(
    membershipId: 'membership-1',
    organizationId: 'organization-1',
    organizationName: 'School',
    organizationCode: 'SCH',
    branchId: null,
    roleName: 'Teacher',
    branches: [branch],
    permissions: [
      {
        'code': 'students.view',
        'name': 'View students',
        'module': 'students',
      },
    ],
  );
  const current = ActiveSchoolContext(
    userId: 'user-a',
    membership: membership,
    branch: branch,
  );

  test('reconciles a still-active membership and refreshes permissions', () {
    const refreshedMembership = MembershipContext(
      membershipId: 'membership-1',
      organizationId: 'organization-1',
      organizationName: 'School',
      organizationCode: 'SCH',
      branchId: null,
      roleName: 'Administrator',
      branches: [
        OrganizationBranch(
          id: 'branch-1',
          name: 'Main branch',
          code: 'MAIN',
        ),
      ],
      permissions: [
        {
          'code': 'students.manage',
          'name': 'Manage students',
          'module': 'students',
        },
      ],
    );

    final result = reconcileActiveSchoolContext(current, refreshedMembership);

    expect(result, isNotNull);
    expect(result!.membership.roleName, 'Administrator');
    expect(result.membership.permissions.single['code'], 'students.manage');
    expect(result.branch.name, 'Main branch');
  });

  test('invalidates context when membership has been revoked', () {
    expect(reconcileActiveSchoolContext(current, null), isNull);
  });

  test('invalidates context when selected branch is no longer available', () {
    const refreshedMembership = MembershipContext(
      membershipId: 'membership-1',
      organizationId: 'organization-1',
      organizationName: 'School',
      organizationCode: 'SCH',
      branchId: null,
      roleName: 'Teacher',
      branches: [],
      permissions: [],
    );

    expect(reconcileActiveSchoolContext(current, refreshedMembership), isNull);
  });

  test('invalidates context when returned membership identity differs', () {
    const otherMembership = MembershipContext(
      membershipId: 'membership-2',
      organizationId: 'organization-1',
      organizationName: 'School',
      organizationCode: 'SCH',
      branchId: null,
      roleName: 'Teacher',
      branches: [branch],
      permissions: [],
    );

    expect(reconcileActiveSchoolContext(current, otherMembership), isNull);
  });
}

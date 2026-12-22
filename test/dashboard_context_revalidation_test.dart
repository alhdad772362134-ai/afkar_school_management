import 'package:flutter_test/flutter_test.dart';

import 'package:afkar_school_management/features/dashboard/data/organization_context_repository.dart';
import 'package:afkar_school_management/features/dashboard/presentation/dashboard_screen.dart';
import 'package:afkar_school_management/features/dashboard/presentation/organization_context_screen.dart';

void main() {
  const branch = OrganizationBranch(id: 'branch-1', name: 'Main', code: 'MAIN');
  const membership = MembershipContext(
    membershipId: 'membership-1',
    organizationId: 'organization-1',
    organizationName: 'School',
    organizationCode: 'SCH',
    branchId: null,
    roleName: 'Teacher',
    branches: [branch],
    permissions: [
      {'code': 'students.view', 'name': 'View students', 'module': 'students'},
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
        OrganizationBranch(id: 'branch-1', name: 'Main branch', code: 'MAIN'),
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

  test(
    'accepts a response only while the same user and context remain active',
    () {
      expect(
        isSameActiveSchoolContextSnapshot(
          expected: current,
          actual: current,
          expectedUserId: 'user-a',
          actualUserId: 'user-a',
        ),
        isTrue,
      );
    },
  );

  test('rejects a stale response after the active user changes', () {
    const otherUserContext = ActiveSchoolContext(
      userId: 'user-b',
      membership: membership,
      branch: branch,
    );

    expect(
      isSameActiveSchoolContextSnapshot(
        expected: current,
        actual: otherUserContext,
        expectedUserId: 'user-a',
        actualUserId: 'user-b',
      ),
      isFalse,
    );
  });

  test('rejects a stale response after membership or branch changes', () {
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
    const changedMembershipContext = ActiveSchoolContext(
      userId: 'user-a',
      membership: otherMembership,
      branch: branch,
    );
    const otherBranch = OrganizationBranch(
      id: 'branch-2',
      name: 'Secondary',
      code: 'SEC',
    );
    const changedBranchContext = ActiveSchoolContext(
      userId: 'user-a',
      membership: membership,
      branch: otherBranch,
    );

    expect(
      isSameActiveSchoolContextSnapshot(
        expected: current,
        actual: changedMembershipContext,
        expectedUserId: 'user-a',
        actualUserId: 'user-a',
      ),
      isFalse,
    );
    expect(
      isSameActiveSchoolContextSnapshot(
        expected: current,
        actual: changedBranchContext,
        expectedUserId: 'user-a',
        actualUserId: 'user-a',
      ),
      isFalse,
    );
  });
}

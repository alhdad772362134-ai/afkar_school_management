import 'package:flutter_test/flutter_test.dart';

import 'package:afkar_school_management/core/router/app_router.dart';
import 'package:afkar_school_management/features/dashboard/data/organization_context_repository.dart';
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
    branchId: 'branch-1',
    roleName: 'Admin',
    branches: [branch],
    permissions: [],
  );
  const userAContext = ActiveSchoolContext(
    userId: 'user-a',
    membership: membership,
    branch: branch,
  );

  group('resolveAuthRedirect', () {
    test('sends unauthenticated users to login', () {
      expect(
        resolveAuthRedirect(
          isLoggedIn: false,
          path: '/',
          activeContext: userAContext,
          userId: 'user-a',
        ),
        '/login',
      );
    });

    test('sends authenticated users away from login to context selection', () {
      expect(
        resolveAuthRedirect(
          isLoggedIn: true,
          path: '/login',
          activeContext: null,
          userId: 'user-a',
        ),
        '/context',
      );
    });

    test('prevents dashboard access without a selected context', () {
      expect(
        resolveAuthRedirect(
          isLoggedIn: true,
          path: '/',
          activeContext: null,
          userId: 'user-a',
        ),
        '/context',
      );
    });

    test('rejects a context belonging to a different signed-in user', () {
      expect(
        resolveAuthRedirect(
          isLoggedIn: true,
          path: '/',
          activeContext: userAContext,
          userId: 'user-b',
        ),
        '/context',
      );
    });

    test('allows dashboard access with the current users context', () {
      expect(
        resolveAuthRedirect(
          isLoggedIn: true,
          path: '/',
          activeContext: userAContext,
          userId: 'user-a',
        ),
        isNull,
      );
    });

    test('allows authenticated users to open context selection', () {
      expect(
        resolveAuthRedirect(
          isLoggedIn: true,
          path: '/context',
          activeContext: null,
          userId: 'user-a',
        ),
        isNull,
      );
    });
  });
}

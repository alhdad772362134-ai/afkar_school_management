// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:afkar_school_management/core/router/app_router.dart';
import 'package:afkar_school_management/features/auth/data/auth_repository.dart';
import 'package:afkar_school_management/features/dashboard/data/organization_context_repository.dart';
import 'package:afkar_school_management/features/dashboard/presentation/organization_context_screen.dart';

class _FakeAuthRepository implements AuthRepository {
  int signInCalls = 0;
  int signOutCalls = 0;
  Object? signInError;
  bool authenticated = false;
  String? userId;

  @override
  User? get currentUser => null;

  @override
  Session? get currentSession => null;

  @override
  bool get isAuthenticated => authenticated;

  @override
  String? get currentUserId => userId;

  @override
  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {
    signInCalls++;
    if (signInError != null) throw signInError!;
    authenticated = true;
    userId = 'user-a';
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    authenticated = false;
    userId = null;
  }
}


const _testBranch = OrganizationBranch(
  id: 'branch-1',
  name: 'Main branch',
  code: 'MAIN',
);
const _testMembership = MembershipContext(
  membershipId: 'membership-1',
  organizationId: 'organization-1',
  organizationName: 'Test School',
  organizationCode: 'TEST',
  branchId: 'branch-1',
  roleName: 'Administrator',
  branches: [_testBranch],
  permissions: [],
);

class _FakeOrganizationContextRepository
    implements OrganizationContextRepository {
  @override
  Future<OrganizationContextData> loadCurrentUserContext() async =>
      const OrganizationContextData(
        fullName: 'Test User',
        email: 'test@example.test',
        memberships: [_testMembership],
        hasActiveMemberships: true,
      );

  @override
  Future<MembershipContext?> revalidateMembership({
    required String membershipId,
    required String branchId,
  }) async {
    if (membershipId != _testMembership.membershipId ||
        branchId != _testBranch.id) {
      return null;
    }
    return _testMembership;
  }

  @override
  Future<void> signOut() async {}
}

ProviderContainer _containerFor(_FakeAuthRepository auth) {
  return ProviderContainer(
    overrides: [
      authRepositoryProvider.overrideWithValue(auth),
      organizationContextRepositoryProvider.overrideWithValue(
        _FakeOrganizationContextRepository(),
      ),
      authStateChangesProvider.overrideWith(
        (ref) => const Stream<AuthState>.empty(),
      ),
      organizationContextProvider.overrideWith(
        (ref) async => const OrganizationContextData(
          fullName: 'Test User',
          email: 'test@example.test',
          memberships: [],
          hasActiveMemberships: false,
        ),
      ),
    ],
  );
}

void main() {
  testWidgets('production router sends successful login to context selection', (
    tester,
  ) async {
    final auth = _FakeAuthRepository();
    final container = _containerFor(auth);
    addTearDown(container.dispose);
    final router = container.read(routerProvider);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('تسجيل الدخول للنظام'), findsOneWidget);

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'admin@example.test',
    );
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'correct-password',
    );
    await tester.tap(find.text('دخول'));
    await tester.pumpAndSettle();

    expect(auth.signInCalls, 1);
    expect(router.routeInformationProvider.value.uri.path, '/context');
    expect(find.text('تهيئة المؤسسة الأولى'), findsOneWidget);
  });

  testWidgets('failed login stays on login screen with production router', (
    tester,
  ) async {
    final auth = _FakeAuthRepository()..signInError = StateError('offline');
    final container = _containerFor(auth);
    addTearDown(container.dispose);
    final router = container.read(routerProvider);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'admin@example.test',
    );
    await tester.enterText(find.byType(TextFormField).at(1), 'wrong-password');
    await tester.tap(find.text('دخول'));
    await tester.pumpAndSettle();

    expect(auth.signInCalls, 1);
    expect(router.routeInformationProvider.value.uri.path, '/login');
    expect(
      find.text(
        'تعذر تسجيل الدخول. تحقق من بيانات الدخول واتصالك ثم حاول مجدداً.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('production router logout clears context and returns to login', (
    tester,
  ) async {
    const branch = OrganizationBranch(
      id: 'branch-1',
      name: 'Main branch',
      code: 'MAIN',
    );
    const membership = MembershipContext(
      membershipId: 'membership-1',
      organizationId: 'organization-1',
      organizationName: 'Test School',
      organizationCode: 'TEST',
      branchId: 'branch-1',
      roleName: 'Administrator',
      branches: [branch],
      permissions: [],
    );
    const activeContext = ActiveSchoolContext(
      userId: 'user-a',
      membership: membership,
      branch: branch,
    );
    final auth = _FakeAuthRepository()
      ..authenticated = true
      ..userId = 'user-a';
    final container = _containerFor(auth);
    container.read(activeSchoolContextProvider.notifier).state = activeContext;
    addTearDown(container.dispose);
    final router = container.read(routerProvider);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('أفكار لإدارة المدارس'), findsOneWidget);

    await tester.tap(find.byTooltip('تسجيل الخروج'));
    await tester.pumpAndSettle();

    expect(auth.signOutCalls, 1);
    expect(container.read(activeSchoolContextProvider), isNull);
    expect(router.routeInformationProvider.value.uri.path, '/login');
    expect(find.text('تسجيل الدخول للنظام'), findsOneWidget);
  });
}

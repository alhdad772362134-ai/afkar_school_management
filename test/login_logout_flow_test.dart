// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:afkar_school_management/features/auth/data/auth_repository.dart';
import 'package:afkar_school_management/features/auth/presentation/login_screen.dart';
import 'package:afkar_school_management/features/dashboard/data/organization_context_repository.dart';
import 'package:afkar_school_management/features/dashboard/presentation/dashboard_screen.dart';
import 'package:afkar_school_management/features/dashboard/presentation/organization_context_screen.dart';

class _FakeAuthRepository implements AuthRepository {
  int signInCalls = 0;
  int signOutCalls = 0;
  Object? signInError;

  @override
  User? get currentUser => null;

  @override
  Session? get currentSession => null;

  @override
  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {
    signInCalls++;
    if (signInError != null) throw signInError!;
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
  }
}

void main() {
  testWidgets('successful login navigates to organization context', (
    tester,
  ) async {
    final auth = _FakeAuthRepository();
    final router = GoRouter(
      initialLocation: '/login',
      routes: [
        GoRoute(
          path: '/login',
          builder: (context, state) => const LoginScreen(),
        ),
        GoRoute(
          path: '/context',
          builder: (context, state) => const Text('Context selection'),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [authRepositoryProvider.overrideWithValue(auth)],
        child: MaterialApp.router(routerConfig: router),
      ),
    );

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
    expect(find.text('Context selection'), findsOneWidget);
  });

  testWidgets('failed login displays an error and stays on login screen', (
    tester,
  ) async {
    final auth = _FakeAuthRepository()..signInError = StateError('offline');
    final router = GoRouter(
      initialLocation: '/login',
      routes: [
        GoRoute(
          path: '/login',
          builder: (context, state) => const LoginScreen(),
        ),
        GoRoute(
          path: '/context',
          builder: (context, state) => const Text('Context selection'),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [authRepositoryProvider.overrideWithValue(auth)],
        child: MaterialApp.router(routerConfig: router),
      ),
    );

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'admin@example.test',
    );
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'wrong-password',
    );
    await tester.tap(find.text('دخول'));
    await tester.pumpAndSettle();

    expect(auth.signInCalls, 1);
    expect(find.text('Context selection'), findsNothing);
    expect(
      find.text(
        'تعذر تسجيل الدخول. تحقق من بيانات الدخول واتصالك ثم حاول مجدداً.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('logout clears active context and navigates to login', (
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
    final auth = _FakeAuthRepository();
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(auth),
        currentUserIdProvider.overrideWith((ref) => 'user-a'),
        activeSchoolContextProvider.overrideWith((ref) => activeContext),
      ],
    );
    addTearDown(container.dispose);

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const DashboardScreen(),
        ),
        GoRoute(
          path: '/login',
          builder: (context, state) => const Text('Login screen'),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    expect(find.text('أفكار لإدارة المدارس'), findsOneWidget);

    await tester.tap(find.byTooltip('تسجيل الخروج'));
    await tester.pumpAndSettle();

    expect(auth.signOutCalls, 1);
    expect(container.read(activeSchoolContextProvider), isNull);
    expect(find.text('Login screen'), findsOneWidget);
  });
}

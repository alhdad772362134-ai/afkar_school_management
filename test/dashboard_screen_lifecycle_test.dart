// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:afkar_school_management/core/router/app_router.dart';
import 'package:afkar_school_management/features/auth/data/auth_repository.dart';
import 'package:afkar_school_management/features/dashboard/data/organization_context_repository.dart';
import 'package:afkar_school_management/features/dashboard/presentation/organization_context_screen.dart';

class _FakeAuthRepository implements AuthRepository {
  @override
  User? get currentUser => null;

  @override
  Session? get currentSession => null;

  @override
  bool get isAuthenticated => true;

  @override
  String? get currentUserId => 'user-a';

  @override
  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {}

  @override
  Future<void> signOut() async {}
}

const _branch = OrganizationBranch(
  id: 'branch-1',
  name: 'Main branch',
  code: 'MAIN',
);

const _membership = MembershipContext(
  membershipId: 'membership-1',
  organizationId: 'organization-1',
  organizationName: 'Lifecycle School',
  organizationCode: 'LIFE',
  branchId: 'branch-1',
  roleName: 'Administrator',
  branches: [_branch],
  permissions: [
    {'code': 'students.view', 'name': 'View students', 'module': 'students'},
  ],
);

const _activeContext = ActiveSchoolContext(
  userId: 'user-a',
  membership: _membership,
  branch: _branch,
);

class _ControlledOrganizationContextRepository
    implements OrganizationContextRepository {
  final List<Completer<MembershipContext?>> requests = [];

  int get revalidationCalls => requests.length;

  @override
  Future<MembershipContext?> revalidateMembership({
    required String membershipId,
    required String branchId,
  }) {
    final request = Completer<MembershipContext?>();
    requests.add(request);
    return request.future;
  }

  @override
  Future<OrganizationContextData> loadCurrentUserContext() async =>
      const OrganizationContextData(
        fullName: 'Test User',
        email: 'test@example.test',
        memberships: [],
        hasActiveMemberships: false,
      );

  @override
  Future<void> signOut() async {}
}

class _DashboardHarness {
  _DashboardHarness(this.tester, this.repository, this.container, this.router);

  final WidgetTester tester;
  final _ControlledOrganizationContextRepository repository;
  final ProviderContainer container;
  final GoRouter router;

  Future<void> complete(int requestIndex, MembershipContext? value) async {
    repository.requests[requestIndex].complete(value);
    await tester.pump();
    await tester.pump();
  }

  Future<void> fail(int requestIndex) async {
    repository.requests[requestIndex].completeError(StateError('offline'));
    await tester.pump();
    await tester.pump();
  }
}

Future<_DashboardHarness> _mountDashboard(WidgetTester tester) async {
  final repository = _ControlledOrganizationContextRepository();
  final container = ProviderContainer(
    overrides: [
      authRepositoryProvider.overrideWithValue(_FakeAuthRepository()),
      organizationContextRepositoryProvider.overrideWithValue(repository),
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
  addTearDown(container.dispose);
  container.read(activeSchoolContextProvider.notifier).state = _activeContext;
  final router = container.read(routerProvider);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pump();

  return _DashboardHarness(tester, repository, container, router);
}

void main() {
  testWidgets('hides protected dashboard content until initial verification', (
    tester,
  ) async {
    final harness = await _mountDashboard(tester);

    expect(harness.repository.revalidationCalls, 1);
    expect(
      find.text('جارٍ التحقق من صلاحية العضوية والفرع...'),
      findsOneWidget,
    );
    expect(find.text('Lifecycle School'), findsNothing);

    await harness.complete(0, _membership);

    expect(find.text('Lifecycle School'), findsOneWidget);
    expect(find.text('View students'), findsOneWidget);
  });

  testWidgets('revalidates when the app resumes', (tester) async {
    final harness = await _mountDashboard(tester);
    await harness.complete(0, _membership);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    expect(harness.repository.revalidationCalls, 2);
    expect(find.text('Lifecycle School'), findsNothing);

    await harness.complete(1, _membership);
    expect(find.text('Lifecycle School'), findsOneWidget);
  });

  testWidgets('revalidates on the periodic timer', (tester) async {
    final harness = await _mountDashboard(tester);
    await harness.complete(0, _membership);

    await tester.pump(const Duration(minutes: 1));

    expect(harness.repository.revalidationCalls, 2);
    expect(find.text('Lifecycle School'), findsNothing);

    await harness.complete(1, _membership);
    expect(find.text('Lifecycle School'), findsOneWidget);
  });

  testWidgets('fails closed on network errors and supports retry', (
    tester,
  ) async {
    final harness = await _mountDashboard(tester);
    await harness.fail(0);

    expect(
      find.text(
        'تعذر التحقق من صلاحية العضوية والفرع. تحقق من الاتصال ثم أعد المحاولة.',
      ),
      findsOneWidget,
    );
    expect(find.text('Lifecycle School'), findsNothing);

    await tester.tap(find.text('إعادة التحقق'));
    await tester.pump();

    expect(harness.repository.revalidationCalls, 2);
    await harness.complete(1, _membership);
    expect(find.text('Lifecycle School'), findsOneWidget);
  });

  testWidgets('returns to context selection when membership is revoked', (
    tester,
  ) async {
    final harness = await _mountDashboard(tester);
    await harness.complete(0, null);
    await tester.pumpAndSettle();

    expect(harness.router.routeInformationProvider.value.uri.path, '/context');
    expect(find.text('تهيئة المؤسسة الأولى'), findsOneWidget);
    expect(find.text('Lifecycle School'), findsNothing);
  });

  testWidgets(
    'returns to context selection when the selected branch vanishes',
    (tester) async {
      final harness = await _mountDashboard(tester);
      const membershipWithoutSelectedBranch = MembershipContext(
        membershipId: 'membership-1',
        organizationId: 'organization-1',
        organizationName: 'Lifecycle School',
        organizationCode: 'LIFE',
        branchId: 'branch-1',
        roleName: 'Administrator',
        branches: [],
        permissions: [],
      );

      await harness.complete(0, membershipWithoutSelectedBranch);
      await tester.pumpAndSettle();

      expect(
        harness.router.routeInformationProvider.value.uri.path,
        '/context',
      );
      expect(find.text('تهيئة المؤسسة الأولى'), findsOneWidget);
      expect(find.text('Lifecycle School'), findsNothing);
    },
  );
}

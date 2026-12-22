import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:afkar_school_management/main.dart';
import 'package:afkar_school_management/features/auth/data/auth_repository.dart';

class _UnauthenticatedRepository implements AuthRepository {
  @override
  User? get currentUser => null;
  @override
  Session? get currentSession => null;
  @override
  bool get isAuthenticated => false;
  @override
  String? get currentUserId => null;
  @override
  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {}
  @override
  Future<void> signOut() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('School Management App redirects to login when unauthenticated', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(
            _UnauthenticatedRepository(),
          ),
          authStateChangesProvider.overrideWith(
            (ref) => const Stream<AuthState>.empty(),
          ),
        ],
        child: const SchoolManagementApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('تسجيل الدخول للنظام'), findsOneWidget);
  });
}

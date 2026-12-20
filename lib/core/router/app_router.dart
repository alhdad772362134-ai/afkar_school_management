import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/auth/presentation/login_screen.dart';
import '../../features/dashboard/presentation/dashboard_screen.dart';
import '../../features/dashboard/presentation/organization_context_screen.dart';
import '../network/supabase_config.dart';

class GoRouterRefreshStream extends ChangeNotifier {
  GoRouterRefreshStream(Stream<dynamic> stream) {
    _subscription = stream.asBroadcastStream().listen((_) => notifyListeners());
  }
  late final StreamSubscription<dynamic> _subscription;
  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }
}

/// Keeps authenticated navigation inside a valid organization/branch context.
String? resolveAuthRedirect({
  required bool isLoggedIn,
  required String path,
  required ActiveSchoolContext? activeContext,
  required String? userId,
}) {
  if (!isLoggedIn && path != '/login') return '/login';
  if (isLoggedIn && path == '/login') return '/context';
  if (isLoggedIn &&
      path == '/' &&
      !isActiveSchoolContextForUser(activeContext, userId)) {
    return '/context';
  }
  return null;
}

final routerProvider = Provider<GoRouter>((ref) {
  Stream<dynamic> authStream;
  try {
    authStream = SupabaseConfig.client.auth.onAuthStateChange;
  } catch (_) {
    authStream = const Stream.empty();
  }
  final authEvents = authStream.asBroadcastStream();
  final refreshListenable = GoRouterRefreshStream(authEvents);
  final authSubscription = authEvents.listen((state) {
    if (state.event == AuthChangeEvent.signedIn ||
        state.event == AuthChangeEvent.signedOut) {
      ref.read(activeSchoolContextProvider.notifier).state = null;
    }
  });
  final router = GoRouter(
    initialLocation: '/',
    refreshListenable: refreshListenable,
    redirect: (context, state) {
      var isLoggedIn = false;
      String? userId;
      try {
        final client = SupabaseConfig.client;
        isLoggedIn = client.auth.currentSession != null;
        userId = client.auth.currentUser?.id;
      } catch (_) {}
      return resolveAuthRedirect(
        isLoggedIn: isLoggedIn,
        path: state.uri.path,
        activeContext: ref.read(activeSchoolContextProvider),
        userId: userId,
      );
    },
    routes: [
      GoRoute(
        path: '/',
        name: 'dashboard',
        builder: (context, state) => const DashboardScreen(),
      ),
      GoRoute(
        path: '/context',
        name: 'organization-context',
        builder: (context, state) => const OrganizationContextScreen(),
      ),
      GoRoute(
        path: '/login',
        name: 'login',
        builder: (context, state) => const LoginScreen(),
      ),
    ],
  );
  ref.onDispose(() {
    authSubscription.cancel();
    router.dispose();
    refreshListenable.dispose();
  });
  return router;
});

// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../auth/data/auth_repository.dart';
import '../data/organization_context_repository.dart';
import 'organization_context_screen.dart';

final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.system);

/// Returns a refreshed context only while the same membership and selected
/// branch are still visible through the authenticated server-side RLS policies.
ActiveSchoolContext? reconcileActiveSchoolContext(
  ActiveSchoolContext current,
  MembershipContext? refreshedMembership,
) {
  if (refreshedMembership == null ||
      refreshedMembership.membershipId != current.membership.membershipId) {
    return null;
  }
  OrganizationBranch? refreshedBranch;
  for (final branch in refreshedMembership.branches) {
    if (branch.id == current.branch.id) {
      refreshedBranch = branch;
      break;
    }
  }
  if (refreshedBranch == null) return null;
  return ActiveSchoolContext(
    userId: current.userId,
    membership: refreshedMembership,
    branch: refreshedBranch,
  );
}

/// Returns whether an asynchronous verification still belongs to the active
/// user, membership, and branch after its request has completed.
bool isSameActiveSchoolContextSnapshot({
  required ActiveSchoolContext expected,
  required ActiveSchoolContext? actual,
  required String? expectedUserId,
  required String? actualUserId,
}) =>
    actual != null &&
    expectedUserId != null &&
    expectedUserId == actualUserId &&
    expected.userId == expectedUserId &&
    actual.userId == actualUserId &&
    expected.membership.membershipId == actual.membership.membershipId &&
    expected.branch.id == actual.branch.id;

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen>
    with WidgetsBindingObserver {
  static const _revalidationInterval = Duration(minutes: 1);
  Timer? _revalidationTimer;
  bool _isVerifying = true;
  bool _verificationInProgress = false;
  bool _revalidationRequested = false;
  String? _verificationError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _verifyActiveContext();
    _revalidationTimer = Timer.periodic(
      _revalidationInterval,
      (_) => _verifyActiveContext(),
    );
  }

  @override
  void dispose() {
    _revalidationTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _verifyActiveContext();
    }
  }

  Future<void> _verifyActiveContext() async {
    if (!mounted) return;
    if (_verificationInProgress) {
      _revalidationRequested = true;
      return;
    }
    final current = ref.read(activeSchoolContextProvider);
    final userId = ref.read(currentUserIdProvider);
    if (current == null || userId == null || current.userId != userId) {
      ref.read(activeSchoolContextProvider.notifier).state = null;
      if (mounted) context.go('/context');
      return;
    }

    _verificationInProgress = true;
    if (mounted) {
      setState(() {
        _isVerifying = true;
        _verificationError = null;
      });
    }
    try {
      final refreshedMembership = await ref
          .read(organizationContextRepositoryProvider)
          .revalidateMembership(
            membershipId: current.membership.membershipId,
            branchId: current.branch.id,
          );
      if (!mounted) return;
      final latestContext = ref.read(activeSchoolContextProvider);
      final latestUserId = ref.read(currentUserIdProvider);
      if (!isSameActiveSchoolContextSnapshot(
        expected: current,
        actual: latestContext,
        expectedUserId: userId,
        actualUserId: latestUserId,
      )) {
        // A different user or context became active while the request was in
        // flight. Never apply a response to a newer session.
        _revalidationRequested = true;
        return;
      }
      final refreshed = reconcileActiveSchoolContext(
        current,
        refreshedMembership,
      );
      if (refreshed == null) {
        ref.read(activeSchoolContextProvider.notifier).state = null;
        context.go('/context');
        return;
      }
      ref.read(activeSchoolContextProvider.notifier).state = refreshed;
      setState(() {
        _isVerifying = false;
        _verificationError = null;
      });
    } catch (_) {
      if (!mounted) return;
      final latestContext = ref.read(activeSchoolContextProvider);
      final latestUserId = ref.read(currentUserIdProvider);
      if (!isSameActiveSchoolContextSnapshot(
        expected: current,
        actual: latestContext,
        expectedUserId: userId,
        actualUserId: latestUserId,
      )) {
        _revalidationRequested = true;
        return;
      }
      // Fail closed: do not display protected dashboard data until the server
      // can confirm the active membership and branch again.
      setState(() {
        _isVerifying = false;
        _verificationError = 'تعذر التحقق من صلاحية العضوية والفرع. تحقق من الاتصال ثم أعد المحاولة.';
      });
    } finally {
      _verificationInProgress = false;
      if (_revalidationRequested && mounted) {
        _revalidationRequested = false;
        unawaited(_verifyActiveContext());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeContext = ref.watch(activeSchoolContextProvider);
    final userId = ref.watch(currentUserIdProvider);
    if (activeContext == null ||
        !isActiveSchoolContextForUser(activeContext, userId)) {
      return const _MissingContextScreen();
    }
    if (_isVerifying || _verificationError != null) {
      return _ContextVerificationScreen(
        isLoading: _isVerifying,
        error: _verificationError,
        onRetry: _verifyActiveContext,
      );
    }

    final membership = activeContext.membership;
    final branch = activeContext.branch;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('أفكار لإدارة المدارس'),
          actions: [
            IconButton(
              tooltip: 'تغيير المؤسسة أو الفرع',
              onPressed: () => context.go('/context'),
              icon: const Icon(Icons.swap_horiz),
            ),
            IconButton(
              tooltip: 'تسجيل الخروج',
              onPressed: () async {
                await ref.read(authRepositoryProvider).signOut();
                ref.read(activeSchoolContextProvider.notifier).state = null;
                if (context.mounted) context.go('/login');
              },
              icon: const Icon(Icons.logout),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'مرحباً بك',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    _InfoRow(
                      label: 'المؤسسة',
                      value: membership.organizationName,
                    ),
                    _InfoRow(
                      label: 'رمز المؤسسة',
                      value: membership.organizationCode,
                    ),
                    _InfoRow(label: 'الفرع النشط', value: branch.name),
                    _InfoRow(label: 'رمز الفرع', value: branch.code),
                    _InfoRow(label: 'الدور', value: membership.roleName),
                    _InfoRow(
                      label: 'معرّف العضوية',
                      value: membership.membershipId,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'الصلاحيات المسندة للدور (ويُقيّد استخدامها بنطاق العضوية)',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            if (membership.permissions.isEmpty)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('لم تُرجع قاعدة البيانات صلاحيات لهذا الدور.'),
                ),
              )
            else
              ...membership.permissions.map(
                (permission) => Card(
                  child: ListTile(
                    leading: const Icon(Icons.verified_user_outlined),
                    title: Text(permission['name'] ?? permission['code'] ?? ''),
                    subtitle: Text(
                      '${permission['module'] ?? ''} · ${permission['code'] ?? ''}',
                      textDirection: TextDirection.ltr,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 24),
            const Card(
              child: ListTile(
                leading: Icon(Icons.security),
                title: Text('نطاق الوصول'),
                subtitle: Text(
                  'تُعاد مراجعة العضوية والفرع والصلاحيات دورياً وعند العودة إلى التطبيق. وتبقى سياسات RLS مرجع الحماية النهائي.',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContextVerificationScreen extends StatelessWidget {
  const _ContextVerificationScreen({
    required this.isLoading,
    required this.error,
    required this.onRetry,
  });

  final bool isLoading;
  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isLoading) const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                isLoading
                    ? 'جارٍ التحقق من صلاحية العضوية والفرع...'
                    : error ?? 'تعذر التحقق من السياق الحالي.',
                textAlign: TextAlign.center,
              ),
              if (!isLoading) ...[
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: onRetry,
                  child: const Text('إعادة التحقق'),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 120,
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );
}

class _MissingContextScreen extends StatelessWidget {
  const _MissingContextScreen();

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('يجب اختيار المؤسسة والفرع قبل المتابعة.'),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => context.go('/context'),
              child: const Text('اختيار السياق'),
            ),
          ],
        ),
      ),
    ),
  );
}

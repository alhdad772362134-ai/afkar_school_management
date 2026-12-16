import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/organization_context_repository.dart';

final organizationContextRepositoryProvider =
    Provider<OrganizationContextRepository>(
  (ref) => OrganizationContextRepository(),
);
final organizationContextProvider =
    FutureProvider<OrganizationContextData>(
  (ref) => ref.watch(organizationContextRepositoryProvider)
      .loadCurrentUserContext(),
);

class ActiveSchoolContext {
  const ActiveSchoolContext({required this.membership, required this.branch});
  final MembershipContext membership;
  final OrganizationBranch branch;
}
final activeSchoolContextProvider =
    StateProvider<ActiveSchoolContext?>((ref) => null);

class OrganizationContextScreen extends ConsumerStatefulWidget {
  const OrganizationContextScreen({super.key});
  @override
  ConsumerState<OrganizationContextScreen> createState() =>
      _OrganizationContextScreenState();
}

class _OrganizationContextScreenState
    extends ConsumerState<OrganizationContextScreen> {
  String? _membershipId;
  String? _branchId;

  @override
  Widget build(BuildContext context) {
    final contextAsync = ref.watch(organizationContextProvider);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('اختيار المؤسسة والفرع'),
          actions: [
            IconButton(
              tooltip: 'تحديث البيانات',
              onPressed: () => ref.invalidate(organizationContextProvider),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: contextAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, stack) => _MessagePanel(
            title: 'تعذر تحميل بيانات العضوية',
            message: error.toString(),
            actionLabel: 'إعادة المحاولة',
            onAction: () => ref.invalidate(organizationContextProvider),
          ),
          data: (data) {
            if (data.memberships.isEmpty) {
              return _MessagePanel(
                title: 'لا توجد عضوية نشطة لهذا الحساب',
                message: 'تم تسجيل الدخول بنجاح، لكن الحساب غير مرتبط بمؤسسة نشطة. اطلب من مسؤول المؤسسة إضافتك.',
                actionLabel: 'تسجيل الخروج',
                onAction: () async {
                  await ref.read(organizationContextRepositoryProvider).signOut();
                  if (context.mounted) context.go('/login');
                },
              );
            }
            final selectedMembership = data.memberships.firstWhere(
              (item) => item.membershipId == _membershipId,
              orElse: () => data.memberships.first,
            );
            final branches = selectedMembership.branches;
            final selectedBranchId = branches.any((b) => b.id == _branchId)
                ? _branchId
                : (selectedMembership.branchId ??
                    (branches.length == 1 ? branches.first.id : null));

            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  shrinkWrap: true,
                  children: [
                    Text('مرحباً ${data.fullName}',
                        style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 8),
                    Text(data.email),
                    const SizedBox(height: 24),
                    DropdownButtonFormField<String>(
                      value: selectedMembership.membershipId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'العضوية / المؤسسة',
                        border: OutlineInputBorder(),
                      ),
                      items: data.memberships.map((membership) =>
                        DropdownMenuItem(
                          value: membership.membershipId,
                          child: Text('${membership.organizationName} — ${membership.roleName}',
                              overflow: TextOverflow.ellipsis),
                        )).toList(),
                      onChanged: (value) => setState(() {
                        _membershipId = value;
                        _branchId = null;
                      }),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      value: selectedBranchId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'الفرع',
                        border: OutlineInputBorder(),
                        helperText: 'يجب اختيار الفرع صراحة قبل دخول لوحة التحكم.',
                      ),
                      items: branches.map((branch) => DropdownMenuItem(
                        value: branch.id,
                        child: Text('${branch.name} (${branch.code})'),
                      )).toList(),
                      onChanged: branches.isEmpty
                          ? null : (value) => setState(() => _branchId = value),
                    ),
                    if (branches.isEmpty) ...[
                      const SizedBox(height: 12),
                      const Text('لا يوجد فرع نشط متاح ضمن هذه العضوية. لا يمكن فتح لوحة التحكم بهذا النطاق.',
                          style: TextStyle(color: Colors.red)),
                    ],
                    const SizedBox(height: 20),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('الصلاحيات الفعلية للدور',
                                style: Theme.of(context).textTheme.titleMedium),
                            const SizedBox(height: 8),
                            Text('عدد الصلاحيات: ${selectedMembership.permissions.length}'),
                            const SizedBox(height: 8),
                            ...selectedMembership.permissions.take(8).map((permission) =>
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 3),
                                child: Text('• ${permission['name']}'),
                              )),
                            if (selectedMembership.permissions.length > 8)
                              Text('و ${selectedMembership.permissions.length - 8} صلاحيات أخرى'),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: selectedBranchId == null ? null : () {
                        final branch = branches.firstWhere((item) => item.id == selectedBranchId);
                        ref.read(activeSchoolContextProvider.notifier).state =
                            ActiveSchoolContext(membership: selectedMembership, branch: branch);
                        context.go('/');
                      },
                      icon: const Icon(Icons.dashboard),
                      label: const Text('فتح لوحة التحكم'),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _MessagePanel extends StatelessWidget {
  const _MessagePanel({
    required this.title, required this.message,
    required this.actionLabel, required this.onAction,
  });
  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.info_outline, size: 48),
            const SizedBox(height: 16),
            Text(title, style: Theme.of(context).textTheme.titleLarge,
                textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 20),
            FilledButton(onPressed: onAction, child: Text(actionLabel)),
          ],
        ),
      ),
    ),
  );
}

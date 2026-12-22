// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/organization_context_repository.dart';
import '../../auth/data/auth_repository.dart';
import '../../../core/network/supabase_config.dart';

final organizationContextRepositoryProvider =
    Provider<OrganizationContextRepository>(
      (ref) => OrganizationContextRepository(),
    );
final organizationContextProvider = FutureProvider<OrganizationContextData>(
  (ref) =>
      ref.watch(organizationContextRepositoryProvider).loadCurrentUserContext(),
);

class ActiveSchoolContext {
  const ActiveSchoolContext({
    required this.userId,
    required this.membership,
    required this.branch,
  });

  final String userId;
  final MembershipContext membership;
  final OrganizationBranch branch;
}

final activeSchoolContextProvider = StateProvider<ActiveSchoolContext?>(
  (ref) => null,
);

bool isActiveSchoolContextForUser(
  ActiveSchoolContext? context,
  String? userId,
) => context != null && userId != null && context.userId == userId;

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
  void initState() {
    super.initState();
    // Defer the provider mutation until the first frame has completed. Riverpod
    // does not allow changing provider state while the widget tree is building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Re-entering context selection must never leave a previous dashboard
      // context active while the user is choosing a different membership/branch.
      ref.read(activeSchoolContextProvider.notifier).state = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final contextAsync = ref.watch(organizationContextProvider);
    final currentUserId = ref.watch(currentUserIdProvider);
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
            if (data.memberships.isEmpty && data.hasActiveMemberships) {
              return _MessagePanel(
                title: 'لا توجد مؤسسة نشطة متاحة',
                message: 'لديك عضوية نشطة، لكن المؤسسة أو فروعها المرتبطة بها غير نشطة حالياً. تواصل مع مدير المؤسسة بدلاً من إنشاء مؤسسة جديدة.',
                actionLabel: 'إعادة تحميل',
                onAction: () => ref.invalidate(organizationContextProvider),
              );
            }
            if (data.memberships.isEmpty) {
              return _InitialOrganizationSetup(
                fullName: data.fullName,
                email: data.email,
                onCompleted: () => ref.invalidate(organizationContextProvider),
                onSignOut: () async {
                  ref.read(activeSchoolContextProvider.notifier).state = null;
                  await ref
                      .read(organizationContextRepositoryProvider)
                      .signOut();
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
                : selectedMembership.branchId;

            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  shrinkWrap: true,
                  children: [
                    Text(
                      'مرحباً ${data.fullName}',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 8),
                    Text(data.email),
                    const SizedBox(height: 24),
                    DropdownButtonFormField<String>(
                      initialValue: selectedMembership.membershipId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'العضوية / المؤسسة',
                        border: OutlineInputBorder(),
                      ),
                      items: data.memberships
                          .map(
                            (membership) => DropdownMenuItem(
                              value: membership.membershipId,
                              child: Text(
                                '${membership.organizationName} — ${membership.roleName}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (value) => setState(() {
                        _membershipId = value;
                        _branchId = null;
                      }),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      initialValue: selectedBranchId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'الفرع',
                        border: OutlineInputBorder(),
                        helperText:
                            'يجب اختيار الفرع صراحة قبل دخول لوحة التحكم.',
                      ),
                      items: branches
                          .map(
                            (branch) => DropdownMenuItem(
                              value: branch.id,
                              child: Text('${branch.name} (${branch.code})'),
                            ),
                          )
                          .toList(),
                      onChanged: branches.isEmpty
                          ? null
                          : (value) => setState(() => _branchId = value),
                    ),
                    if (branches.isEmpty) ...[
                      const SizedBox(height: 12),
                      const Text(
                        'لا يوجد فرع نشط متاح ضمن هذه العضوية. لا يمكن فتح لوحة التحكم بهذا النطاق.',
                        style: TextStyle(color: Colors.red),
                      ),
                    ],
                    const SizedBox(height: 20),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'الصلاحيات المسندة للدور',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'عدد الصلاحيات: ${selectedMembership.permissions.length}',
                            ),
                            const SizedBox(height: 8),
                            ...selectedMembership.permissions
                                .take(8)
                                .map(
                                  (permission) => Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 3,
                                    ),
                                    child: Text('• ${permission['name']}'),
                                  ),
                                ),
                            if (selectedMembership.permissions.length > 8)
                              Text(
                                'و ${selectedMembership.permissions.length - 8} صلاحيات أخرى',
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed:
                          selectedBranchId == null || currentUserId == null
                          ? null
                          : () {
                              final branch = branches.firstWhere(
                                (item) => item.id == selectedBranchId,
                              );
                              ref
                                  .read(activeSchoolContextProvider.notifier)
                                  .state = ActiveSchoolContext(
                                userId: currentUserId,
                                membership: selectedMembership,
                                branch: branch,
                              );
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
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onAction,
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
            Text(
              title,
              style: Theme.of(context).textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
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

class _InitialOrganizationSetup extends ConsumerStatefulWidget {
  const _InitialOrganizationSetup({
    required this.fullName,
    required this.email,
    required this.onCompleted,
    required this.onSignOut,
  });
  final String fullName;
  final String email;
  final VoidCallback onCompleted;
  final VoidCallback onSignOut;

  @override
  ConsumerState<_InitialOrganizationSetup> createState() =>
      _InitialOrganizationSetupState();
}

class _InitialOrganizationSetupState
    extends ConsumerState<_InitialOrganizationSetup> {
  final _formKey = GlobalKey<FormState>();
  final _organizationName = TextEditingController();
  final _organizationCode = TextEditingController(text: 'AFKAR');
  final _branchName = TextEditingController();
  final _branchCode = TextEditingController(text: 'MAIN');
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _organizationName.dispose();
    _organizationCode.dispose();
    _branchName.dispose();
    _branchCode.dispose();
    super.dispose();
  }

  Future<void> _createOrganization() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await SupabaseConfig.client.rpc(
        'bootstrap_initial_organization',
        params: {
          'p_organization_name': _organizationName.text.trim(),
          'p_organization_code': _organizationCode.text.trim(),
          'p_branch_name': _branchName.text.trim(),
          'p_branch_code': _branchCode.text.trim(),
          'p_full_name': widget.fullName,
          'p_phone': null,
        },
      );
      widget.onCompleted();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  String? _required(String? value) =>
      value == null || value.trim().length < 2 ? 'أدخل حرفين على الأقل' : null;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: ListView(
        padding: const EdgeInsets.all(24),
        shrinkWrap: true,
        children: [
          Text(
            'تهيئة المؤسسة الأولى',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text('الحساب: ${widget.email}'),
          const SizedBox(height: 8),
          const Text(
            'لا توجد عضوية بعد. يمكن إنشاء المؤسسة الأولى فقط إذا كان بريدك مدرجاً ضمن قائمة السماح المعتمدة في قاعدة البيانات. لا يلزم وجود بيانات محلية مسبقة.',
          ),
          const SizedBox(height: 20),
          Form(
            key: _formKey,
            child: Column(
              children: [
                TextFormField(
                  controller: _organizationName,
                  decoration: const InputDecoration(labelText: 'اسم المؤسسة'),
                  validator: _required,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _organizationCode,
                  decoration: const InputDecoration(labelText: 'رمز المؤسسة'),
                  validator: _required,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _branchName,
                  decoration: const InputDecoration(
                    labelText: 'اسم الفرع الأول',
                  ),
                  validator: _required,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _branchCode,
                  decoration: const InputDecoration(labelText: 'رمز الفرع'),
                  validator: _required,
                ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            SelectableText(_error!, style: const TextStyle(color: Colors.red)),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _submitting ? null : _createOrganization,
            child: _submitting
                ? const CircularProgressIndicator()
                : const Text('إنشاء المؤسسة والفرع'),
          ),
          TextButton(
            onPressed: widget.onSignOut,
            child: const Text('تسجيل الخروج'),
          ),
        ],
      ),
    ),
  );
}

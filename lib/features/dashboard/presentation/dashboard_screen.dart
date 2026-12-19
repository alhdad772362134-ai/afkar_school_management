// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../auth/data/auth_repository.dart';
import '../../../core/network/supabase_config.dart';
import 'organization_context_screen.dart';

final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.system);

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeContext = ref.watch(activeSchoolContextProvider);
    if (activeContext == null ||
        !isActiveSchoolContextForUser(
          activeContext,
          SupabaseConfig.client.auth.currentUser?.id,
        )) {
      return const _MissingContextScreen();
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
            Card(
              child: ListTile(
                leading: const Icon(Icons.security),
                title: const Text('نطاق الوصول'),
                subtitle: const Text(
                  'بيانات المؤسسة والعضوية والصلاحيات محمّلة من قاعدة البيانات، وتبقى سياسات RLS هي مرجع الحماية النهائي.',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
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

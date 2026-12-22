import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/supabase_config.dart';

class OrganizationBranch {
  const OrganizationBranch({
    required this.id,
    required this.name,
    required this.code,
  });

  final String id;
  final String name;
  final String code;
}

class MembershipContext {
  const MembershipContext({
    required this.membershipId,
    required this.organizationId,
    required this.organizationName,
    required this.organizationCode,
    required this.branchId,
    required this.roleName,
    required this.branches,
    required this.permissions,
  });

  final String membershipId;
  final String organizationId;
  final String organizationName;
  final String organizationCode;
  final String? branchId;
  final String roleName;
  final List<OrganizationBranch> branches;
  final List<Map<String, String>> permissions;

  bool get canChooseBranch => branchId == null;
}

class OrganizationContextData {
  const OrganizationContextData({
    required this.fullName,
    required this.email,
    required this.memberships,
    required this.hasActiveMemberships,
  });

  final String fullName;
  final String email;
  final List<MembershipContext> memberships;
  final bool hasActiveMemberships;
}

class OrganizationContextRepository {
  OrganizationContextRepository([SupabaseClient? client])
    : _client = client ?? SupabaseConfig.client;

  final SupabaseClient _client;

  Future<OrganizationContextData> loadCurrentUserContext() async {
    final user = _client.auth.currentUser;
    if (user == null) {
      throw const AuthException('يجب تسجيل الدخول أولاً.');
    }

    final profile = await _client
        .from('profiles')
        .select('full_name,email')
        .eq('id', user.id)
        .maybeSingle();

    final membershipRows = await _client
        .from('memberships')
        .select('id,organization_id,branch_id,role_id')
        .eq('user_id', user.id)
        .eq('is_active', true);

    if (membershipRows.isEmpty) {
      return OrganizationContextData(
        fullName: (profile?['full_name'] as String?) ?? user.email ?? 'مستخدم',
        email: (profile?['email'] as String?) ?? user.email ?? '',
        memberships: const [],
        hasActiveMemberships: false,
      );
    }

    final organizationIds = membershipRows
        .map((row) => row['organization_id'] as String)
        .toSet()
        .toList();
    final roleIds = membershipRows
        .map((row) => row['role_id'] as String)
        .toSet()
        .toList();

    final organizations = await _client
        .from('organizations')
        .select('id,name,code')
        .inFilter('id', organizationIds)
        .eq('is_active', true);

    final branches = await _client
        .from('branches')
        .select('id,organization_id,name,code')
        .inFilter('organization_id', organizationIds)
        .eq('is_active', true);

    final roles = await _client
        .from('roles')
        .select('id,name')
        .inFilter('id', roleIds);

    final rolePermissionRows = await _client
        .from('role_permissions')
        .select('role_id,permissions!inner(code,name,module)')
        .inFilter('role_id', roleIds);

    final organizationById = {
      for (final row in organizations)
        row['id'] as String: Map<String, dynamic>.from(row),
    };
    final roleById = {
      for (final row in roles) row['id'] as String: row['name'] as String,
    };

    final branchesByOrganization = <String, List<OrganizationBranch>>{};
    for (final row in branches) {
      final organizationId = row['organization_id'] as String;
      branchesByOrganization
          .putIfAbsent(organizationId, () => [])
          .add(
            OrganizationBranch(
              id: row['id'] as String,
              name: row['name'] as String,
              code: row['code'] as String,
            ),
          );
    }

    final permissionsByRole = <String, List<Map<String, String>>>{};
    for (final row in rolePermissionRows) {
      final roleId = row['role_id'] as String;
      final permission = Map<String, dynamic>.from(row['permissions'] as Map);
      permissionsByRole.putIfAbsent(roleId, () => []).add({
        'code': permission['code'] as String,
        'name': permission['name'] as String,
        'module': permission['module'] as String,
      });
    }

    final contexts = <MembershipContext>[];
    for (final membership in membershipRows) {
      final organizationId = membership['organization_id'] as String;
      final organization = organizationById[organizationId];
      if (organization == null) continue;

      final roleId = membership['role_id'] as String;
      final scopedBranchId = membership['branch_id'] as String?;
      final organizationBranches =
          branchesByOrganization[organizationId] ?? const [];
      final availableBranches = scopedBranchId == null
          ? organizationBranches
          : organizationBranches
                .where((branch) => branch.id == scopedBranchId)
                .toList();

      contexts.add(
        MembershipContext(
          membershipId: membership['id'] as String,
          organizationId: organizationId,
          organizationName: organization['name'] as String,
          organizationCode: organization['code'] as String,
          branchId: scopedBranchId,
          roleName: roleById[roleId] ?? 'دور غير معروف',
          branches: availableBranches,
          permissions: permissionsByRole[roleId] ?? const [],
        ),
      );
    }

    return OrganizationContextData(
      fullName: (profile?['full_name'] as String?) ?? user.email ?? 'مستخدم',
      email: (profile?['email'] as String?) ?? user.email ?? '',
      memberships: contexts,
      hasActiveMemberships: true,
    );
  }


  /// Re-fetches the selected membership through the current user's RLS scope.
  /// A missing membership, inactive organization, or inactive/unavailable
  /// branch returns null. Role and permission changes are returned fresh.
  Future<MembershipContext?> revalidateMembership({
    required String membershipId,
    required String branchId,
  }) async {
    final data = await loadCurrentUserContext();
    for (final membership in data.memberships) {
      if (membership.membershipId != membershipId) continue;
      if (!membership.branches.any((branch) => branch.id == branchId)) {
        return null;
      }
      return membership;
    }
    return null;
  }

  Future<void> signOut() => _client.auth.signOut();
}

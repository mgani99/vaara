

import 'dart:io';

import 'package:my_app/login/model/invitation_repository.dart';
import 'package:my_app/property/model/tenant_repository.dart';
import 'package:my_app/services/storage_upload_service.dart';

import '../domain/property_model.dart';

class TenantService {
  final TenantRepository repo;
  final InvitationRepository inviteRepo;
  final StorageUploadService storage;

  TenantService({
    required this.repo,
    required this.inviteRepo,
    required this.storage,
  });

// ------------------------------------------------------------
// CREATE TENANT
// ------------------------------------------------------------
  Future<String> createTenant(TenantModel tenant) {
    return repo.createTenant(tenant);
  }

// ------------------------------------------------------------
// GET TENANT
// ------------------------------------------------------------
  Future<TenantModel?> getTenant(String orgId, String tenantId) {
    return repo.getTenant(orgId, tenantId);
  }

  Future<List<TenantModel>> getAllTenants(String orgId) {
    return repo.getAllTenants(orgId);
  }

// ------------------------------------------------------------
// UPDATE TENANT (contact + financial + DL image)
// ------------------------------------------------------------
  Future<void> updateTenant(TenantModel tenant) {
    return repo.updateTenant(tenant);
  }

// ------------------------------------------------------------
// UPDATE FINANCIAL INFO
// ------------------------------------------------------------
  Future<void> updateFinancialInfo({
    required TenantModel tenant,
    required String bankName,
    required String accountNumber,
    required String zelleId,
  }) {
    final updated = tenant.copyWith(
      bankName: bankName,
      accountNumber: accountNumber,
      zelleId: zelleId,
    );

    return repo.updateTenant(updated);
  }

  Future<String> uploadDLImage({
    required String orgId,
    required String tenantId,
    required File file,
  }) {
    return storage.uploadFile(
      file: file,
      path: "orgs/$orgId/tenants/$tenantId/dl_image.jpg",
    );
  }

  Future<void> updateDLImage(TenantModel tenant, String dlImageUrl) {
    final updated = tenant.copyWith(dlImageUrl: dlImageUrl);
    return repo.updateTenant(updated);
  }


// ------------------------------------------------------------
// APP INVITATIONS
// ------------------------------------------------------------
// An invitation is just a row in /invitations. Nothing is emailed: when the
// person signs up or signs in with the same email, the app finds the row and
// offers to join them to the unit.

  /// "invited" | "joined" | "declined"
  static String inviteStatus(Map<String, dynamic> invite) {
    if (invite["accepted"] == true) return "joined";
    if (invite["status"] == "Invitee Rejected") return "declined";
    return "invited";
  }

  /// The newest tenant invitation for [email] on [unitId], or null.
  Future<Map<String, dynamic>?> inviteFor({
    required String orgId,
    required String unitId,
    required String email,
  }) async {
    final wanted = email.trim().toLowerCase();
    if (wanted.isEmpty) return null;
    final all = await inviteRepo.loadInvitationsForOrg(orgId);

    Map<String, dynamic>? best;
    for (final i in all) {
      if (i["role"] != "tenant") continue;
      if ((i["email"] ?? "").toString().trim().toLowerCase() != wanted) continue;
      final md = i["metadata"];
      if (md is! Map || md["unitId"] != unitId) continue;
      final at = (i["createdAt"] ?? 0) as int;
      if (best == null || at > ((best["createdAt"] ?? 0) as int)) best = i;
    }
    return best;
  }

  /// Status per lower-cased email for every tenant invitation on [unitId].
  Future<Map<String, String>> inviteStatusesForUnit({
    required String orgId,
    required String unitId,
  }) async {
    final all = await inviteRepo.loadInvitationsForOrg(orgId);
    final out = <String, int>{};
    final status = <String, String>{};
    for (final i in all) {
      if (i["role"] != "tenant") continue;
      final md = i["metadata"];
      if (md is! Map || md["unitId"] != unitId) continue;
      final email = (i["email"] ?? "").toString().trim().toLowerCase();
      final at = (i["createdAt"] ?? 0) as int;
      if (email.isEmpty || at < (out[email] ?? -1)) continue;
      out[email] = at;
      status[email] = inviteStatus(i);
    }
    return status;
  }

  /// Invites [tenant] to the app for [unitId]. Safe to call twice: a pending
  /// or accepted invitation is reused, a declined one is replaced.
  Future<void> inviteTenant({
    required String orgId,
    required TenantModel tenant,
    required String propertyId,
    required String unitId,
    String? inviter,
    String? inviterEmail,
  }) async {
    final email = tenant.email.trim().toLowerCase();
    if (email.isEmpty) {
      throw ArgumentError("This tenant has no email address.");
    }
    final existing =
        await inviteFor(orgId: orgId, unitId: unitId, email: email);
    if (existing != null) {
      if (inviteStatus(existing) != "declined") return;
      await inviteRepo.deleteInvitation(existing["inviteId"]);
    }
    await inviteRepo.createInvitation(
      orgId: orgId,
      email: email,
      role: "tenant",
      inviter: inviter,
      inviterEmail: inviterEmail,
      metadata: {
        "propertyId": propertyId,
        "unitId": unitId,
        "tenantId": tenant.tenantId,
        "invitedName": tenant.name,
      },
    );
  }

  /// Withdraws a pending (or declined) invitation. A joined one is left alone.
  Future<void> cancelInvite({
    required String orgId,
    required String unitId,
    required String email,
  }) async {
    final existing =
        await inviteFor(orgId: orgId, unitId: unitId, email: email);
    if (existing == null || inviteStatus(existing) == "joined") return;
    await inviteRepo.deleteInvitation(existing["inviteId"]);
  }

// ------------------------------------------------------------
// SOFT DELETE TENANT
// ------------------------------------------------------------
  Future<void> softDeleteTenant(TenantModel tenant) {
    final updated = tenant.copyWith(
      isDeleted: true,
      status: "deleted",
      deletedAt: DateTime.now().toIso8601String(),
    );

    return repo.updateTenant(updated);
  }

// ------------------------------------------------------------
// RESTORE TENANT
// ------------------------------------------------------------
  Future<void> restoreTenant(TenantModel tenant) {
    final updated = tenant.copyWith(
      isDeleted: false,
      status: "active",
      deletedAt: null,
    );

    return repo.updateTenant(updated);
  }
}

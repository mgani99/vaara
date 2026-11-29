import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:my_app/documents/domain/org_document.dart';
import 'package:my_app/documents/model/document_repository.dart';
import 'package:my_app/esign/domain/esign_models.dart';
import 'package:my_app/esign/service/esign_api.dart';
import 'package:my_app/esign/view/send_for_signature_page.dart';
import 'package:my_app/esign/view/signing_page.dart';
import 'package:my_app/esign/view/template_library_page.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';

import '../../documents/view/documents_page.dart';


/// Manager-only card on Unit Details. One place for everything about the
/// unit's paperwork:
///   1. ID     - the tenants' ID documents
///   2. Lease  - the lease document and where it stands (signed, out, none)
///   3. Sign or edit current lease - pick a template and send it for signature
/// "All documents" opens the full list for the unit (insurance, inspection...).
class UnitDocumentsCard extends StatefulWidget {
  final String unitId;
  final String unitLabel;

  /// The unit's current lease, or null when vacant / still a draft.
  final LeaseDetailsModel? lease;

  /// Tenants on the current lease.
  final List<TenantModel> tenants;

  const UnitDocumentsCard({
    super.key,
    required this.unitId,
    required this.unitLabel,
    required this.lease,
    required this.tenants,
  });

  @override
  State<UnitDocumentsCard> createState() => _UnitDocumentsCardState();
}

class _UnitDocumentsCardState extends State<UnitDocumentsCard> {
  late Future<List<SigningSummary>> _signing = _loadSigning();
  Stream<List<OrgDocument>>? _docs;

  String get _orgId => context.read<AppSession>().activeOrgId ?? '';

  Future<List<SigningSummary>> _loadSigning() async {
    final l = widget.lease;
    if (l == null) return const [];
    try {
      return await EsignApi.instance.requestsFor(_orgId, leaseId: l.leaseId);
    } catch (_) {
      return const [];
    }
  }

  void _reloadSigning() => setState(() => _signing = _loadSigning());

  @override
  void didUpdateWidget(covariant UnitDocumentsCard old) {
    super.didUpdateWidget(old);
    if (old.lease?.leaseId != widget.lease?.leaseId) _signing = _loadSigning();
  }

  // ---------------------------------------------------------------
  // navigation
  // ---------------------------------------------------------------
  void _openDocs({required String kind, required String id, required String label, String? type}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DocumentsPage(
            ownerKind: kind, ownerId: id, ownerLabel: label, initialType: type),
      ),
    );
  }

  void _openId(List<TenantModel> tenants) {
    if (tenants.length == 1) {
      final t = tenants.first;
      _openDocs(kind: DocOwner.tenant, id: t.tenantId, label: t.name, type: DocType.id);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final t in tenants)
              ListTile(
                leading: const Icon(Icons.badge_outlined),
                title: Text(t.name.isEmpty ? 'Tenant' : t.name),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.pop(ctx);
                  _openDocs(
                      kind: DocOwner.tenant,
                      id: t.tenantId,
                      label: t.name,
                      type: DocType.id);
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openSigning(SigningSummary s) async {
    await Navigator.push(context,
        MaterialPageRoute(builder: (_) => SigningPage(orgId: _orgId, requestId: s.requestId)));
    _reloadSigning();
  }

  Future<void> _sendForSignature() async {
    final l = widget.lease;
    if (l == null) return;
    final sent = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => SendForSignaturePage(leaseId: l.leaseId, title: widget.unitLabel),
      ),
    );
    if (sent == true) _reloadSigning();
  }

  // ---------------------------------------------------------------
  // build
  // ---------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final orgId = s.activeOrgId;
    if (orgId == null) return const SizedBox.shrink();
    _docs ??= DocumentRepository().watch(orgId);

    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: StreamBuilder<List<OrgDocument>>(
          stream: _docs,
          builder: (context, docSnap) {
            final all = docSnap.data ?? const <OrgDocument>[];
            return FutureBuilder<List<SigningSummary>>(
              future: _signing,
              builder: (context, signSnap) =>
                  _content(all, signSnap.data ?? const [], signSnap.connectionState != ConnectionState.done),
            );
          },
        ),
      ),
    );
  }

  Widget _content(List<OrgDocument> all, List<SigningSummary> requests, bool signingLoading) {
    final tenants = widget.tenants;
    final lease = widget.lease;

    // ---- ID ----
    final tenantIds = {for (final t in tenants) t.tenantId};
    final idDocs = all
        .where((d) => d.ownerKind == DocOwner.tenant && tenantIds.contains(d.ownerId) && d.type == DocType.id)
        .toList();
    final tenantsWithId = idDocs.map((d) => d.ownerId).toSet().length;
    final idExpiring = idDocs.where((d) => (d.daysLeft ?? 9999) <= 60).length;
    final String idText;
    if (tenants.isEmpty) {
      idText = 'No tenants on the lease yet';
    } else if (tenantsWithId == 0) {
      idText = tenants.length == 1 ? 'Not uploaded' : 'Not uploaded for ${tenants.length} tenants';
    } else {
      idText = '$tenantsWithId of ${tenants.length} tenant${tenants.length == 1 ? '' : 's'} on file'
          '${idExpiring > 0 ? ' · $idExpiring expiring' : ''}';
    }
    final idWarn = tenants.isNotEmpty && (tenantsWithId < tenants.length || idExpiring > 0);

    // ---- Lease ----
    final leaseFiles =
        all.where((d) => d.ownerKind == DocOwner.unit && d.ownerId == widget.unitId && d.type == DocType.lease).length;
    final open = requests.where((r) => r.isOpen).firstOrNull;
    final done = requests.where((r) => r.isCompleted).firstOrNull;
    final latest = open ?? done ?? requests.firstOrNull;
    final signText = lease == null
        ? 'No current lease'
        : signingLoading
        ? 'Checking signature status…'
        : latest == null
        ? 'Not sent for signature yet'
        : '${latest.statusLabel} · ${latest.signedCount}/${latest.signers.length} signed';
    final leaseText = [
      signText,
      if (leaseFiles > 0) '$leaseFiles uploaded file${leaseFiles == 1 ? '' : 's'}',
    ].join(' · ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Row(
            children: [
              const Expanded(
                child: Text('Documents',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.ink)),
              ),
              TextButton(
                onPressed: () => Navigator.push(
                    context, MaterialPageRoute(builder: (_) => const TemplateLibraryPage())),
                child: const Text('Templates'),
              ),
            ],
          ),
        ),
        _row(
          icon: Icons.badge_outlined,
          title: 'ID',
          subtitle: idText,
          warn: idWarn,
          onTap: tenants.isEmpty ? null : () => _openId(tenants),
        ),
        const Divider(height: 1),
        _row(
          icon: latest != null && latest.isCompleted
              ? Icons.verified_outlined
              : Icons.description_outlined,
          iconColor: latest != null && latest.isCompleted ? AppColors.positive : null,
          title: 'Lease',
          subtitle: leaseText,
          warn: open != null,
          // the signed / current request when there is one, else the lease files
          onTap: latest != null
              ? () => _openSigning(latest)
              : () => _openDocs(
              kind: DocOwner.unit,
              id: widget.unitId,
              label: widget.unitLabel,
              type: DocType.lease),
        ),
        if (lease != null) ...[
          const Divider(height: 1),
          _row(
            icon: Icons.draw_outlined,
            title: 'Sign or edit current lease',
            subtitle: open == null
                ? 'Choose a template and send it to the tenants'
                : 'A version is out for signature · send a new version',
            onTap: _sendForSignature,
          ),
        ],
        const Divider(height: 1),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () =>
                _openDocs(kind: DocOwner.unit, id: widget.unitId, label: widget.unitLabel),
            icon: const Icon(Icons.folder_outlined, size: 18),
            label: const Text('All documents for this unit'),
          ),
        ),
      ],
    );
  }

  Widget _row({
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    bool warn = false,
    Color? iconColor,
  }) {
    return ListTile(
      contentPadding: const EdgeInsets.only(right: 8),
      leading: Icon(icon, color: iconColor ?? AppColors.primary),
      title: Text(title,
          style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.ink)),
      subtitle: Text(subtitle,
          style: TextStyle(
              fontSize: 12.5, color: warn ? AppColors.warning : AppColors.muted)),
      trailing: onTap == null ? null : const Icon(Icons.chevron_right, color: AppColors.muted),
      onTap: onTap,
    );
  }
}
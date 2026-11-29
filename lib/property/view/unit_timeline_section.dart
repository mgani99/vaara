import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:my_app/documents/domain/org_document.dart';
import 'package:my_app/documents/model/document_repository.dart';
import 'package:my_app/documents/service/document_service.dart';
import 'package:my_app/issues/controller/issue_controller.dart';
import 'package:my_app/issues/view/issue_detail_page.dart';
import 'package:my_app/payments/service/payment_service.dart';
import 'package:my_app/payments/view/payment_detail_page.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';

import 'unit_timeline.dart';

/// Everything that happened to one unit, newest first, with filters:
///   1. Leases        (unit.leaseHistory + current lease)
///   2. Payments      (money received and non-rent charges)
///   3. Inspections   (inspection documents filed on the unit)
///   4. Maintenance   (issues logged against the unit)
///
/// [full] = false (tenants and other non-managers) shows the leases only:
/// payments, inspection files and repair work are for managers.
class UnitTimelineSection extends StatefulWidget {
  final UnitModel unit;
  final List<LeaseDetailsModel> leases;
  final bool full;
  final void Function(LeaseDetailsModel lease) onOpenLease;

  const UnitTimelineSection({
    super.key,
    required this.unit,
    required this.leases,
    required this.full,
    required this.onOpenLease,
  });

  @override
  State<UnitTimelineSection> createState() => _UnitTimelineSectionState();
}

class _UnitTimelineSectionState extends State<UnitTimelineSection> {
  IssueController? _issues;
  Future<List<PaymentModel>>? _payments;
  Stream<List<OrgDocument>>? _docs;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    if (!widget.full) return;
    final s = context.read<AppSession>();
    final orgId = s.activeOrgId;
    if (orgId == null) return;
    _issues = IssueController(session: s)..bind(orgId);
    _payments = context
        .read<PaymentService>()
        .getPaymentsForUnit(orgId, widget.unit.unitId)
        .catchError((_) => <PaymentModel>[]);
    _docs = DocumentRepository().watch(orgId);
  }

  @override
  void didUpdateWidget(covariant UnitTimelineSection old) {
    super.didUpdateWidget(old);
    if (old.unit.unitId != widget.unit.unitId || old.full != widget.full) {
      _issues?.dispose();
      _issues = null;
      _start();
    }
  }

  @override
  void dispose() {
    _issues?.dispose();
    super.dispose();
  }

  String _tenantName(String id) =>
      context.read<AppSession>().tenantCache[id]?.name ?? '';

  List<TimelineEntry> _entries(
      List<PaymentModel> payments, List<OrgDocument> docs) {
    final unit = widget.unit;
    final all = _issues?.all ?? const [];
    return [
      ...UnitTimelineBuilder.leases(
        widget.leases,
        currentLeaseId: unit.currentLeaseId,
        tenantName: _tenantName,
        onOpen: widget.onOpenLease,
      ),
      if (widget.full) ...[
        ...UnitTimelineBuilder.payments(
          payments,
          tenantName: _tenantName,
          onOpen: (p) {
            final eff = DateTime.fromMillisecondsSinceEpoch(p.effectiveDateEpoch,
                isUtc: true);
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => PaymentDetailPage(
                  unitId: unit.unitId,
                  tenantId: p.tenantId ?? '',
                  navigationDate: DateTime(eff.year, eff.month, eff.day),
                ),
              ),
            );
          },
        ),
        ...UnitTimelineBuilder.inspections(
          [
            for (final d in docs)
              if (d.ownerKind == DocOwner.unit && d.ownerId == unit.unitId) d,
          ],
          onOpen: (d) async {
            final messenger = ScaffoldMessenger.of(context);
            try {
              await DocumentService().open(d.storagePath);
            } catch (e) {
              messenger.showSnackBar(SnackBar(content: Text('$e')));
            }
          },
        ),
        ...UnitTimelineBuilder.issues(
          [for (final i in all) if (i.unitId == unit.unitId) i],
          leases: widget.leases,
          tenantName: _tenantName,
          onOpen: (i) => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) =>
                  IssueDetailPage(ctrl: _issues!, issueId: i.issueId),
            ),
          ),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.full || _issues == null) {
      return _card(_entries(const [], const []), loading: false);
    }

    return AnimatedBuilder(
      animation: _issues!,
      builder: (context, _) => FutureBuilder<List<PaymentModel>>(
        future: _payments,
        builder: (context, paySnap) => StreamBuilder<List<OrgDocument>>(
          stream: _docs,
          builder: (context, docSnap) {
            final loading = paySnap.connectionState != ConnectionState.done ||
                _issues!.loading;
            return _card(
              _entries(paySnap.data ?? const [], docSnap.data ?? const []),
              loading: loading,
            );
          },
        ),
      ),
    );
  }

  Widget _card(List<TimelineEntry> entries, {required bool loading}) {
    final n = entries.length;
    return Material(
      color: AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: false,
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          title: const Text('Unit timeline',
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.ink)),
          subtitle: Text(
            loading ? 'Loading…' : '$n event${n == 1 ? '' : 's'}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.muted),
          ),
          children: [
            if (loading)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: LinearProgressIndicator(),
              ),
            if (entries.isEmpty && !loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('Nothing has happened on this unit yet.',
                    style: TextStyle(color: AppColors.muted)),
              )
            else
              UnitTimeline(entries: entries),
          ],
        ),
      ),
    );
  }
}

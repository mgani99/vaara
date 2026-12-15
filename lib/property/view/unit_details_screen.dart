import 'package:my_app/documents/service/retention_service.dart';
import 'package:my_app/documents/view/unit_documents_card.dart';
import 'package:flutter/material.dart';
import 'package:my_app/theme/menu_row.dart';
import 'package:my_app/applicant/view/unit_picker.dart' show unitIsOccupied, unitLabel;
import 'package:my_app/applicant/view/unit_waitlist_card.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/legal/model/eviction_repository.dart';
import 'package:my_app/legal/view/eviction_case_page.dart';
import 'package:my_app/legal/view/start_eviction_page.dart';
import 'package:my_app/legal/view/unit_legal_banner.dart';
import 'package:my_app/property/service/tenant_service.dart';
import 'package:my_app/property/service/unit_service.dart';
import 'package:my_app/property/view/lease_activity_sheet.dart';
import 'package:my_app/property/view/lease_creation_screen.dart';
import 'package:my_app/property/view/unit_timeline_section.dart';
import 'package:my_app/route/route_constants.dart';
import 'package:my_app/vacancy/view/vacancy_widgets.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';

import 'tenant_creation_page.dart';

/// One unit: where it is, its size, the lease and the people living there.
class UnitDetailsScreen extends StatefulWidget {
  final String unitId;

  const UnitDetailsScreen({super.key, required this.unitId});

  @override
  State<UnitDetailsScreen> createState() => _UnitDetailsScreenState();
}

class _UnitDetailsScreenState extends State<UnitDetailsScreen> {
  static final _money = NumberFormat.currency(symbol: '\$', decimalDigits: 0);
  static final _date = DateFormat('MMM d, yyyy');

  bool _showFullDescription = false;

  // Re-read from the session on every build, so edits made on other screens
  // (unit, metrics, lease, tenants) show up when you come back.
  UnitModel? _unit;
  PropertyModel? _property;
  LeaseDetailsModel? _lease;

  // App-invitation status per tenant email (lower case): invited | joined | declined.
  Map<String, String> _invites = {};

  // Every lease of this unit (unit.leaseHistory + the current lease).
  List<LeaseDetailsModel> _historyLeases = [];
  String _historyKey = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadInvites();
      final u = context.read<AppSession>().unitCache[widget.unitId];
      if (u != null) context.read<UnitService>().settleEndedLeases([u]);
    });
  }

  Future<void> _loadInvites() async {
    try {
      final s = context.read<AppSession>();
      final orgId = s.activeOrgId;
      if (orgId == null) return;
      final m = await context
          .read<TenantService>()
          .inviteStatusesForUnit(orgId: orgId, unitId: widget.unitId);
      if (mounted) setState(() => _invites = m);
    } catch (_) {}
  }

  Future<void> _inviteTenant(TenantModel t) async {
    final s = context.read<AppSession>();
    final unit = _unit;
    final messenger = ScaffoldMessenger.of(context);
    if (unit == null) return;
    try {
      await context.read<TenantService>().inviteTenant(
            orgId: s.activeOrgId!,
            tenant: t,
            propertyId: unit.propertyId,
            unitId: unit.unitId,
            inviter: s.user?.fullName,
            inviterEmail: s.user?.email,
          );
      messenger.showSnackBar(SnackBar(content: Text('Invited ${t.name}.')));
      await _loadInvites();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not invite: $e')));
    }
  }

  /// Reloads the lease history when the unit's list of leases (or the current
  /// lease) changed, never on every rebuild.
  void _ensureHistory(UnitModel unit) {
    final key = '${unit.currentLeaseId}|${unit.leaseHistory.join(',')}'
        '|${_lease?.status}|${_lease?.endDateEpoch}';
    if (key == _historyKey) return;
    _historyKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadHistory(unit));
  }

  Future<void> _loadHistory(UnitModel unit) async {
    try {
      final s = context.read<AppSession>();
      final orgId = s.activeOrgId;
      if (orgId == null) return;
      final ids = <String>{
        ...unit.leaseHistory,
        if ((unit.currentLeaseId ?? '').isNotEmpty) unit.currentLeaseId!,
      };
      final leases = <LeaseDetailsModel>[];
      for (final id in ids) {
        final l = s.currentLeaseCache[id] ?? await s.leaseRepo.getLease(orgId, id);
        if (l != null && (l.unitId.isEmpty || l.unitId == unit.unitId)) {
          leases.add(l);
        }
      }
      // Names of past tenants are usually not cached yet.
      final missing = {for (final l in leases) ...l.tenantIds}
          .where((t) => !s.tenantCache.containsKey(t))
          .toList();
      if (missing.isNotEmpty) {
        try {
          for (final t in await s.tenantRepo.getTenantsByIds(orgId, missing)) {
            s.tenantCache[t.tenantId] = t;
          }
        } catch (_) {}
      }
      if (mounted) setState(() => _historyLeases = leases);
    } catch (_) {}
  }

  bool get _isManager => const ['landlord', 'manager', 'property_manager']
      .contains(context.read<AppSession>().activeRole);

  /// Unit timeline: leases, payments, inspections and maintenance for
  /// managers; the lease history only for everyone else.
  Widget _historyCard(UnitModel unit) {
    return UnitTimelineSection(
      unit: unit,
      leases: _historyLeases,
      full: _isManager,
      onOpenLease: (l) =>
          _leaseRoute(unit, LeasePageMode.readMode, leaseId: l.leaseId),
    );
  }

  void _sync(AppSession s) {
    _unit = s.unitCache[widget.unitId];
    final u = _unit;
    _property = u == null ? null : s.propertyCache[u.propertyId];
    final id = u?.currentLeaseId;
    _lease = id == null ? null : s.currentLeaseCache[id];
  }

  // ---------------------------------------------------------------
  // derived
  // ---------------------------------------------------------------
  bool get _isResidential {
    final t = (_unit?.type ?? '').toLowerCase();
    return t == 'apartment' || t == 'residential' || t == 'house' || t.isEmpty;
  }

  /// Created together with the property: a rent but no dates or tenant yet.
  bool get _leaseIsDraft {
    final l = _lease;
    return l != null && l.startDateEpoch == 0 && l.endDateEpoch == 0;
  }

  bool get _monthToMonth {
    final t = (_lease?.leaseType ?? '').toUpperCase();
    return t == 'M2M' || t == 'MONTHLY';
  }

  String _appBarStatus(List<TenantModel> tenants) {
    if (_lease == null || _leaseIsDraft) return 'Vacant';
    if (tenants.isEmpty) return 'No tenants yet';
    return tenants.length == 1
        ? tenants.first.name
        : '${tenants.first.name} +${tenants.length - 1}';
  }

  static String _ordinal(int n) {
    if (n % 100 >= 11 && n % 100 <= 13) return '${n}th';
    switch (n % 10) {
      case 1:
        return '${n}st';
      case 2:
        return '${n}nd';
      case 3:
        return '${n}rd';
      default:
        return '${n}th';
    }
  }

  List<TenantModel> _tenants(AppSession s) {
    final l = _lease;
    if (l == null) return [];
    return l.tenantIds
        .map((id) => s.tenantCache[id])
        .whereType<TenantModel>()
        .toList();
  }

  int? get _daysLeft {
    final l = _lease;
    if (l == null || _leaseIsDraft || _monthToMonth || l.endDateEpoch == 0) {
      return null;
    }
    return DateTime.fromMillisecondsSinceEpoch(l.endDateEpoch)
        .difference(DateTime.now())
        .inDays;
  }

  // ---------------------------------------------------------------
  // build
  // ---------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final session = context.watch<AppSession>();
    _sync(session);
    final unit = _unit;
    if (unit == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Unit')),
        body: const Center(child: Text('This unit is no longer available.')),
      );
    }
    final tenants = _tenants(session);
    _ensureHistory(unit);

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(unit.name,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            Text(
              [
                if (_property != null) _property!.name,
                _appBarStatus(tenants),
              ].join(' · '),
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w500, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Unit options',
            onSelected: (v) {
              if (v == 'unit') _open(unitCreationRoute, unit.unitId);
              if (v == 'size') _open(unitMetricsRoute, unit.unitId, reload: true);
              if (v == 'applicants') openUnitApplicants(context, unit);
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'unit', child: MenuRow(Icons.edit_outlined, 'Edit unit details')),
              const PopupMenuItem(value: 'size', child: MenuRow(Icons.straighten, 'Edit size & rooms')),
              if (_isManager && unitIsOccupied(session, unit))
                const PopupMenuItem(value: 'applicants', child: MenuRow(Icons.groups_outlined, 'Applicants & waitlist')),
            ],
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => session.loadOrgScopedData(),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _header(unit, tenants),
                    const SizedBox(height: 12),
                    if (_isManager && session.activeOrgId != null)
                      UnitLegalBanner(
                          orgId: session.activeOrgId!, unitId: unit.unitId),
                    if (_isManager && !unitIsOccupied(session, unit)) ...[
                      VacancyStatusCard(
                          unitId: unit.unitId,
                          unitLabel: unitLabel(session, unit.unitId)),
                      const SizedBox(height: 8),
                      // Applicants & waitlist, right under the vacancy status.
                      UnitWaitlistCard(unit: unit),
                      const SizedBox(height: 12),
                    ],
                    _stats(unit),
                    const SizedBox(height: 12),
                    _leaseSection(unit, tenants),
                    if (_lease != null) ...[
                      const SizedBox(height: 12),
                      _tenantsCard(tenants),
                    ],
                    if (_lease != null && !_leaseIsDraft) ...[
                      const SizedBox(height: 12),
                      _termsCard(unit),
                    ],
                    const SizedBox(height: 12),
                    _appliancesCard(unit),
                    if (const ['landlord', 'manager', 'property_manager']
                        .contains(context.read<AppSession>().activeRole)) ...[
                      const SizedBox(height: 12),
                      // ID, lease and signing in one card (replaces the lease
                      // document card and the unit / tenant document cards)
                      UnitDocumentsCard(
                        unitId: unit.unitId,
                        unitLabel: unit.name,
                        lease: (_lease != null && !_leaseIsDraft) ? _lease : null,
                        tenants: tenants,
                      ),
                    ],
                    if (_historyLeases.any((l) => l.startDateEpoch > 0) ||
                        _isManager) ...[
                      const SizedBox(height: 12),
                      _historyCard(unit),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------
  // navigation helper
  // ---------------------------------------------------------------
  Future<void> _open(String route, Object args, {bool reload = false}) async {
    await Navigator.pushNamed(context, route, arguments: args);
    if (!mounted) return;
    if (reload) await context.read<AppSession>().loadOrgScopedData();
    if (mounted) setState(() {});
    _loadInvites();
  }

  void _leaseRoute(UnitModel unit, LeasePageMode mode, {String? leaseId}) {
    _open(
      leaseCreationRoute,
      {
        'unitId': unit.unitId,
        'propertyId': unit.propertyId,
        'mode': mode,
        if (leaseId != null) 'leaseId': leaseId,
      },
    );
  }

  // ---------------------------------------------------------------
  // header
  // ---------------------------------------------------------------
  Widget _header(UnitModel unit, List<TenantModel> tenants) {
    final occupied = _lease != null && !_leaseIsDraft && tenants.isNotEmpty;
    final address =
        unit.address.isNotEmpty ? unit.address : (_property?.address ?? '');
    final city = unit.city.isNotEmpty ? unit.city : (_property?.city ?? '');
    final state = unit.state.isNotEmpty ? unit.state : (_property?.state ?? '');
    final line2 = [city, state].where((e) => e.isNotEmpty).join(', ');
    final description = unit.description.trim();

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: const BoxDecoration(
                  color: AppColors.primarySoft,
                  shape: BoxShape.circle,
                ),
                child: Icon(_iconFor(unit.type), color: AppColors.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(unit.name,
                        style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: AppColors.ink)),
                    Text(
                      [if (_property != null) _property!.name, unit.type]
                          .where((e) => e.isNotEmpty)
                          .join(' · '),
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
              _chip(
                occupied ? 'Occupied' : 'Vacant',
                occupied ? AppColors.positive : AppColors.warning,
                occupied ? AppColors.positiveSoft : AppColors.warningSoft,
              ),
            ],
          ),
          if (address.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.location_on_outlined,
                    size: 16, color: AppColors.muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    line2.isEmpty ? address : '$address, $line2',
                    style: const TextStyle(fontSize: 13, color: AppColors.body),
                  ),
                ),
              ],
            ),
          ],
          if (description.isNotEmpty) ...[
            const SizedBox(height: 10),
            InkWell(
              onTap: () =>
                  setState(() => _showFullDescription = !_showFullDescription),
              child: Text(
                description,
                maxLines: _showFullDescription ? null : 2,
                overflow: _showFullDescription
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 13, color: AppColors.body, height: 1.35),
              ),
            ),
            if (description.length > 90 || description.contains('\n'))
              InkWell(
                onTap: () => setState(
                    () => _showFullDescription = !_showFullDescription),
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(_showFullDescription ? 'Less' : 'More',
                      style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary)),
                ),
              ),
          ],
        ],
      ),
    );
  }

  IconData _iconFor(String type) {
    switch (type.toLowerCase()) {
      case 'parking':
        return Icons.local_parking;
      case 'garage':
        return Icons.garage_outlined;
      case 'storage':
        return Icons.inventory_2_outlined;
      case 'commercial':
      case 'store front':
        return Icons.storefront_outlined;
      default:
        return Icons.apartment_outlined;
    }
  }

  // ---------------------------------------------------------------
  // stats (tap to edit size / rooms)
  // ---------------------------------------------------------------
  Widget _stats(UnitModel unit) {
    final tiles = <Widget>[
      if (_lease != null && _lease!.rentAmount > 0)
        _stat(Icons.payments_outlined, _money.format(_lease!.rentAmount), 'Rent'),
      if (_isResidential) ...[
        _stat(Icons.bed_outlined, _num(unit.bedrooms?.toDouble(), 0), 'Beds'),
        _stat(Icons.bathtub_outlined, _num(unit.bathrooms, 1), 'Baths'),
      ],
      _stat(Icons.square_foot, _num(unit.sqft, 0), 'Sq ft'),
    ];

    return _card(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _open(unitMetricsRoute, unit.unitId, reload: true),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
          child: Row(
            children: [
              for (final t in tiles) Expanded(child: t),
              const Icon(Icons.chevron_right, size: 20, color: AppColors.muted),
            ],
          ),
        ),
      ),
    );
  }

  String _num(double? v, int digits) =>
      (v == null || v == 0) ? '—' : v.toStringAsFixed(digits);

  Widget _stat(IconData icon, String value, String label) {
    return Column(
      children: [
        Icon(icon, size: 20, color: AppColors.primary),
        const SizedBox(height: 4),
        Text(value,
            style: const TextStyle(
                fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.ink)),
        Text(label,
            style: const TextStyle(fontSize: 11.5, color: AppColors.muted)),
      ],
    );
  }

  // ---------------------------------------------------------------
  // lease
  // ---------------------------------------------------------------
  Widget _leaseSection(UnitModel unit, List<TenantModel> tenants) {
    final lease = _lease;
    if (lease == null) {
      final empty = _emptyState(
        icon: Icons.description_outlined,
        title: 'No active lease',
        text: 'This unit is vacant. Add a lease to start collecting rent.',
        button: 'Add lease',
        onPressed: () => _leaseRoute(unit, LeasePageMode.newMode),
      );
      if (unit.leaseHistory.isEmpty) return empty;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          empty,
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => showLeaseActivity(context,
                  unit: unit, leaseId: unit.leaseHistory.last),
              icon: const Icon(Icons.undo, size: 18),
              label: const Text('Undo last lease change'),
            ),
          ),
        ],
      );
    }
    if (_leaseIsDraft) {
      return _emptyState(
        icon: Icons.edit_calendar_outlined,
        title: 'Rent set to ${_money.format(lease.rentAmount)}',
        text: 'Add the lease dates and tenants to finish the lease.',
        button: 'Finish lease',
        onPressed: () =>
            _leaseRoute(unit, LeasePageMode.editMode, leaseId: lease.leaseId),
      );
    }
    return _leaseCard(unit, lease, tenants);
  }

  Widget _leaseCard(UnitModel unit, LeaseDetailsModel lease, List<TenantModel> tenants) {
    final start = DateTime.fromMillisecondsSinceEpoch(lease.startDateEpoch);
    final end = DateTime.fromMillisecondsSinceEpoch(lease.endDateEpoch);
    final days = _daysLeft;

    late final String statusText;
    late final Color fg;
    late final Color bg;
    if (_monthToMonth) {
      statusText = 'Month to month';
      fg = AppColors.primary;
      bg = AppColors.primarySoft;
    } else if (days == null) {
      statusText = 'Active';
      fg = AppColors.positive;
      bg = AppColors.positiveSoft;
    } else if (days < 0) {
      statusText = 'Expired';
      fg = AppColors.danger;
      bg = AppColors.dangerSoft;
    } else if (lease.status == 'ending') {
      statusText = 'Ending ${_date.format(end)}';
      fg = AppColors.warning;
      bg = AppColors.warningSoft;
    } else if (days <= 60) {
      statusText = 'Ends in $days day${days == 1 ? '' : 's'}';
      fg = AppColors.warning;
      bg = AppColors.warningSoft;
    } else {
      statusText = 'Active';
      fg = AppColors.positive;
      bg = AppColors.positiveSoft;
    }

    double? elapsed;
    if (!_monthToMonth && lease.endDateEpoch > lease.startDateEpoch) {
      final total = end.difference(start).inDays;
      if (total > 0) {
        elapsed = (DateTime.now().difference(start).inDays / total).clamp(0.0, 1.0);
      }
    }

    return _card(
      child: InkWell(
        onTap: () =>
            _leaseRoute(unit, LeasePageMode.readMode, leaseId: lease.leaseId),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text('Lease',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: AppColors.ink)),
                ),
                _chip(statusText, fg, bg),
              ],
            ),
            if (!_monthToMonth && lease.endDateEpoch > 0) ...[
              const SizedBox(height: 4),
              Text('${_date.format(start)}  →  ${_date.format(end)}',
                  style: const TextStyle(fontSize: 13, color: AppColors.body)),
              if (elapsed != null) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: elapsed,
                    minHeight: 6,
                    backgroundColor: AppColors.border,
                    valueColor: AlwaysStoppedAnimation(fg),
                  ),
                ),
              ],
            ],
            const SizedBox(height: 10),
            _kv('Lease type', _monthToMonth ? 'Month to month' : 'Fixed term'),
            if (!_monthToMonth && lease.endDateEpoch > 0)
              _kv('Expires in', _remainingDisplay(), valueColor: fg),
            _kv('Rent', _money.format(lease.rentAmount),
                valueColor: AppColors.positive, bold: true),
            _kv('Deposit', _money.format(lease.securityDeposit),
                valueColor: AppColors.positive, bold: true),
            if (lease.rentDueDate != null)
              _kv('Rent due', '${_ordinal(lease.rentDueDate!)} of each month'),
            const SizedBox(height: 12),
            // Adding the tenant is part of setting up the lease.
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: tenants.isEmpty
                    ? AppColors.warningSoft
                    : AppColors.primarySoft,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.groups_outlined,
                      color: tenants.isEmpty
                          ? AppColors.warning
                          : AppColors.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      tenants.isEmpty
                          ? 'No tenant on this lease yet'
                          : '${tenants.length} tenant${tenants.length == 1 ? '' : 's'} on this lease',
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, color: AppColors.ink),
                    ),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 14)),
                    onPressed: () => _open(tenantCreationRoute, {
                      'tenantId': '',
                      'leaseId': lease.leaseId,
                      'mode': TenantPageMode.create,
                    }),
                    icon: const Icon(Icons.person_add_alt_1, size: 18),
                    label: const Text('Add tenant'),
                  ),
                ],
              ),
            ),
            const Divider(height: 20),
            Row(
              children: [
                FilledButton.tonal(
                  onPressed: () => _leaseAction('edit', unit, lease, tenants),
                  child: const Text('Edit lease'),
                ),
                const Spacer(),
                PopupMenuButton<String>(
                  tooltip: 'More lease actions',
                  onSelected: (v) => _leaseAction(v, unit, lease, tenants),
                  itemBuilder: (_) => [
                    if (lease.status == 'ending')
                      const PopupMenuItem(
                          value: 'cancel_end', child: MenuRow(Icons.undo, 'Cancel lease ending')),
                    const PopupMenuItem(
                        value: 'activity', child: MenuRow(Icons.history, 'Lease activity & undo')),
                    const PopupMenuItem(value: 'new', child: MenuRow(Icons.autorenew, 'Renew or start a new lease')),
                    PopupMenuItem(
                      value: 'end',
                      child: MenuRow(Icons.event_busy, 'End lease', danger: true),
                    ),
                    PopupMenuItem(
                      value: 'eviction',
                      child: MenuRow(Icons.gavel, 'Start eviction', danger: true),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _leaseAction(String v, UnitModel unit, LeaseDetailsModel lease,
      List<TenantModel> tenants) async {
    switch (v) {
      case 'edit':
        _leaseRoute(unit, LeasePageMode.editMode, leaseId: lease.leaseId);
        break;
      case 'new':
        _leaseRoute(unit, LeasePageMode.newMode);
        break;
      case 'end':
        await _endLease(unit, lease, tenants);
        break;
      case 'cancel_end':
        await cancelScheduledEnd(context, unit, lease);
        break;
      case 'activity':
        await showLeaseActivity(context, unit: unit, leaseId: lease.leaseId);
        break;
      case 'eviction':
        await _startEviction(unit, lease, tenants);
        break;
    }
  }

  /// Opens the unit's open eviction case, or starts a new one.
  Future<void> _startEviction(
      UnitModel unit, LeaseDetailsModel lease, List<TenantModel> tenants) async {
    final orgId = context.read<AppSession>().activeOrgId;
    if (orgId == null) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final open = await EvictionRepository().activeForUnit(orgId, unit.unitId);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => open != null
              ? EvictionCasePage(caseId: open.caseId)
              : StartEvictionPage(unit: unit, lease: lease, tenants: tenants),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _endLease(
      UnitModel unit, LeaseDetailsModel lease, List<TenantModel> tenants) async {
    var endDate = DateTime.now();
    endDate = DateTime(endDate.year, endDate.month, endDate.day);
    final names = tenants.isNotEmpty
        ? tenants.map((t) => t.name).join(', ')
        : 'this unit';

    final picked = await showDialog<DateTime>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('End lease'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('End the lease for $names on ${unit.name}?'),
              const SizedBox(height: 8),
              const Text(
                'The unit becomes vacant on the end date and no more rent is '
                'charged after it. If the date is in the future, the unit stays '
                'occupied until then. The lease, its tenants and their payment '
                'history are kept.',
                style: TextStyle(fontSize: 13, color: AppColors.muted),
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: () async {
                  final d = await showDatePicker(
                    context: ctx,
                    initialDate: endDate,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (d != null) setLocal(() => endDate = d);
                },
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Lease ends on',
                    isDense: true,
                    border: OutlineInputBorder(),
                    suffixIcon: Icon(Icons.calendar_today_outlined, size: 18),
                  ),
                  child: Text(_date.format(endDate)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
              onPressed: () => Navigator.pop(ctx, endDate),
              child: const Text('End lease'),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final nowD = DateTime.now();
    final future = DateTime(picked.year, picked.month, picked.day)
        .isAfter(DateTime(nowD.year, nowD.month, nowD.day));
    if (future) {
      try {
        await Provider.of<UnitService>(context, listen: false)
            .vacateUnit(unit, lease, endDate: picked);
        messenger.showSnackBar(SnackBar(
            content: Text('Lease will end on ${_date.format(picked)}. '
                '${unit.name} stays occupied until then.')));
      } catch (e) {
        messenger.showSnackBar(
            SnackBar(content: Text('Could not end the lease: $e')));
      }
      return;
    }
    try {
      // Pending invitations for this unit are no longer valid.
      final tenantService = context.read<TenantService>();
      final orgId = context.read<AppSession>().activeOrgId!;
      for (final t in tenants) {
        try {
          await tenantService.cancelInvite(
              orgId: orgId, unitId: unit.unitId, email: t.email);
        } catch (_) {}
      }
      if (!mounted) return;
      await Provider.of<UnitService>(context, listen: false)
          .vacateUnit(unit, lease, endDate: picked);
      _loadInvites();
      // Plan automatic deletion of the tenants' documents (never blocks ending the lease).
      var planned = 0;
      try {
        planned = await RetentionService().scheduleAfterMoveOut(
          orgId: orgId,
          tenantIds: tenants.map((t) => t.tenantId),
          moveOut: picked,
        );
      } catch (_) {}
      messenger.showSnackBar(SnackBar(
          content: Text('Lease ended. ${unit.name} is now vacant.'
              '${planned > 0 ? ' $planned document${planned == 1 ? '' : 's'} will be removed automatically after the retention period.' : ''}')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not end the lease: $e')));
    }
  }

  String _remainingDisplay() {
    final l = _lease!;
    final diff = DateTime.fromMillisecondsSinceEpoch(l.endDateEpoch)
        .difference(DateTime.now())
        .inDays;
    if (diff < 0) {
      if (diff > -30) return '${diff.abs()} days ago';
      final m = (diff.abs() / 30).floor();
      return '$m month${m == 1 ? '' : 's'} ago';
    }
    if (diff <= 60) return '$diff days';
    return '${(diff / 30).floor()} months';
  }

  // ---------------------------------------------------------------
  // tenants
  // ---------------------------------------------------------------
  Widget _tenantsCard(List<TenantModel> tenants) {
    final lease = _lease!;
    final ids = lease.tenantIds.toList()
      ..sort((a, b) {
        final ra = lease.tenantRoles[a] ?? 'Occupant';
        final rb = lease.tenantRoles[b] ?? 'Occupant';
        if (ra == 'Lease Holder' && rb != 'Lease Holder') return -1;
        if (rb == 'Lease Holder' && ra != 'Lease Holder') return 1;
        return 0;
      });
    final session = context.read<AppSession>();

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Tenants',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink)),
              ),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 12)),
                onPressed: () => _open(tenantCreationRoute, {
                  'tenantId': '',
                  'leaseId': lease.leaseId,
                  'mode': TenantPageMode.create,
                }),
                icon: const Icon(Icons.person_add_alt_1, size: 18),
                label: const Text('Add tenant'),
              ),
            ],
          ),
          if (ids.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('No tenants on this lease yet.',
                  style: TextStyle(color: AppColors.muted)),
            ),
          for (var i = 0; i < ids.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _tenantRow(
              id: ids[i],
              tenant: session.tenantCache[ids[i]],
              role: lease.tenantRoles[ids[i]] ?? 'Occupant',
            ),
          ],
        ],
      ),
    );
  }

  Widget _tenantRow({
    required String id,
    required TenantModel? tenant,
    required String role,
  }) {
    final name = tenant?.name ??
        (id.startsWith('temp_') ? 'New tenant' : 'Unknown tenant');
    final phone = tenant?.phone ?? '';
    final email = tenant?.email ?? '';

    return InkWell(
      onTap: () => _open(tenantCreationRoute, {
        'tenantId': id,
        'leaseId': _lease!.leaseId,
        'mode': TenantPageMode.view,
      }),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: AppColors.primarySoft,
              child: Text(_initials(name),
                  style: const TextStyle(
                      color: AppColors.primary, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, color: AppColors.ink)),
                  Text.rich(TextSpan(
                    style: const TextStyle(fontSize: 12, color: AppColors.muted),
                    children: [
                      TextSpan(text: role),
                      if (_inviteLabel(email) != null) ...[
                        const TextSpan(text: '  ·  '),
                        TextSpan(
                          text: _inviteLabel(email)!.$1,
                          style: TextStyle(
                              color: _inviteLabel(email)!.$2,
                              fontWeight: FontWeight.w600),
                        ),
                      ],
                    ],
                  )),
                ],
              ),
            ),
            if (tenant != null &&
                email.isNotEmpty &&
                !_invites.containsKey(email.trim().toLowerCase()))
              _iconAction(Icons.person_add_alt, 'Invite to the app',
                  () => _inviteTenant(tenant)),
            if (phone.isNotEmpty) ...[
              _iconAction(Icons.phone_outlined, 'Call', () => _launch('tel:${_dial(phone)}')),
              _iconAction(Icons.sms_outlined, 'Text', () => _launch('sms:${_dial(phone)}')),
            ],
            if (email.isNotEmpty)
              _iconAction(Icons.mail_outline, 'Email', () => _launch('mailto:$email')),
          ],
        ),
      ),
    );
  }

  (String, Color)? _inviteLabel(String email) {
    switch (_invites[email.trim().toLowerCase()]) {
      case 'joined':
        return ('In the app', AppColors.positive);
      case 'invited':
        return ('Invited', AppColors.warning);
      case 'declined':
        return ('Declined invite', AppColors.danger);
      default:
        return null;
    }
  }

  Widget _iconAction(IconData icon, String tip, VoidCallback onTap) =>
      IconButton(
        tooltip: tip,
        visualDensity: VisualDensity.compact,
        icon: Icon(icon, size: 20, color: AppColors.primary),
        onPressed: onTap,
      );

  /// "(555) 123-4567" -> "5551234567"
  String _dial(String p) => p.replaceAll(RegExp(r'[^\d+]'), '');

  Future<void> _launch(String uri) async {
    try {
      await launchUrl(Uri.parse(uri));
    } catch (_) {}
  }

  String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts[0][0].toUpperCase();
    return (parts[0][0] + parts[1][0]).toUpperCase();
  }

  // ---------------------------------------------------------------
  // more lease details
  // ---------------------------------------------------------------
  /// Late fee and utilities are settings you rarely look at, so they share one
  /// closed card with a one-line summary. Open it for the detail; one button
  /// inside edits them on the lease form.
  Widget _termsCard(UnitModel unit) {
    final l = _lease!;
    final hasFee = l.lateFeeAmount > 0;
    final fee = l.lateFeeType == 'calculated'
        ? '${_trim(l.lateFeeAmount)}% of rent'
        : _money.format(l.lateFeeAmount);
    final lateSummary = hasFee
        ? 'Late fee $fee after ${l.gracePeriodDays} day${l.gracePeriodDays == 1 ? '' : 's'}'
        : 'No late fee';

    final rows = <(String, String)>[
      ('Electricity', l.electricity),
      ('Gas', l.gas),
      ('Heating', l.heat),
      ('Water', l.water),
      ('Sewer', l.sewer),
      ('Waste', l.trash),
    ];
    final tenantPays =
        rows.where((r) => r.$2 == 'tenant').map((r) => r.$1.toLowerCase());
    final utilSummary = tenantPays.isEmpty
        ? 'owner pays utilities'
        : 'tenant pays ${tenantPays.join(', ')}';

    return _collapsible(
      title: 'Late fee & utilities',
      summary: '$lateSummary · $utilSummary',
      children: [
        _sectionTitle('Late fee'),
        _kv('Type', l.lateFeeType == 'calculated' ? '% of rent' : 'Flat amount'),
        _kv('Amount', hasFee ? fee : '—'),
        _kv('Grace period',
            '${l.gracePeriodDays} day${l.gracePeriodDays == 1 ? '' : 's'}'),
        const SizedBox(height: 8),
        _sectionTitle('Utilities'),
        for (final r in rows)
          _kv(r.$1, r.$2 == 'tenant' ? 'Tenant pays' : 'Owner pays'),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () =>
                _leaseRoute(unit, LeasePageMode.editMode, leaseId: l.leaseId),
            child: const Text('Change these on the lease'),
          ),
        ),
      ],
    );
  }

  String _trim(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  Widget _collapsible({
    required String title,
    required String summary,
    required List<Widget> children,
  }) {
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
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          title: Text(title,
              style: const TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.ink)),
          subtitle: Text(summary,
              style: const TextStyle(fontSize: 12.5, color: AppColors.muted)),
          children: children,
        ),
      ),
    );
  }

  Widget _appliancesCard(UnitModel unit) {
    Widget item(String label, bool on) => Chip(
          avatar: Icon(on ? Icons.check_circle : Icons.cancel_outlined,
              size: 16, color: on ? AppColors.positive : AppColors.muted),
          label: Text(label),
          visualDensity: VisualDensity.compact,
          backgroundColor: on ? AppColors.positiveSoft : AppColors.bg,
          side: BorderSide.none,
        );

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle('Appliances'),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              item('Refrigerator', unit.hasRefrigerator),
              item('Stove', unit.hasStove),
              item('Dishwasher', unit.hasDishwasher),
              item('Microwave', unit.hasMicrowave),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------
  // small pieces
  // ---------------------------------------------------------------
  Widget _emptyState({
    required IconData icon,
    required String title,
    required String text,
    required String button,
    required VoidCallback onPressed,
  }) {
    return _card(
      child: Column(
        children: [
          Icon(icon, size: 34, color: AppColors.muted),
          const SizedBox(height: 8),
          Text(title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.ink)),
          const SizedBox(height: 4),
          Text(text,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: AppColors.muted)),
          const SizedBox(height: 12),
          FilledButton(onPressed: onPressed, child: Text(button)),
        ],
      ),
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(t,
            style: const TextStyle(
                fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.ink)),
      );

  Widget _kv(String k, String v, {Color? valueColor, bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(k, style: const TextStyle(fontSize: 13.5, color: AppColors.muted)),
          Flexible(
            child: Text(
              v.isEmpty ? '—' : v,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
                color: valueColor ?? AppColors.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String text, Color fg, Color bg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration:
            BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
        child: Text(text,
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w700, color: fg)),
      );

  Widget _card({required Widget child, EdgeInsets? padding}) => Material(
        color: AppColors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: AppColors.border),
        ),
        child: Padding(
          padding: padding ?? const EdgeInsets.all(14),
          child: child,
        ),
      );
}

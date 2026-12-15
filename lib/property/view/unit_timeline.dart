import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:my_app/documents/domain/org_document.dart';
import 'package:my_app/issues/domain/issue_model.dart';
import 'package:my_app/issues/view/issue_style.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/theme/app_colors.dart';

/// One vertical timeline for a unit: leases (spans of time) and events
/// (maintenance now, inspections and others later) with filter chips.
///
/// How to use it (see the bottom of this file for the unit screen wiring):
///   final entries = [
///     ...UnitTimelineBuilder.leases(leases, currentLeaseId: unit.currentLeaseId,
///         tenantName: nameOf, onOpen: (l) => _leaseRoute(...)),
///     ...UnitTimelineBuilder.issues(issues, leases: leases, tenantName: nameOf,
///         onOpen: (i) => openIssue(i)),
///   ];
///   UnitTimeline(entries: entries)
///
/// Adding a new kind of event later (inspection, move-in checklist, rent
/// change...) means: add a value to [TimelineKind] and write one more builder
/// that returns [TimelineEntry]s. The widget itself does not change.

/// Order = the order of the filter chips: leases, payments, inspections,
/// maintenance.
enum TimelineKind { lease, payment, inspection, maintenance }

extension TimelineKindX on TimelineKind {
  String get label => switch (this) {
        TimelineKind.lease => 'Leases',
        TimelineKind.payment => 'Payments',
        TimelineKind.inspection => 'Inspections',
        TimelineKind.maintenance => 'Maintenance',
      };

  IconData get icon => switch (this) {
        TimelineKind.lease => Icons.key_outlined,
        TimelineKind.payment => Icons.payments_outlined,
        TimelineKind.inspection => Icons.fact_check_outlined,
        TimelineKind.maintenance => Icons.build_outlined,
      };

  Color get color => switch (this) {
        TimelineKind.lease => AppColors.primary,
        TimelineKind.payment => const Color(0xFF2563EB),
        TimelineKind.inspection => const Color(0xFF0F766E),
        TimelineKind.maintenance => AppColors.warning,
      };
}

typedef TimelineChip = ({String text, Color fg, Color bg});

class TimelineEntry {
  final String id;
  final TimelineKind kind;

  /// Sort key and the date shown. For a lease this is the start date.
  final int startEpoch;

  /// Leases only: when it ended (null = open ended).
  final int? endEpoch;

  final String title;
  final String? subtitle;
  final String? meta;
  final List<TimelineChip> chips;

  /// Highlights the card (the lease that is running now).
  final bool emphasized;
  final VoidCallback? onTap;

  const TimelineEntry({
    required this.id,
    required this.kind,
    required this.startEpoch,
    required this.title,
    this.endEpoch,
    this.subtitle,
    this.meta,
    this.chips = const [],
    this.emphasized = false,
    this.onTap,
  });
}

class UnitTimelineBuilder {
  UnitTimelineBuilder._();

  static final _d = DateFormat('MMM d, yyyy');
  static final _money = NumberFormat.currency(symbol: '\$', decimalDigits: 0);

  /// Names of the lease's tenants, lease holders first.
  static String _tenants(
      LeaseDetailsModel l, String Function(String tenantId) tenantName) {
    final ids = [...l.tenantIds];
    ids.sort((a, b) {
      final ra = l.tenantRoles['t_$a'] ?? l.tenantRoles[a] ?? '';
      final rb = l.tenantRoles['t_$b'] ?? l.tenantRoles[b] ?? '';
      if (ra == 'Lease Holder' && rb != 'Lease Holder') return -1;
      if (rb == 'Lease Holder' && ra != 'Lease Holder') return 1;
      return 0;
    });
    final names = ids.map(tenantName).where((n) => n.isNotEmpty).toList();
    if (names.isEmpty) return 'No tenant recorded';
    return names.length <= 2
        ? names.join(' & ')
        : '${names.first} +${names.length - 1}';
  }

  static String _duration(int startEpoch, int endEpoch) {
    final days = DateTime.fromMillisecondsSinceEpoch(endEpoch)
        .difference(DateTime.fromMillisecondsSinceEpoch(startEpoch))
        .inDays;
    if (days < 45) return '$days days';
    final months = (days / 30.4).round();
    if (months < 24) return '$months months';
    final years = months / 12;
    return '${years.toStringAsFixed(years == years.roundToDouble() ? 0 : 1)} years';
  }

  static List<TimelineEntry> leases(
    List<LeaseDetailsModel> leases, {
    required String? currentLeaseId,
    required String Function(String tenantId) tenantName,
    void Function(LeaseDetailsModel lease)? onOpen,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final out = <TimelineEntry>[];
    for (final l in leases) {
      if (l.isDeleted) continue;
      if (l.startDateEpoch <= 0) continue; // draft lease: no dates yet

      final isCurrent = l.leaseId == currentLeaseId;
      final upcoming = !isCurrent && l.startDateEpoch > now;
      final m2m = (l.leaseType ?? '').toUpperCase() == 'M2M';

      final status = isCurrent
          ? 'Current'
          : upcoming
              ? 'Upcoming'
              : 'Ended';
      final chip = isCurrent
          ? (text: status, fg: AppColors.positive, bg: AppColors.positiveSoft)
          : upcoming
              ? (text: status, fg: AppColors.primary, bg: AppColors.primarySoft)
              : (text: status, fg: AppColors.muted, bg: AppColors.border);

      final endText = m2m && isCurrent
          ? 'Month to month'
          : (l.endDateEpoch > 0 ? _d.format(DateTime.fromMillisecondsSinceEpoch(l.endDateEpoch)) : 'open');
      final span = (l.endDateEpoch > l.startDateEpoch)
          ? _duration(l.startDateEpoch, l.endDateEpoch)
          : null;

      out.add(TimelineEntry(
        id: 'lease_${l.leaseId}',
        kind: TimelineKind.lease,
        startEpoch: l.startDateEpoch,
        endEpoch: l.endDateEpoch > 0 ? l.endDateEpoch : null,
        title: _tenants(l, tenantName),
        subtitle:
            '${_d.format(DateTime.fromMillisecondsSinceEpoch(l.startDateEpoch))} → $endText',
        meta: [
          if (l.rentAmount > 0) '${_money.format(l.rentAmount)}/mo',
          if (span != null) span,
        ].join(' · '),
        chips: [chip],
        emphasized: isCurrent,
        onTap: onOpen == null ? null : () => onOpen(l),
      ));
    }
    return out;
  }

  /// Money received, plus charges other than routine rent (late fees,
  /// utilities, damage, adjustments). The monthly rent charge is left out: it
  /// would add one line per month and bury everything else. The Payments
  /// screen has the full ledger.
  static List<TimelineEntry> payments(
    List<PaymentModel> payments, {
    required String Function(String tenantId) tenantName,
    void Function(PaymentModel payment)? onOpen,
  }) {
    String money(double v) => NumberFormat.currency(
            symbol: '\$', decimalDigits: v == v.roundToDouble() ? 0 : 2)
        .format(v);

    final out = <TimelineEntry>[];
    for (final p in payments) {
      if (p.isDeleted || const {'void', 'deleted', 'archived'}.contains(p.status)) {
        continue;
      }
      if (p.effectiveDateEpoch <= 0) continue;
      final received = p.transactionType == 'credit';
      final isRent = p.paymentType.toLowerCase() == 'rent';
      if (!received && isRent) continue;
      // (a rent credit is stored as 'credit' so it shows here, labelled below)

      // Payment dates are stored as UTC midnight-ish: read the UTC calendar
      // day, then use that day in local time so it never shifts.
      final eff =
          DateTime.fromMillisecondsSinceEpoch(p.effectiveDateEpoch, isUtc: true);
      final day = DateTime(eff.year, eff.month, eff.day).millisecondsSinceEpoch;

      final who = (p.tenantId ?? '').isEmpty ? '' : tenantName(p.tenantId!);
      out.add(TimelineEntry(
        id: 'pay_${p.paymentId}',
        kind: TimelineKind.payment,
        startEpoch: day,
        title: p.paymentType == 'Rent Credit'
            ? '${money(p.amount)} rent credit'
            : received
            ? '${money(p.amount)} received'
            : '${money(p.amount)} ${p.paymentType.toLowerCase()} charge',
        subtitle: [
          if (p.paymentType.isNotEmpty) p.paymentType,
          if (who.isNotEmpty) who,
        ].join(' · '),
        meta: p.note.trim().isEmpty ? null : p.note.trim(),
        chips: [
          received
              ? (text: 'Received', fg: AppColors.positive, bg: AppColors.positiveSoft)
              : (text: 'Charge', fg: AppColors.warning, bg: AppColors.warningSoft),
        ],
        onTap: onOpen == null ? null : () => onOpen(p),
      ));
    }
    return out;
  }

  /// Inspection documents filed against the unit (Documents > type
  /// "Inspection / move-in"). Dated by upload. A dedicated inspection record
  /// (date, result, checklist) can replace this later without touching the
  /// widget.
  static List<TimelineEntry> inspections(
    List<OrgDocument> docs, {
    void Function(OrgDocument doc)? onOpen,
  }) {
    return [
      for (final d in docs)
        if (d.type == DocType.inspection && d.uploadedAt > 0)
          TimelineEntry(
            id: 'insp_${d.docId}',
            kind: TimelineKind.inspection,
            startEpoch: d.uploadedAt,
            title: d.title.isEmpty ? (d.fileName.isEmpty ? 'Inspection' : d.fileName) : d.title,
            subtitle: [
              'Inspection',
              if (d.uploadedByName.isNotEmpty) 'added by ${d.uploadedByName}',
            ].join(' · '),
            meta: d.fileName.isEmpty || d.fileName == d.title ? null : d.fileName,
            onTap: onOpen == null ? null : () => onOpen(d),
          ),
    ];
  }

  static List<TimelineEntry> issues(
    List<IssueModel> issues, {
    required List<LeaseDetailsModel> leases,
    required String Function(String tenantId) tenantName,
    void Function(IssueModel issue)? onOpen,
  }) {
    // Which lease was running when the issue was logged.
    LeaseDetailsModel? leaseAt(int epoch) {
      for (final l in leases) {
        if (l.isDeleted || l.startDateEpoch <= 0) continue;
        final end = l.endDateEpoch > 0 ? l.endDateEpoch : 1 << 62;
        if (epoch >= l.startDateEpoch && epoch <= end) return l;
      }
      return null;
    }

    final out = <TimelineEntry>[];
    for (final i in issues) {
      if (i.isDeleted) continue;
      final during = leaseAt(i.createdAtEpoch);
      final pill = IssueStyle.status(i.status);
      final who = [
        if (i.category.isNotEmpty) i.category,
        if (i.contractorName.isNotEmpty) i.contractorName,
        if (during != null) 'during ${_tenants(during, tenantName)}',
      ].join(' · ');

      final done = i.completedAtEpoch;
      out.add(TimelineEntry(
        id: 'issue_${i.issueId}',
        kind: TimelineKind.maintenance,
        startEpoch: i.createdAtEpoch,
        title: i.title,
        subtitle: who.isEmpty ? null : who,
        meta: [
          if (done != null)
            'Completed ${_d.format(DateTime.fromMillisecondsSinceEpoch(done))}',
          if (i.cost > 0) _money.format(i.cost),
        ].join(' · '),
        chips: [(text: i.status, fg: pill.fg, bg: pill.bg)],
        onTap: onOpen == null ? null : () => onOpen(i),
      ));
    }
    return out;
  }
}

class UnitTimeline extends StatefulWidget {
  final List<TimelineEntry> entries;

  /// Entries shown before "Show more".
  final int pageSize;

  const UnitTimeline({super.key, required this.entries, this.pageSize = 15});

  @override
  State<UnitTimeline> createState() => _UnitTimelineState();
}

class _UnitTimelineState extends State<UnitTimeline> {
  static final _d = DateFormat('MMM d, yyyy');

  /// Kinds hidden by the user. Empty = everything shown.
  final Set<TimelineKind> _hidden = {};
  bool _newestFirst = true;
  int _shown = 0;

  @override
  void initState() {
    super.initState();
    _shown = widget.pageSize;
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.entries;
    final counts = <TimelineKind, int>{};
    for (final e in all) {
      counts[e.kind] = (counts[e.kind] ?? 0) + 1;
    }
    final kinds = TimelineKind.values.where(counts.containsKey).toList();

    final visible = all.where((e) => !_hidden.contains(e.kind)).toList()
      ..sort((a, b) => _newestFirst
          ? b.startEpoch.compareTo(a.startEpoch)
          : a.startEpoch.compareTo(b.startEpoch));
    final page = visible.take(_shown).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  // filters only make sense with more than one kind of entry
                  if (kinds.length > 1)
                  for (final k in kinds)
                    FilterChip(
                      avatar: Icon(k.icon,
                          size: 16,
                          color: _hidden.contains(k) ? AppColors.muted : k.color),
                      label: Text('${k.label} (${counts[k]})'),
                      selected: !_hidden.contains(k),
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      onSelected: (on) => setState(() {
                        on ? _hidden.remove(k) : _hidden.add(k);
                        _shown = widget.pageSize;
                      }),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: _newestFirst ? 'Newest first' : 'Oldest first',
              icon: Icon(_newestFirst ? Icons.arrow_downward : Icons.arrow_upward,
                  size: 18),
              onPressed: () => setState(() => _newestFirst = !_newestFirst),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (page.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: Text('Nothing to show for this filter.',
                  style: TextStyle(color: AppColors.muted)),
            ),
          )
        else
          for (var i = 0; i < page.length; i++) ...[
            if (i == 0 || _year(page[i]) != _year(page[i - 1]))
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : 6, bottom: 6, left: 2),
                child: Text('${_year(page[i])}',
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: AppColors.muted)),
              ),
            _row(page[i], isLast: i == page.length - 1 && visible.length <= _shown),
          ],
        if (visible.length > _shown)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _shown += widget.pageSize),
              child: Text('Show more (${visible.length - _shown} left)'),
            ),
          ),
      ],
    );
  }

  static int _year(TimelineEntry e) =>
      DateTime.fromMillisecondsSinceEpoch(e.startEpoch).year;

  Widget _row(TimelineEntry e, {required bool isLast}) {
    final isLease = e.kind == TimelineKind.lease;
    final color = e.kind.color;

    // A Stack (not IntrinsicHeight): the card text wraps, and IntrinsicHeight
    // measured it unwrapped, which overflowed the row.
    final dot = isLease ? 22.0 : 12.0;
    return Stack(
      children: [
        if (!isLast)
          Positioned(
            left: 14,
            top: 10,
            bottom: 0,
            child: Container(width: 2, color: AppColors.border),
          ),
        Positioned(
          left: (30 - dot) / 2,
          top: 10,
          child: Container(
            width: dot,
            height: dot,
            decoration: BoxDecoration(
              color: isLease ? color : AppColors.surface,
              shape: BoxShape.circle,
              border: Border.all(color: color, width: 2),
            ),
            child: isLease
                ? Icon(e.kind.icon, size: 13, color: Colors.white)
                : null,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 30),
          child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Material(
                color: e.emphasized ? AppColors.primarySoft : AppColors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                      color: e.emphasized ? AppColors.primary : AppColors.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: e.onTap,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(12, isLease ? 12 : 9, 12, isLease ? 12 : 9),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                e.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: isLease ? 15 : 14,
                                  fontWeight: isLease ? FontWeight.w800 : FontWeight.w700,
                                  color: AppColors.ink,
                                ),
                              ),
                            ),
                            for (final c in e.chips) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: c.bg,
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(c.text,
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: c.fg)),
                              ),
                            ],
                          ],
                        ),
                        if (!isLease)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              _d.format(DateTime.fromMillisecondsSinceEpoch(e.startEpoch)),
                              style: const TextStyle(
                                  fontSize: 12, color: AppColors.muted),
                            ),
                          ),
                        if (e.subtitle != null && e.subtitle!.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(e.subtitle!,
                                style: TextStyle(
                                    fontSize: 13,
                                    color: isLease ? AppColors.body : AppColors.muted)),
                          ),
                        if (e.meta != null && e.meta!.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(e.meta!,
                                style: const TextStyle(
                                    fontSize: 12.5, color: AppColors.muted)),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// WIRING in unit_details_screen.dart (sketch; adjust names to your services)
// ---------------------------------------------------------------------------
//
// 1) State:
//      List<LeaseDetailsModel> _leases = [];
//      List<IssueModel> _issues = [];
//
// 2) Load once (initState post-frame, like _loadInvites):
//      final s = context.read<AppSession>();
//      final orgId = s.activeOrgId!;
//      // source of truth = every lease whose unitId is this unit. The old
//      // `leaseHistory` id list is not on UnitModel and can drift.
//      final leases = await context.read<LeaseDetailsService>()
//          .getLeasesForUnit(orgId, widget.unitId);
//      // issues: read once from your IssueRepository / IssueController stream
//      final issues = (await IssueRepository().watch(orgId).first)
//          .where((i) => i.unitId == widget.unitId).toList();
//      // names of past tenants are usually not in the session cache
//      final missing = {for (final l in leases) ...l.tenantIds}
//          .where((id) => !s.tenantCache.containsKey(id)).toList();
//      if (missing.isNotEmpty) { fetch via the tenant repo getTenantsByIds and
//          s.tenantCache[...] = t; }
//
// 3) Card (reuse your _collapsible / _card helpers):
//      _collapsible(
//        title: 'History',
//        summary: '${_leases.length} leases · ${_issues.length} maintenance',
//        children: [
//          UnitTimeline(entries: [
//            ...UnitTimelineBuilder.leases(_leases,
//                currentLeaseId: unit.currentLeaseId,
//                tenantName: (id) => s.tenantCache[id]?.name ?? '',
//                onOpen: (l) => _leaseRoute(unit, LeasePageMode.readMode, leaseId: l.leaseId)),
//            ...UnitTimelineBuilder.issues(_issues,
//                leases: _leases,
//                tenantName: (id) => s.tenantCache[id]?.name ?? '',
//                onOpen: (i) => Navigator.push(context, MaterialPageRoute(
//                    builder: (_) => IssueDetailPage(ctrl: _issueCtrl, issueId: i.issueId)))),
//          ]),
//        ],
//      )

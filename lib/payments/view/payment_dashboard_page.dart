import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:my_app/property/model/tenant_repository.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../property/domain/property_model.dart';
import '../../route/route_constants.dart';
import '../../session/app_data.dart';
import '../../theme/app_colors.dart';
import '../service/payment_service.dart';
import 'package:my_app/theme/brand_header.dart';

/// Rent collection for one month.
///
/// Conventions (same as the tenant ledger):
///   "debit"  = charge to the tenant, "credit" = money received.
///   Due      = balance forward + rent charged this month
///   Owed     = Due - Received  (positive = tenant still owes)
class PaymentDashboardPage extends StatefulWidget {
  const PaymentDashboardPage({super.key});
  @override
  State<PaymentDashboardPage> createState() => _PaymentDashboardPageState();
}

enum _Filter { all, unpaid, partial, paid }

enum _Status { unpaid, partial, paid, overpaid, none }

class _PaymentDashboardPageState extends State<PaymentDashboardPage> {
  DateTime selectedMonth =
  DateTime(DateTime.now().year, DateTime.now().month, 1);

  late final PaymentService _service;
  late final TenantRepository _tenantService;

  late Future<_MonthData> _future;
  bool _isSearching = false;
  _Filter _filter = _Filter.all;
  final TextEditingController _searchController = TextEditingController();

  final NumberFormat _whole = NumberFormat("#,##0");
  final NumberFormat _cents = NumberFormat("#,##0.00");

  @override
  void initState() {
    super.initState();
    _service = context.read<PaymentService>();
    _tenantService = context.read<TenantRepository>();
    _searchController.addListener(() => setState(() {}));
    _future = _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------------
  // Data (fetched once per month, not on every keystroke / rebuild)
  // ------------------------------------------------------------------

  Future<_MonthData> _load() async {
    final session = context.read<AppSession>();
    final orgId = session.activeOrgId!;

    final payments = await _service.getPaymentsForMonth(
        orgId, selectedMonth.year, selectedMonth.month);
    final ledger = await session.getMonthlyLedger(
        orgId, DateTime(selectedMonth.year, selectedMonth.month - 1, 1));

    // Past tenants that are no longer in the cache (historical months).
    final extra = <String, TenantModel>{};
    for (final p in payments) {
      final tid = p.tenantId;
      if (tid == null || session.tenantCache.containsKey(tid)) continue;
      if (extra.containsKey(tid)) continue;
      final t = await _tenantService.getTenant(orgId, tid);
      if (t != null) extra[tid] = t;
    }

    return _MonthData(
      payments.where((p) => !p.isDeleted && p.status != "void").toList(),
      ledger,
      extra,
    );
  }

  void _reload() => setState(() {
      _future = _load();
    });

  void _changeMonth(int delta) {
    selectedMonth =
        DateTime(selectedMonth.year, selectedMonth.month + delta, 1);
    _reload();
  }

  bool get _isCurrentMonth {
    final now = DateTime.now();
    return now.year == selectedMonth.year && now.month == selectedMonth.month;
  }

  bool _inSelectedMonth(PaymentModel p) {
    final eff =
    DateTime.fromMillisecondsSinceEpoch(p.effectiveDateEpoch, isUtc: true);
    return eff.year == selectedMonth.year && eff.month == selectedMonth.month;
  }

  /// One row per unit+tenant for the selected month.
  ///  * current month  -> units with an active lease
  ///  * earlier months -> whoever has entries that month
  List<_Row> _deriveRows(AppSession session, _MonthData d) {
    final rows = <_Row>[];
    final units = session.unitCache;

    if (_isCurrentMonth) {
      for (final unit in units.values) {
        final lease = session.currentLeaseCache[unit.currentLeaseId];
        if (lease == null || lease.tenantIds.isEmpty) continue;
        final tenantId = lease.tenantIds.first;
        final tenant = session.tenantCache[tenantId];
        if (tenant == null) continue;

        final row = _Row(unit, tenant, tenantId);
        row.opening =
            d.ledger["${unit.unitId}_$tenantId"]?.endingBalance ?? 0;
        for (final p in d.payments) {
          if (p.unitId == unit.unitId) _apply(row, p);
        }
        rows.add(row);
      }
      // A lease that has ended (or a unit that is now vacant) still keeps the
      // payments made this month: show whoever has entries and is not
      // already listed above.
      final have = {for (final r in rows) '${r.unit.unitId}_${r.tenantId}'};
      final extra = <String, _Row>{};
      for (final p in d.payments) {
        final tid = p.tenantId;
        final uid = p.unitId;
        if (tid == null || uid == null || have.contains('${uid}_$tid')) continue;
        final unit = units[uid];
        if (unit == null) continue;
        final tenant = session.tenantCache[tid] ?? d.extraTenants[tid];
        final row = extra.putIfAbsent('${uid}_$tid', () {
          final r = _Row(unit, tenant, tid);
          r.opening = d.ledger['${uid}_$tid']?.endingBalance ?? 0;
          return r;
        });
        _apply(row, p);
      }
      rows.addAll(extra.values.where((r) => r.charged > 0 || r.received > 0));
    } else {
      final byKey = <String, _Row>{};
      for (final p in d.payments) {
        final tid = p.tenantId;
        final uid = p.unitId;
        if (tid == null || uid == null) continue;
        final unit = units[uid];
        if (unit == null) continue;
        final tenant = session.tenantCache[tid] ?? d.extraTenants[tid];
        final row = byKey.putIfAbsent("${uid}_$tid", () {
          final r = _Row(unit, tenant, tid);
          r.opening = d.ledger["${uid}_$tid"]?.endingBalance ?? 0;
          return r;
        });
        _apply(row, p);
      }
      rows.addAll(byKey.values);
    }

    // Keep the unit order of the unit cache.
    final order = <String?, int>{
      for (final e in units.values.toList().asMap().entries)
        e.value.unitId: e.key
    };
    rows.sort((a, b) =>
        (order[a.unit.unitId] ?? 1 << 20).compareTo(order[b.unit.unitId] ?? 1 << 20));
    return rows;
  }

  void _apply(_Row row, PaymentModel p) {
    // Same rule as the tenant's payment history: every charge and payment
    // counts; memo entries (Security Deposit) never touch the balance.
    if (p.paymentType == "Security Deposit" || !_inSelectedMonth(p)) return;
    if (p.paymentType == "Rent Credit") {
      row.charged -= p.amount; // a credit lowers what is due; it is not cash
    } else if (p.transactionType == "debit") {
      row.charged += p.amount;
    } else {
      row.received += p.amount;
    }
  }

  // ------------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------------

  String _money(double v, {bool cents = false}) {
    final f = cents ? _cents : _whole;
    return v < 0 ? "-\$${f.format(-v)}" : "\$${f.format(v)}";
  }

  bool _matches(AppSession session, _Row r) {
    final q = _searchController.text.trim().toLowerCase();
    if (!_isSearching || q.isEmpty) return true;
    final prop =
        session.propertyCache[r.unit.propertyId]?.name.toLowerCase() ?? "";
    return r.unit.name.toLowerCase().contains(q) ||
        (r.tenant?.name ?? "").toLowerCase().contains(q) ||
        prop.contains(q);
  }

  bool _passesFilter(_Row r) {
    switch (_filter) {
      case _Filter.all:
        return true;
      case _Filter.unpaid:
        return r.status == _Status.unpaid;
      case _Filter.partial:
        return r.status == _Status.partial;
      case _Filter.paid:
        return r.status == _Status.paid || r.status == _Status.overpaid;
    }
  }

  // ------------------------------------------------------------------
  // Build
  // ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final session = context.watch<AppSession>();

    return ProfessionalTheme(
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: Column(
          children: [
            _header(),
            Expanded(
              child: FutureBuilder<_MonthData>(
          future: _future,
          builder: (context, snap) {
            if (snap.hasError) {
              return Center(
                  child: Text("Could not load payments\n${snap.error}",
                      textAlign: TextAlign.center));
            }
            if (!snap.hasData) {
              return const Center(child: CircularProgressIndicator());
            }

            final rows = _deriveRows(session, snap.data!);
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: RefreshIndicator(
              onRefresh: () async {
                _reload();
                await _future;
              },
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                children: [
                  _monthNav(),
                  const SizedBox(height: 12),
                  _summaryCard(rows),
                  const SizedBox(height: 14),
                  _filterChips(rows),
                  const SizedBox(height: 14),
                  ..._propertySections(session, rows),
                ],
              ),
            ),
              ),
            );
          },
        )),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    return BrandHeader(
      title: 'Payment Tracker',
      searchField: _isSearching
          ? BrandSearchField(
              controller: _searchController,
              hint: 'Search unit, tenant or property',
            )
          : null,
      actions: [
        IconButton(
          tooltip: _isSearching ? 'Close search' : 'Search',
          icon: Icon(_isSearching ? Icons.close : Icons.search),
          onPressed: () => setState(() {
            if (_isSearching) _searchController.clear();
            _isSearching = !_isSearching;
          }),
        ),
      ],
    );
  }

  Widget _monthNav() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: _card(),
      child: Row(
        children: [
          IconButton(
            tooltip: "Previous month",
            icon: const Icon(Icons.chevron_left),
            onPressed: () => _changeMonth(-1),
          ),
          Expanded(
            child: Column(
              children: [
                Text(DateFormat("MMMM yyyy").format(selectedMonth),
                    style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink)),
                if (!_isCurrentMonth)
                  GestureDetector(
                    onTap: () {
                      final n = DateTime.now();
                      selectedMonth = DateTime(n.year, n.month, 1);
                      _reload();
                    },
                    child: const Padding(
                      padding: EdgeInsets.only(top: 2),
                      child: Text("Back to this month",
                          style: TextStyle(
                              fontSize: 12,
                              color: AppColors.primary,
                              fontWeight: FontWeight.w600)),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: "Next month",
            icon: const Icon(Icons.chevron_right),
            onPressed: () => _changeMonth(1),
          ),
        ],
      ),
    );
  }

  Widget _summaryCard(List<_Row> rows) {
    double due = 0, received = 0, outstanding = 0;
    int paid = 0, partial = 0, unpaid = 0;
    for (final r in rows) {
      due += r.due;
      received += r.received;
      if (r.owed > 0.004) outstanding += r.owed;
      switch (r.status) {
        case _Status.paid:
        case _Status.overpaid:
          paid++;
          break;
        case _Status.partial:
          partial++;
          break;
        case _Status.unpaid:
          unpaid++;
          break;
        case _Status.none:
          break;
      }
    }
    final pct = due > 0 ? (received / due).clamp(0.0, 1.0) : 0.0;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _card(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text("COLLECTED",
                        style: TextStyle(
                            fontSize: 11,
                            letterSpacing: 0.6,
                            fontWeight: FontWeight.w600,
                            color: AppColors.muted)),
                    const SizedBox(height: 2),
                    Text(_money(received),
                        style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            color: AppColors.ink)),
                  ],
                ),
              ),
              Text("of ${_money(due)} due",
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.muted)),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: pct,
              minHeight: 8,
              backgroundColor: AppColors.border,
              valueColor: const AlwaysStoppedAnimation(AppColors.positive),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(
                outstanding > 0 ? Icons.error_outline : Icons.check_circle_outline,
                size: 18,
                color: outstanding > 0 ? AppColors.danger : AppColors.positive,
              ),
              const SizedBox(width: 6),
              Text(
                outstanding > 0
                    ? "${_money(outstanding)} still to collect"
                    : "Everything collected",
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: outstanding > 0 ? AppColors.danger : AppColors.positive,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _filterChips(List<_Row> rows) {
    int count(_Filter f) {
      final saved = _filter;
      _filter = f;
      final n = rows.where(_passesFilter).length;
      _filter = saved;
      return n;
    }

    Widget chip(_Filter f, String label) {
      final selected = _filter == f;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text("$label ${count(f)}"),
          selected: selected,
          showCheckmark: false,
          onSelected: (_) => setState(() => _filter = f),
          selectedColor: AppColors.primary,
          backgroundColor: AppColors.surface,
          side: BorderSide(
              color: selected ? AppColors.primary : AppColors.border),
          labelStyle: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : AppColors.body),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        chip(_Filter.all, "All"),
        chip(_Filter.unpaid, "Unpaid"),
        chip(_Filter.partial, "Partial"),
        chip(_Filter.paid, "Paid"),
      ]),
    );
  }

  List<Widget> _propertySections(AppSession session, List<_Row> rows) {
    final visible =
    rows.where((r) => _matches(session, r) && _passesFilter(r)).toList();

    if (visible.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 48),
          child: Column(
            children: [
              const Icon(Icons.inbox_outlined,
                  size: 40, color: AppColors.muted),
              const SizedBox(height: 8),
              Text(
                rows.isEmpty
                    ? "No rent activity for this month"
                    : "Nothing matches your filter",
                style: const TextStyle(color: AppColors.muted),
              ),
            ],
          ),
        ),
      ];
    }

    final out = <Widget>[];
    for (final property in session.propertyCache.values) {
      final list =
      visible.where((r) => r.unit.propertyId == property.propertyId).toList();
      if (list.isEmpty) continue;

      final due = list.fold<double>(0, (s, r) => s + r.due);
      final rec = list.fold<double>(0, (s, r) => s + r.received);

      out.add(Padding(
        padding: const EdgeInsets.fromLTRB(2, 6, 2, 8),
        child: Row(
          children: [
            const Icon(Icons.apartment, size: 16, color: AppColors.muted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(property.name,
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink)),
            ),
            Text("${_money(rec)} / ${_money(due)}",
                style:
                const TextStyle(fontSize: 12, color: AppColors.muted)),
          ],
        ),
      ));
      for (final r in list) {
        out.add(_UnitCard(
          row: r,
          money: _money,
          monthLabel: DateFormat("MMMM").format(selectedMonth),
          onOpen: () async {
            await Navigator.pushNamed(
              context,
              paymentDetailsRoute,
              arguments: {
                "unitId": r.unit.unitId,
                "tenantId": r.tenantId,
                "navigationDate": selectedMonth,
              },
            );
            if (mounted) _reload(); // entries may have changed
          },
        ));
      }
      out.add(const SizedBox(height: 10));
    }
    return out;
  }

  BoxDecoration _card() => BoxDecoration(
    color: AppColors.surface,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: AppColors.border),
  );
}

// ======================================================================
// Models
// ======================================================================

class _MonthData {
  final List<PaymentModel> payments;
  final Map<String, MonthlyLedgerModel> ledger;
  final Map<String, TenantModel> extraTenants;
  _MonthData(this.payments, this.ledger, this.extraTenants);
}

class _Row {
  final UnitModel unit;
  final TenantModel? tenant;
  final String tenantId;

  /// Balance forward from last month (positive = tenant owed it).
  double opening = 0;

  /// Rent charged this month.
  double charged = 0;

  /// Rent received this month.
  double received = 0;

  _Row(this.unit, this.tenant, this.tenantId);

  double get due => opening + charged;
  double get owed => due - received; // > 0 owes, < 0 credit

  _Status get status {
    if (due <= 0.004 && received <= 0.004) return _Status.none;
    if (owed < -0.5) return _Status.overpaid;
    if (owed <= 0.004) return _Status.paid;
    if (received <= 0.004) return _Status.unpaid;
    return _Status.partial;
  }
}

// ======================================================================
// Unit card
// ======================================================================

class _UnitCard extends StatefulWidget {
  final _Row row;
  final String Function(double, {bool cents}) money;
  final String monthLabel;
  final VoidCallback onOpen;

  const _UnitCard({
    required this.row,
    required this.money,
    required this.monthLabel,
    required this.onOpen,
  });

  @override
  State<_UnitCard> createState() => _UnitCardState();
}

class _UnitCardState extends State<_UnitCard> {
  IconData _unitIcon(String type) {
    switch (type.toLowerCase()) {
      case "parking":
        return Icons.local_parking;
      case "garage":
        return Icons.garage;
      case "other":
        return Icons.store_mall_directory;
      default:
        return Icons.home_work;
    }
  }

  (String, Color, Color) _chip(_Status s) {
    switch (s) {
      case _Status.paid:
        return ("Paid", AppColors.positive, AppColors.positiveSoft);
      case _Status.overpaid:
        return ("Credit", AppColors.positive, AppColors.positiveSoft);
      case _Status.partial:
        return ("Partial", AppColors.warning, AppColors.warningSoft);
      case _Status.unpaid:
        return ("Unpaid", AppColors.danger, AppColors.dangerSoft);
      case _Status.none:
        return ("No rent due", AppColors.muted, AppColors.border);
    }
  }

  bool get _isMobile =>
      !kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS);

  String get _phone =>
      (widget.row.tenant?.phone ?? "").replaceAll(RegExp(r'[^\d+]'), '');

  String _reminderText() {
    final name = (widget.row.tenant?.name ?? "").trim().split(" ").first;
    final owed = widget.row.owed;
    final amount = widget.money(owed > 0 ? owed : widget.row.due, cents: true);
    final hello = name.isEmpty ? "Hi" : "Hi $name";
    return "$hello, a friendly reminder that $amount is due for "
        "${widget.monthLabel} rent (${widget.row.unit.name}). "
        "Please let me know if you have any questions. Thank you!";
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Opens the phone's messaging app with the reminder prefilled.
  /// On web/desktop (no SMS app) it shows the message to copy instead.
  Future<void> _sendReminder() async {
    final msg = _reminderText();
    if (_phone.isEmpty) {
      _snack("No phone number saved for this tenant");
      return;
    }
    if (_isMobile) {
      final sep = defaultTargetPlatform == TargetPlatform.iOS ? "&" : "?";
      final uri = Uri.parse("sms:$_phone${sep}body=${Uri.encodeComponent(msg)}");
      if (await launchUrl(uri)) return;
    }
    await _showCopyDialog(msg);
  }

  Future<void> _showCopyDialog(String msg) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Text reminder"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("To: ${widget.row.tenant?.name ?? ''}  $_phone",
                style: const TextStyle(color: AppColors.muted, fontSize: 12.5)),
            const SizedBox(height: 10),
            SelectableText(msg),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text("Close")),
          FilledButton.icon(
            icon: const Icon(Icons.copy, size: 16),
            label: const Text("Copy message"),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: msg));
              if (ctx.mounted) Navigator.pop(ctx);
              _snack("Message copied");
            },
          ),
        ],
      ),
    );
  }

  Future<void> _call() async {
    if (_phone.isEmpty) {
      _snack("No phone number saved for this tenant");
      return;
    }
    if (!await launchUrl(Uri.parse("tel:$_phone"))) {
      _snack("Can't place a call from this device: $_phone");
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.row;
    final m = widget.money;
    final (label, fg, bg) = _chip(r.status);

    final owed = r.owed;
    final hasBalance = owed > 0.004;
    final amountText = hasBalance
        ? m(owed)
        : owed < -0.004
        ? m(-owed)
        : "\$0";
    final amountCaption = hasBalance
        ? "Balance due"
        : owed < -0.004
        ? "Credit"
        : "Settled";
    final amountColor = hasBalance
        ? AppColors.danger
        : owed < -0.004
        ? AppColors.positive
        : AppColors.ink;

    final progress =
    r.due > 0 ? (r.received / r.due).clamp(0.0, 1.0) : (r.received > 0 ? 1.0 : 0.0);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Stack(
        children: [
      Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: widget.onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: AppColors.primarySoft,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(_unitIcon(r.unit.type),
                          size: 19, color: AppColors.primary),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(r.unit.name,
                              style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.ink)),
                          const SizedBox(height: 2),
                          Text(r.tenant?.name ?? "Former tenant",
                              style: const TextStyle(
                                  fontSize: 12.5, color: AppColors.muted)),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(amountText,
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: amountColor)),
                        const SizedBox(height: 2),
                        Text(amountCaption,
                            style: const TextStyle(
                                fontSize: 11.5, color: AppColors.muted)),
                      ],
                    ),
                    const SizedBox(width: 24),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Container(
                      padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: bg,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(label,
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: fg)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 5,
                          backgroundColor: AppColors.border,
                          valueColor: AlwaysStoppedAnimation(
                              r.status == _Status.partial
                                  ? AppColors.warning
                                  : AppColors.positive),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text("${m(r.received)} of ${m(r.due)}",
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.muted)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      Positioned(
        top: 0,
        right: 0,
        child: PopupMenuButton<String>(
                      tooltip: 'More',
                      icon: const Icon(Icons.more_vert,
                          size: 20, color: AppColors.muted),
                      padding: EdgeInsets.zero,
                      iconSize: 20,
                      onSelected: (v) {
                        switch (v) {
                          case 'ledger':
                            widget.onOpen();
                          case 'remind':
                            _sendReminder();
                          case 'call':
                            _call();
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'ledger',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.receipt_long_outlined, size: 20),
                            title: Text('Open ledger'),
                          ),
                        ),
                        if (hasBalance)
                          const PopupMenuItem(
                            value: 'remind',
                            child: ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(Icons.sms_outlined, size: 20),
                              title: Text('Send reminder'),
                            ),
                          ),
                        if (hasBalance)
                          const PopupMenuItem(
                            value: 'call',
                            child: ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(Icons.phone_outlined, size: 20),
                              title: Text('Call tenant'),
                            ),
                          ),
                      ],
                    ),
      ),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import 'package:my_app/finance/domain/bank_transaction.dart';
import 'package:my_app/finance/model/transaction_repository.dart';
import 'package:my_app/payments/view/payment_form_page.dart';
import 'package:my_app/portfolio/model/linked_bank_repository.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/utils/export_file.dart';

import '../../property/domain/property_model.dart';
import '../../route/route_constants.dart';
import '../../theme/app_colors.dart';
import '../../tenant/service/tenant_photo.dart';
import '../../profile/view/user_avatar.dart';
import '../../property/view/tenant_creation_page.dart';

/// Tenant ledger for one unit.
///
/// Accounting rules used here (accounts-receivable style):
///   * "debit"  = a charge to the tenant (rent, late fee, utility ...)
///                -> balance goes UP
///   * "credit" = money received / credit given
///                -> balance goes DOWN
///   * Balance = what the tenant owes. Positive = owes, negative = tenant credit.
///   * Each month starts from the previous month's ending balance
///     ("balance forward"), the entries of the month are replayed from
///     OLDEST to NEWEST, and only then displayed newest first.
///   * Deleted / void entries never count.
class PaymentDetailPage extends StatefulWidget {
  final String unitId;
  final String tenantId;
  final DateTime navigationDate;

  const PaymentDetailPage({
    super.key,
    required this.unitId,
    required this.tenantId,
    required this.navigationDate,
  });

  @override
  State<PaymentDetailPage> createState() => _PaymentDetailPageState();
}

class _PaymentDetailPageState extends State<PaymentDetailPage> {
  late Future<_Header> _future;

  /// Newest month first. Index 0 is the month the user navigated from.
  final List<_MonthSection> _sections = [];
  bool _loadingMore = false;
  bool _noMoreData = false;

  static const int _maxLookbackMonths = 12;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  // ------------------------------------------------------------------
  // Data
  // ------------------------------------------------------------------

  bool _isCharge(PaymentModel p) => p.transactionType == "debit";

  /// Held as a liability, so shown for reference but never part of the
  /// balance. Must match NON_RECEIVABLE_TYPES in the backend ledger job.
  static const Set<String> _memoTypes = {"Security Deposit"};
  bool _isMemo(PaymentModel p) => _memoTypes.contains(p.paymentType);

  DateTime _eff(PaymentModel p) =>
      DateTime.fromMillisecondsSinceEpoch(p.effectiveDateEpoch, isUtc: true);

  List<PaymentModel> _forThisTenant(List<PaymentModel> all) {
    // Entries saved without a tenant (older cash entries) belong to the
    // unit's current lease holder.
    final session = context.read<AppSession>();
    final unit = session.unitCache[widget.unitId];
    final lease =
        unit == null ? null : session.currentLeaseCache[unit.currentLeaseId];
    final adoptBlank = lease != null &&
        lease.tenantIds.isNotEmpty &&
        lease.tenantIds.first == widget.tenantId;
    return all
        .where((p) =>
    p.unitId == widget.unitId &&
        (p.tenantId == widget.tenantId ||
            (adoptBlank && (p.tenantId ?? '').isEmpty)) &&
        !p.isDeleted &&
        p.status != "void" &&
        p.status != "archived")
        .toList();
  }

  double _net(List<PaymentModel> list) {
    double n = 0;
    for (final p in list) {
      if (_isMemo(p)) continue;
      n += _isCharge(p) ? p.amount : -p.amount;
    }
    return n;
  }

  /// Previous month's ledger snapshot for this tenant, or null when none exists.
  Future<MonthlyLedgerModel?> _prevLedger(AppSession session, DateTime month) async {
    final prev = DateTime(month.year, month.month - 1, 1);
    final map = await session.getMonthlyLedger(session.activeOrgId!, prev);
    return map["${widget.unitId}_${widget.tenantId}"];
  }

  /// Previous month's ending balance, or null when no ledger snapshot exists.
  Future<double?> _openingFromLedger(AppSession session, DateTime month) async =>
      (await _prevLedger(session, month))?.endingBalance;

  /// Security deposit owed at the start of [month] (0 when unknown).
  Future<double> _depositOpeningFromLedger(AppSession session, DateTime month) async =>
      (await _prevLedger(session, month))?.depositEnding ?? 0;

  /// Deposit charged minus deposit received, for a list of payments.
  double _depositNet(List<PaymentModel> list) {
    double n = 0;
    for (final p in list) {
      if (!_isMemo(p)) continue;
      n += _isCharge(p) ? p.amount : -p.amount;
    }
    return n;
  }

  /// Replays one month oldest -> newest.
  _MonthSection _buildSection(
      DateTime month, List<PaymentModel> payments, double opening,
      [double depositOpening = 0]) {
    final sorted = [...payments]..sort((a, b) {
      final byDate = a.effectiveDateEpoch.compareTo(b.effectiveDateEpoch);
      if (byDate != 0) return byDate;
      // Same day: charges first, then payments, so a balance never dips
      // below zero just because of the order they were typed in.
      final ca = _isCharge(a) ? 0 : 1;
      final cb = _isCharge(b) ? 0 : 1;
      if (ca != cb) return ca.compareTo(cb);
      return a.recordedAtEpoch.compareTo(b.recordedAtEpoch);
    });

    double running = opening;
    double deposit = depositOpening;
    final entries = <_Entry>[];
    for (final p in sorted) {
      final memo = _isMemo(p);
      if (memo) {
        deposit += _isCharge(p) ? p.amount : -p.amount;
      } else {
        running += _isCharge(p) ? p.amount : -p.amount;
      }
      entries.add(_Entry(
          payment: p, balance: running, memo: memo, depositBalance: deposit));
    }
    return _MonthSection(
        month: month,
        opening: opening,
        depositOpening: depositOpening,
        entriesAsc: entries);
  }

  Future<_Header> _load() async {
    final session = context.read<AppSession>();
    final orgId = session.activeOrgId!;

    final unit = session.unitCache[widget.unitId]!;
    // After the lease ends the unit no longer points at it, so find the
    // tenant's lease on this unit (latest first) to keep showing its terms.
    var lease = session.currentLeaseCache[unit.currentLeaseId];
    if (lease == null) {
      final mine = session.currentLeaseCache.values
          .where((l) =>
              l.unitId == widget.unitId && l.tenantIds.contains(widget.tenantId))
          .toList()
        ..sort((a, b) => b.endDateEpoch.compareTo(a.endDateEpoch));
      if (mine.isNotEmpty) lease = mine.first;
    }
    final tenant = session.tenantCache[widget.tenantId];

    final month =
    DateTime(widget.navigationDate.year, widget.navigationDate.month, 1);

    final all = await session.getPaymentsForMonth(orgId, month.year, month.month);
    final mine = _forThisTenant(all);
    final opening = await _openingFromLedger(session, month) ?? 0;
    final depOpening = await _depositOpeningFromLedger(session, month);

    _sections
      ..clear()
      ..add(_buildSection(month, mine, opening, depOpening));
    _noMoreData = false;
    _loadingMore = false;

    return _Header(
      unitName: unit.name,
      tenantName: tenant?.name ?? "Tenant",
      tenantId: widget.tenantId,
      leaseId: lease?.leaseId ?? unit.currentLeaseId ?? '',
      photoUrl: tenantPhotoUrl(session, tenant),
      rent: lease?.rentAmount ?? 0,
      leaseEnd: lease == null
          ? "-"
          : DateFormat("MMM dd, yyyy").format(
        DateTime.fromMillisecondsSinceEpoch(
          lease.endDateEpoch,
          isUtc: true,
        ),
      ),
    );
  }

  Future<void> _loadPreviousMonth() async {
    if (_loadingMore || _noMoreData || _sections.isEmpty) return;
    setState(() => _loadingMore = true);

    final session = context.read<AppSession>();
    final orgId = session.activeOrgId!;

    var month = _sections.last.month;
    final newer = _sections.last;
    _MonthSection? found;

    for (int i = 0; i < _maxLookbackMonths; i++) {
      month = DateTime(month.year, month.month - 1, 1);
      final all =
      await session.getPaymentsForMonth(orgId, month.year, month.month);
      final mine = _forThisTenant(all);
      if (mine.isEmpty) continue;

      // Opening balance: the stored ledger snapshot if there is one,
      // otherwise work backwards from the newer month so the two months
      // always join up (this month's opening = previous month's closing).
      final prev = await _prevLedger(session, month);
      final opening = prev?.endingBalance ?? (newer.opening - _net(mine));
      final depOpening =
          prev?.depositEnding ?? (newer.depositOpening - _depositNet(mine));
      found = _buildSection(month, mine, opening, depOpening);
      break;
    }

    if (!mounted) return;
    setState(() {
      if (found == null) {
        _noMoreData = true;
      } else {
        _sections.add(found);
      }
      _loadingMore = false;
    });
  }

  // ------------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------------

  Future<void> _openAddPayment() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PaymentFormPage(
          payment: null,
          unitId: widget.unitId,
          tenantId: widget.tenantId,
        ),
      ),
    );
    if (mounted) setState(() {
      _future = _load();
    });
  }

  Future<void> _openEditPayment(PaymentModel payment) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PaymentFormPage(payment: payment)),
    );
    if (mounted) setState(() {
      _future = _load();
    });
  }

  String _csv(String s) =>
      (s.contains(',') || s.contains('"') || s.contains('\n'))
          ? '"${s.replaceAll('"', '""')}"'
          : s;

  /// The whole ledger, from the first entry (the lease start) to today,
  /// oldest first, with a running balance. It reads every payment of this
  /// tenant on the unit, not just the months shown on screen, and starts from
  /// zero, the same way the monthly ledger does.
  Future<String> _exportLedger(_Header h) async {
    final session = context.read<AppSession>();
    final orgId = session.activeOrgId!;
    final all = await session.paymentRepo.fetchPaymentsForUnit(orgId, widget.unitId);
    final mine = _forThisTenant(all)
      ..sort((a, b) {
        final byDate = a.effectiveDateEpoch.compareTo(b.effectiveDateEpoch);
        if (byDate != 0) return byDate;
        final ca = _isCharge(a) ? 0 : 1;
        final cb = _isCharge(b) ? 0 : 1;
        if (ca != cb) return ca.compareTo(cb);
        return a.recordedAtEpoch.compareTo(b.recordedAtEpoch);
      });

    final fmt = DateFormat("yyyy-MM-dd");
    final lease = session.currentLeaseCache[h.leaseId];
    final leaseStart = (lease != null && lease.startDateEpoch > 0)
        ? fmt.format(DateTime.fromMillisecondsSinceEpoch(lease.startDateEpoch, isUtc: true))
        : (mine.isEmpty ? "-" : fmt.format(_eff(mine.first)));

    final b = StringBuffer()
      ..writeln("Tenant Ledger")
      ..writeln("Tenant,${_csv(h.tenantName)}")
      ..writeln("Unit,${_csv(h.unitName)}")
      ..writeln("Lease start,$leaseStart")
      ..writeln("Printed,${fmt.format(DateTime.now())}")
      ..writeln("Balance shown = amount owed by tenant (negative = credit)")
      ..writeln()
      ..writeln("Date,Description,Charge,Payment,Balance");

    var running = 0.0, charges = 0.0, paid = 0.0, credits = 0.0, deposit = 0.0;
    String? month;
    b.writeln("$leaseStart,Opening balance,,,0.00");
    for (final p in mine) {
      final m = DateFormat('yyyy-MM').format(_eff(p));
      if (m != month) {
        month = m;
        b.writeln(",$m,,,");
      }
      final memo = _isMemo(p);
      final credit = p.paymentType == "Rent Credit";
      if (memo) deposit += _isCharge(p) ? p.amount : -p.amount;
      if (!memo) {
        running += _isCharge(p) ? p.amount : -p.amount;
        if (_isCharge(p)) {
          charges += p.amount;
        } else if (credit) {
          credits += p.amount;
        } else {
          paid += p.amount;
        }
      }
      var desc = credit
          ? "Rent credit${(p.creditReason ?? '').isEmpty ? '' : ' (${p.creditReason})'}"
          : p.paymentType;
      if (p.note.isNotEmpty) desc = "$desc - ${p.note}";
      if (credit) desc = "$desc (not cash)";
      if (memo) {
        desc = "$desc (deposit - not in rent balance; deposit owed ${deposit.toStringAsFixed(2)})";
      }
      final charge = memo || !_isCharge(p) ? "" : p.amount.toStringAsFixed(2);
      final pay = memo || _isCharge(p) ? "" : p.amount.toStringAsFixed(2);
      b.writeln(
          "${fmt.format(_eff(p))},${_csv(desc)},$charge,$pay,${running.toStringAsFixed(2)}");
    }
    b
      ..writeln()
      ..writeln("Total charges,,${charges.toStringAsFixed(2)},,")
      ..writeln("Total payments received,,,${paid.toStringAsFixed(2)},")
      ..writeln("Total credits (not cash),,,${credits.toStringAsFixed(2)},")
      ..writeln("Ending balance,,,,${running.toStringAsFixed(2)}")
      ..writeln("Security deposit owed,,,,${deposit.toStringAsFixed(2)}");
    return b.toString();
  }

  // ------------------------------------------------------------------
  // UI
  // ------------------------------------------------------------------

  final NumberFormat _n = NumberFormat("#,##0.00");
  String _money(double v) => v < 0 ? "-\$${_n.format(-v)}" : "\$${_n.format(v)}";

  /// owes -> red, credit -> green, settled -> neutral
  Color _balanceColor(double v) => v > 0.004
      ? AppColors.danger
      : v < -0.004
      ? AppColors.positive
      : AppColors.ink;

  String _balanceLabel(double v) => v > 0.004
      ? "Balance due"
      : v < -0.004
      ? "Credit on account"
      : "Paid up";

  @override
  Widget build(BuildContext context) {
    return ProfessionalTheme(
      child: FutureBuilder<_Header>(
        future: _future,
        builder: (context, snap) {
          final header = snap.data;
          return Scaffold(
            backgroundColor: AppColors.bg,
            appBar: AppBar(
              title: const Text("Payment History"),
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
              bottom: const PreferredSize(
                preferredSize: Size.fromHeight(1),
                child: Divider(height: 1, color: AppColors.border),
              ),
            ),
            body: header == null
                ? (snap.hasError
                ? Center(child: Text("Could not load ledger\n${snap.error}"))
                : const Center(child: CircularProgressIndicator()))
                : _body(header),
            bottomNavigationBar: header == null ? null : _bottomBar(header),
          );
        },
      ),
    );
  }

  Widget _body(_Header h) {
    final current = _sections.first;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 24),
          children: [
            _summaryCard(h, current),
            const SizedBox(height: 20),
            for (final s in _sections) ..._sectionWidgets(s),
            _footer(),
          ],
        ),
      ),
    );
  }

  void _openTenant(_Header h) {
    Navigator.pushNamed(context, tenantCreationRoute, arguments: {
      "tenantId": h.tenantId,
      "leaseId": h.leaseId,
      "mode": TenantPageMode.view,
    });
  }

  Widget _summaryCard(_Header h, _MonthSection s) {
    final bal = s.ending;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              InkWell(
                onTap: () => _openTenant(h),
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: UserAvatar(
                    url: h.photoUrl,
                    radius: 24,
                    backgroundColor: AppColors.primarySoft,
                    fallback: const Icon(Icons.person, color: AppColors.primary),
                  ),
                ),
              ),
              Expanded(
                child: InkWell(
                  onTap: () => _openTenant(h),
                  child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(h.tenantName,
                        style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink)),
                    const SizedBox(height: 2),
                    Text(
                      "${h.unitName} · Rent ${_money(h.rent)} · Lease ends ${h.leaseEnd}",
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.muted),
                    ),
                  ],
                ),
                ),
              ),
              IconButton(
                tooltip: "Lease details",
                icon: const Icon(Icons.edit_note, color: AppColors.primary),
                onPressed: () => Navigator.pushNamed(
                  context,
                  unitDetailsRoute,
                  arguments: widget.unitId,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            _balanceLabel(bal).toUpperCase(),
            style: const TextStyle(
                fontSize: 11,
                letterSpacing: 0.6,
                fontWeight: FontWeight.w600,
                color: AppColors.muted),
          ),
          const SizedBox(height: 2),
          Text(
            _money(bal.abs()),
            style: TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w800,
                color: _balanceColor(bal)),
          ),
          const SizedBox(height: 14),
          const Divider(height: 1, color: AppColors.border),
          const SizedBox(height: 12),
          Text(
            DateFormat("MMMM yyyy").format(s.month),
            style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.muted),
          ),
          const SizedBox(height: 8),
          _calcRow("Balance forward", s.opening),
          _calcRow("+ Charges", s.charges, color: AppColors.danger),
          _calcRow("− Payments & credits", s.payments,
              color: AppColors.positive),
          const Divider(height: 18, color: AppColors.border),
          _calcRow("Ending balance", bal, bold: true, color: _balanceColor(bal)),
          if (s.hasDeposit) ...[
            const Divider(height: 18, color: AppColors.border),
            _calcRow("Security deposit owed (carried)", s.depositEnding,
                color: s.depositEnding > 0.004 ? AppColors.danger : AppColors.positive),
          ],
        ],
      ),
    );
  }

  Widget _calcRow(String label, double value,
      {Color? color, bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 13.5,
                  color: bold ? AppColors.ink : AppColors.body,
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w400)),
          Text(_money(value),
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
                  color: color ?? AppColors.ink)),
        ],
      ),
    );
  }

  List<Widget> _sectionWidgets(_MonthSection s) {
    final isFirst = identical(s, _sections.first);
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 8, top: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                DateFormat("MMMM yyyy").format(s.month),
                style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink),
              ),
            ),
            if (!isFirst)
              Text("Ending ${_money(s.ending)}",
                  style: const TextStyle(fontSize: 12, color: AppColors.muted)),
          ],
        ),
      ),
      if (s.entriesAsc.isEmpty)
        Container(
          padding: const EdgeInsets.all(14),
          margin: const EdgeInsets.only(bottom: 8),
          decoration: _cardDecoration(),
          child: const Text("No activity this month",
              style: TextStyle(color: AppColors.muted, fontSize: 13)),
        ),
      // Newest first on screen; balances were computed oldest first.
      for (final e in s.entriesAsc.reversed) _entryCard(e),
      _forwardRow(s),
      const SizedBox(height: 16),
    ];
  }

  Widget _forwardRow(_MonthSection s) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: AppColors.primarySoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          const Icon(Icons.subdirectory_arrow_right,
              size: 16, color: AppColors.primaryDark),
          const SizedBox(width: 8),
          const Expanded(
            child: Text("Balance forward",
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primaryDark)),
          ),
          Text(_money(s.opening),
              style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primaryDark)),
        ],
      ),
    );
  }

  /// Payments made from a bank deposit are noted "Bank deposit: ...".
  bool _isBankPayment(PaymentModel p) => p.note.startsWith('Bank deposit');

  /// The Finance record that used this payment, and the bank transaction
  /// behind it (null when it can't be found, e.g. the account was unlinked).
  Future<({ReappTransaction? record, PlaidTransaction? bank})> _lookupBank(
      PaymentModel p) async {
    final session = context.read<AppSession>();
    final orgId = session.activeOrgId;
    if (orgId == null) return (record: null, bank: null);
    final all = await TransactionRepository().getAllTransactions(orgId: orgId);
    ReappTransaction? rec;
    for (final t in all) {
      final ids = {for (final a in t.allocations) a.paymentId};
      if (t.paymentId != null) ids.add(t.paymentId!);
      if (ids.contains(p.paymentId)) {
        rec = t;
        break;
      }
    }
    final id = rec?.sourceTransactionId ?? '';
    if (rec == null || id.isEmpty) return (record: rec, bank: null);
    if (!mounted) return (record: rec, bank: null);
    final repo = context.read<LinkedBankRepository>();
    final eff = _eff(p);
    // The bank date can sit a few days either side of the payment's date.
    for (final m in [
      DateTime(eff.year, eff.month),
      DateTime(eff.year, eff.month - 1),
      DateTime(eff.year, eff.month + 1),
    ]) {
      final list =
          await repo.getMonthlyTransactionsForOrg(orgId: orgId, month: m);
      for (final t in list) {
        if (t.transactionId == id || t.pendingTransactionId == id) {
          return (record: rec, bank: t);
        }
      }
    }
    return (record: rec, bank: null);
  }

  void _showBankRecord(PaymentModel p) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: FutureBuilder<({ReappTransaction? record, PlaidTransaction? bank})>(
            future: _lookupBank(p),
            builder: (ctx, snap) {
              Widget row(String k, String v) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                            width: 110,
                            child: Text(k,
                                style: const TextStyle(color: AppColors.muted))),
                        Expanded(
                            child: Text(v,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.ink))),
                      ],
                    ),
                  );
              final done = snap.connectionState == ConnectionState.done;
              final t = snap.data?.bank;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Bank record',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  if (!done)
                    const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()))
                  else if (snap.hasError)
                    Text('Could not load it: ${snap.error}',
                        style: const TextStyle(color: AppColors.danger))
                  else if (t == null)
                    const Text(
                        'The bank record could not be found. It may be from an '
                        'account that was unlinked, or this payment was not '
                        'made from a bank deposit.',
                        style: TextStyle(color: AppColors.muted))
                  else ...[
                    row('Description', t.name),
                    if (t.merchantName.isNotEmpty && t.merchantName != t.name)
                      row('Merchant', t.merchantName),
                    row('Bank amount', _money(t.amount.abs())),
                    row('Bank date', DateFormat('MMM d, yyyy').format(t.date)),
                    if (t is BankTransaction && t.accountLabel.isNotEmpty)
                      row('Account', t.accountLabel),
                    if (t.category.isNotEmpty)
                      row('Bank category', t.category.join(' › ')),
                    row('Status', t.pending ? 'Pending' : 'Posted'),
                    const Divider(height: 20),
                    row('This payment', _money(p.amount)),
                    if ((snap.data?.record?.allocations.length ?? 0) > 1)
                      row('Split', 'Part of a deposit split over '
                          '${snap.data!.record!.allocations.length} payments'),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _entryCard(_Entry e) {
    final p = e.payment;
    final memo = e.memo;
    final charge = _isCharge(p);
    final date = DateFormat("MMM dd, yyyy").format(_eff(p));
    final amountColor = memo
        ? AppColors.muted
        : (charge ? AppColors.danger : AppColors.positive);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: _cardDecoration(),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _openEditPayment(p),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: memo
                        ? AppColors.border
                        : (charge ? AppColors.dangerSoft : AppColors.positiveSoft),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    memo
                        ? Icons.lock_outline
                        : (charge ? Icons.receipt_long : Icons.south_west),
                    size: 17,
                    color: amountColor,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        memo
                            ? "${p.paymentType} (held)"
                            : (p.paymentType == "Rent Credit"
                                ? "Rent credit${(p.creditReason ?? '').isEmpty ? '' : ' · ${p.creditReason}'}"
                                : (charge ? "${p.paymentType} charge" : "${p.paymentType} payment")),
                        style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink),
                      ),
                      const SizedBox(height: 2),
                      Text(date,
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.muted)),
                      if (p.note.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(p.note,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 12.5, color: AppColors.body)),
                        ),
                      if (_isBankPayment(p))
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: InkWell(
                            onTap: () => _showBankRecord(p),
                            borderRadius: BorderRadius.circular(6),
                            child: const Padding(
                              padding: EdgeInsets.symmetric(vertical: 2),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.account_balance,
                                      size: 14, color: AppColors.primary),
                                  SizedBox(width: 4),
                                  Text('View bank record',
                                      style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.primary)),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      memo ? _money(p.amount) : "${charge ? '+' : '−'}${_money(p.amount)}",
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: amountColor),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      memo
                          ? (e.depositBalance > 0.004
                              ? "Deposit owed ${_money(e.depositBalance)}"
                              : "Deposit paid in full")
                          : "Bal ${_money(e.balance)}",
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: memo ? AppColors.muted : _balanceColor(e.balance)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _footer() {
    if (_noMoreData) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: Text("No earlier activity",
              style: TextStyle(fontSize: 13, color: AppColors.muted)),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: OutlinedButton.icon(
          onPressed: _loadingMore ? null : _loadPreviousMonth,
          icon: _loadingMore
              ? const SizedBox(
              height: 16,
              width: 16,
              child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.history, size: 18),
          label: const Text("Load earlier months"),
        ),
      ),
    );
  }

  Widget _bottomBar(_Header h) {
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(top: BorderSide(color: AppColors.border)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Tooltip(
                message: "Record entry",
                child: FilledButton(
                  onPressed: _openAddPayment,
                  child: const Icon(Icons.add_card, size: 22),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Tooltip(
                message: "Export ledger",
                child: OutlinedButton(
                  onPressed: () async {
                    try {
                      final csv = await _exportLedger(h);
                      await exportCsv(
                        csv,
                        "ledger_${h.unitName}_${h.tenantName}.csv",
                      );
                    } catch (e) {
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text("Could not export the ledger: $e")));
                    }
                  },
                  child: const Icon(Icons.file_download_outlined, size: 22),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  BoxDecoration _cardDecoration() => BoxDecoration(
    color: AppColors.surface,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: AppColors.border),
  );
}

class _Entry {
  final PaymentModel payment;

  /// Balance owed immediately AFTER this entry.
  final double balance;

  /// Reference-only row (e.g. security deposit): balance is unchanged.
  final bool memo;

  /// Security deposit still owed immediately after this entry.
  final double depositBalance;
  _Entry(
      {required this.payment,
      required this.balance,
      this.memo = false,
      this.depositBalance = 0});
}

class _MonthSection {
  final DateTime month;
  final double opening;

  /// Security deposit owed at the start of the month (carried forward).
  final double depositOpening;

  /// Oldest -> newest, balances already computed.
  final List<_Entry> entriesAsc;

  _MonthSection(
      {required this.month,
      required this.opening,
      this.depositOpening = 0,
      required this.entriesAsc});

  bool get hasDeposit =>
      depositOpening.abs() > 0.004 || entriesAsc.any((e) => e.memo);

  double get depositEnding {
    for (var i = entriesAsc.length - 1; i >= 0; i--) {
      if (entriesAsc[i].memo) return entriesAsc[i].depositBalance;
    }
    return depositOpening;
  }

  double get ending => entriesAsc.isEmpty ? opening : entriesAsc.last.balance;

  double get charges => entriesAsc
      .where((e) => !e.memo && e.payment.transactionType == "debit")
      .fold(0.0, (s, e) => s + e.payment.amount);

  double get payments => entriesAsc
      .where((e) => !e.memo && e.payment.transactionType != "debit")
      .fold(0.0, (s, e) => s + e.payment.amount);
}

class _Header {
  final String unitName;
  final String tenantName;
  final String tenantId;
  final String leaseId;
  final String photoUrl;
  final double rent;
  final String leaseEnd;

  _Header({
    required this.unitName,
    required this.tenantName,
    required this.tenantId,
    required this.leaseId,
    required this.photoUrl,
    required this.rent,
    required this.leaseEnd,
  });
}

import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import 'package:my_app/finance/controller/transaction_category_controller.dart';
import 'package:my_app/finance/domain/finance_classification.dart';
import 'package:my_app/finance/domain/transaction_suggestion.dart';
import 'package:my_app/finance/model/suggestion_repository.dart';
import 'package:my_app/finance/model/transaction_repository.dart';
import 'package:my_app/finance/service/repair_ledger.dart';
import 'package:my_app/finance/service/transaction_categorization_service.dart';
import 'package:my_app/finance/view/invoice_match_sheet.dart';
import 'package:my_app/finance/view/repair_link_dialog.dart';
import 'package:my_app/finance/view/suggestion_text.dart';
import 'package:my_app/finance/view/transaction_category_manager_page.dart';
import 'package:my_app/payments/service/payment_service.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';

/// Resolves to true when the transaction's categorization was changed.
Future<bool?> showCategorizeTransactionSheet(
  BuildContext context, {
  required ClassifiedBankTransaction item,
  required TransactionCategoryController categories,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // Swiping down or tapping outside must never save anything. With unsaved
    // choices the sheet asks before closing (see PopScope in build).
    enableDrag: false,
    builder: (_) => CategorizeTransactionSheet(
      item: item,
      categories: categories,
    ),
  );
}

String? _blankToNull(String? s) =>
    (s == null || s.trim().isEmpty) ? null : s.trim();

bool _same(String? a, String? b) =>
    (a ?? '').trim().toLowerCase() == (b ?? '').trim().toLowerCase();

bool _activeProperty(PropertyModel p) =>
    !p.isDeleted && p.status != 'archived' && p.status != 'deleted';

bool _activeUnit(UnitModel u) =>
    !u.isDeleted && u.status != 'archived' && u.status != 'deleted';

class CategorizeTransactionSheet extends StatefulWidget {
  final ClassifiedBankTransaction item;
  final TransactionCategoryController categories;

  const CategorizeTransactionSheet({
    super.key,
    required this.item,
    required this.categories,
  });

  @override
  State<CategorizeTransactionSheet> createState() =>
      _CategorizeTransactionSheetState();
}

/// One slice of an income deposit while the user is editing it.
class _AllocRow {
  /// true = link an existing payment, false = create a payment.
  bool link;

  /// Link rows only.
  String? paymentId;
  PaymentModel? payment;

  String? propertyId;
  String? unitId;
  String? tenantId;

  /// What this slice pays: Rent, Security Deposit, ... null = follows the
  /// category. Lets one deposit cover rent and a security deposit.
  String? type;

  final TextEditingController amount;

  _AllocRow({this.link = false, String text = ''})
      : amount = TextEditingController(text: text);

  double get value => double.tryParse(amount.text.trim()) ?? 0;
  int get cents => (value * 100).round();
}

/// One part of a split expense / debt transaction while it is being edited.
class _SplitPart {
  FinanceBucket bucket;
  String? category;
  String? subcategory;
  String? propertyId;
  String? unitId;
  final TextEditingController amount;

  _SplitPart({required this.bucket, String text = ''})
      : amount = TextEditingController(text: text);

  int get cents => ((double.tryParse(amount.text.trim()) ?? 0) * 100).round();
}

class _CategorizeTransactionSheetState
    extends State<CategorizeTransactionSheet> {
  final _money = NumberFormat.currency(symbol: '\$');
  final _dateFmt = DateFormat('MMM d, yyyy');

  late FinanceBucket _bucket;
  String? _category;
  String? _subcategory;

  // Expense / debt: optional allocation
  String? _propertyId;
  String? _unitId;

  // Maintenance: the invoice / payment this expense was matched to
  InvoiceMatch? _invoice;

  // Income: the deposit split over one or more payments
  final List<_AllocRow> _rows = [];

  // Expense / debt: the transaction split over several categories
  bool _splitMode = false;
  final List<_SplitPart> _parts = [];

  bool _saving = false;
  String? _error;

  bool _paymentsLoading = false;
  bool _paymentsLoaded = false;
  String? _paymentsError;
  List<PaymentModel> _allPayments = [];
  Map<String, double> _linkedTotals = {}; // payment id -> other deposits' share

  static const _windowDays = 30;
  static const _collapsedCount = 15;

  ReappTransaction? get _linked => widget.item.categorizedAs;

  /// The pending suggestion, only while the transaction is uncategorized.
  TransactionSuggestion? get _suggestion {
    final s = widget.item.suggestion;
    return (_linked == null && s != null && s.isPending) ? s : null;
  }

  /// Preselects the suggested category, if it still exists.
  void _applySuggestedCategory(TransactionSuggestion s) {
    if (s.isSplit) return; // handled by _applySuggestedSplit
    final cat = widget.categories.find(_bucket, s.category);
    if (cat == null || !cat.isActive) return;
    _category = cat.name;
    final sub = _blankToNull(s.subcategory);
    if (sub != null) {
      for (final name in cat.subcategories) {
        if (_same(name, sub)) _subcategory = name;
      }
    }
  }

  /// Starts in split mode with the split used for this payee's last payment.
  /// Parts whose category no longer exists are left blank to be chosen.
  void _applySuggestedSplit(TransactionSuggestion s) {
    final session = context.read<AppSession>();
    _splitMode = true;
    for (final sp in s.splits) {
      final bucket = bucketFromKey(sp.bucket) ?? FinanceBucket.expense;
      final part = _SplitPart(bucket: bucket, text: sp.amount.toStringAsFixed(2));
      final cat = widget.categories.find(bucket, sp.category);
      if (cat != null && cat.isActive) {
        part.category = cat.name;
        final sub = _blankToNull(sp.subcategory);
        if (sub != null) {
          for (final name in cat.subcategories) {
            if (_same(name, sub)) part.subcategory = name;
          }
        }
      }
      final property = session.propertyCache[sp.propertyId];
      if (property != null && _activeProperty(property)) {
        part.propertyId = sp.propertyId;
        final unit = session.unitCache[sp.unitId];
        if (unit != null &&
            _activeUnit(unit) &&
            unit.propertyId == sp.propertyId) {
          part.unitId = sp.unitId;
        }
      }
      _parts.add(part);
    }
  }

  /// Did the user save exactly the suggested split?
  bool _sameAsSuggestedSplit(TransactionSuggestion s) {
    if (!s.isSplit || _parts.length != s.splits.length) return false;
    for (var i = 0; i < _parts.length; i++) {
      final a = _parts[i];
      final b = s.splits[i];
      if (a.bucket.key != b.bucket ||
          !_same(a.category, b.category) ||
          !_same(a.subcategory, b.subcategory) ||
          a.cents != (b.amount * 100).round()) {
        return false;
      }
    }
    return true;
  }

  /// Income: preselects where this payer's earlier deposits went.
  void _applySuggestedAllocation(TransactionSuggestion s) {
    if (_rows.length != 1) return;
    final session = context.read<AppSession>();

    // A payment was matched: start with it linked (checked again once the
    // payments have loaded; it is dropped if it is gone).
    final pay = s.payment;
    if (pay != null && pay.isLink && pay.paymentId != null) {
      _rows.first
        ..link = true
        ..paymentId = pay.paymentId;
    }

    final property = session.propertyCache[s.propertyId];
    if (property == null || !_activeProperty(property)) return;
    final row = _rows.first;
    row.propertyId = s.propertyId;
    final unit = session.unitCache[s.unitId];
    if (unit != null && _activeUnit(unit) && unit.propertyId == s.propertyId) {
      row.unitId = s.unitId;
      final tenant = session.tenantCache[s.tenantId];
      if (tenant != null) row.tenantId = s.tenantId;
    }
  }

  /// Tells the categorizer service whether its suggestion was right.
  Future<void> _recordDecision({
    required bool split,
    required String category,
  }) async {
    final s = _suggestion;
    if (s == null) return;
    final session = context.read<AppSession>();
    final orgId = session.activeOrgId;
    if (orgId == null) return;

    final bucket = split ? _parts.first.bucket : _bucket;
    final sub = split ? _parts.first.subcategory : _subcategory;
    final agreed = split
        ? _sameAsSuggestedSplit(s)
        : (!s.isSplit &&
            bucket.key == s.bucket &&
            _same(category, s.category) &&
            _same(sub, s.subcategory));

    await SuggestionRepository().resolve(
      orgId: orgId,
      txId: s.txId,
      status: agreed ? 'approved' : 'overridden',
      userId: session.user?.userId.toString(),
      finalBucket: bucket.key,
      finalCategory: split ? 'Split' : category,
      finalSubcategory: split ? null : sub,
    );
  }
  bool get _isIncome => _bucket == FinanceBucket.income;
  int get _depositCents => (widget.item.tx.amount.abs() * 100).round();

  @override
  void initState() {
    super.initState();
    final session = context.read<AppSession>();
    final linked = _linked;

    if (linked != null) {
      _bucket = bucketFromKey(linked.bucket) ?? widget.item.bucket;
      _category = _blankToNull(linked.category);
      _subcategory = _blankToNull(linked.subcategory);

      // Only keep allocations that still exist.
      final property = session.propertyCache[linked.propertyId];
      if (property != null && _activeProperty(property)) {
        _propertyId = linked.propertyId;
        final unit = session.unitCache[linked.unitId];
        if (unit != null &&
            _activeUnit(unit) &&
            unit.propertyId == _propertyId) {
          _unitId = linked.unitId;
        }
      }
    } else {
      _bucket = widget.item.bucket;
      final s = _suggestion;
      if (s != null) _applySuggestedCategory(s);
    }

    _resetRows();

    final s = _suggestion;
    if (linked == null && s != null && _isIncome) _applySuggestedAllocation(s);
    if (linked == null && s != null && s.isSplit) _applySuggestedSplit(s);
    if (linked == null) _autoSelectLocation(session);

    if (linked != null && linked.splits.length > 1) {
      _splitMode = true;
      for (final sp in linked.splits) {
        _parts.add(
          _SplitPart(
            bucket: bucketFromKey(sp.bucket) ?? FinanceBucket.expense,
            text: sp.amount.toStringAsFixed(2),
          )
            ..category = sp.category
            ..subcategory = _blankToNull(sp.subcategory)
            ..propertyId = sp.propertyId
            ..unitId = sp.unitId,
        );
      }
    }

    if (_isIncome) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _loadPayments();
        for (final r in _rows) {
          if (r.tenantId == null && !r.link) _ensureTenants(r);
        }
      });
    }
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.amount.dispose();
    }
    for (final p in _parts) {
      p.amount.dispose();
    }
    super.dispose();
  }

  /// Income rows: restored from the saved record, or one row for the whole
  /// deposit. Other buckets have no rows.
  void _resetRows() {
    for (final r in _rows) {
      r.amount.dispose();
    }
    _rows.clear();
    if (!_isIncome) return;

    final linked = _linked;
    if (linked != null && linked.bucket == FinanceBucket.income.key) {
      for (final a in linked.allocations) {
        final row = _AllocRow(
          link: a.isLinked,
          text: a.amount.toStringAsFixed(2),
        )
          ..paymentId = a.paymentId
          ..propertyId = a.propertyId
          ..unitId = a.unitId
          ..tenantId = a.tenantId;
        _rows.add(row);
      }
    }
    if (_rows.isEmpty) {
      _rows.add(
        _AllocRow(text: (_depositCents / 100).toStringAsFixed(2)),
      );
    }
    if (_paymentsLoaded) _attachPayments();
  }

  String get _defaultType =>
      TransactionCategorizationService.paymentTypeFor(_category ?? '');

  /// The type a row will be saved with.
  String _typeOf(_AllocRow r) => r.type ?? _defaultType;

  void _attachPayments() {
    for (final r in _rows) {
      if (r.paymentId == null) continue;
      if (!r.link) {
        // A payment we created earlier: bring back its type (rent / deposit).
        for (final p in _allPayments) {
          if (p.paymentId == r.paymentId) {
            if (p.paymentType != _defaultType) r.type = p.paymentType;
            break;
          }
        }
        continue;
      }
      final found = _allPayments
          .where((p) => p.paymentId == r.paymentId)
          .cast<PaymentModel?>()
          .firstWhere((_) => true, orElse: () => null);
      if (found == null) {
        r.paymentId = null; // archived since
        r.payment = null;
      } else {
        r.payment = found;
      }
    }
  }

  // ------------------------------------------------------------
  // Payments to link (orgs/{orgId}/Payments)
  // ------------------------------------------------------------
  Future<void> _loadPayments() async {
    if (_paymentsLoaded || _paymentsLoading) return;
    final orgId = context.read<AppSession>().activeOrgId;
    if (orgId == null) return;

    setState(() {
      _paymentsLoading = true;
      _paymentsError = null;
    });

    try {
      final payments =
          await context.read<PaymentService>().paymentRepo.fetchPayments(orgId);
      final transactions =
          await TransactionRepository().getAllTransactions(orgId: orgId);

      // How much of each payment other bank deposits already cover.
      final ownId = _linked?.id;
      final totals = <String, double>{};
      for (final t in transactions) {
        if (t.id == ownId) continue;
        for (final a in t.allocations) {
          totals[a.paymentId] = (totals[a.paymentId] ?? 0) + a.amount;
        }
      }

      if (!mounted) return;
      setState(() {
        _allPayments = payments;
        _linkedTotals = totals;
        _paymentsLoaded = true;
        _paymentsLoading = false;
        _attachPayments();

        // New categorization: start in "link" mode when there is something
        // to link.
        if (_linked == null && _rows.length == 1) {
          final r = _rows.first;
          if (!r.link && r.propertyId == null && r.paymentId == null) {
            r.link = _candidates(r, false).isNotEmpty;
          }
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _paymentsLoading = false;
        _paymentsError = 'Could not load payments: $e';
      });
    }
  }

  int _daysBetween(int epoch, DateTime bankDate) {
    final e = DateTime.fromMillisecondsSinceEpoch(epoch, isUtc: true);
    final a = DateTime.utc(e.year, e.month, e.day);
    final b = DateTime.utc(bankDate.year, bankDate.month, bankDate.day);
    return a.difference(b).inDays.abs();
  }

  /// Amount this row is most likely meant to cover: what is still
  /// unallocated apart from the row itself (or the whole deposit).
  double _targetFor(_AllocRow row) {
    var others = 0;
    for (final r in _rows) {
      if (!identical(r, row)) others += r.cents;
    }
    final left = _depositCents - others;
    return (left > 0 ? left : _depositCents) / 100;
  }

  /// Money-received payments (credit) within [_windowDays] of the bank date
  /// that match the chosen category (or all types), still have an open
  /// amount and aren't used by another row. Exact amount matches first,
  /// then the closest dates.
  List<_PaymentCandidate> _candidates(_AllocRow row, bool showAllTypes) {
    final tx = widget.item.tx;
    final target = _targetFor(row);
    final type = _typeOf(row);
    final usedElsewhere = {
      for (final r in _rows)
        if (!identical(r, row) && r.link && r.paymentId != null) r.paymentId!,
    };
    final result = <_PaymentCandidate>[];

    for (final p in _allPayments) {
      if (p.transactionType != 'credit' || p.status != 'active' || p.isDeleted ||
          p.paymentType == 'Rent Credit') {
        continue;
      }
      if (usedElsewhere.contains(p.paymentId)) continue;
      final isCurrent = p.paymentId == row.paymentId;
      final linkedAmount = _linkedTotals[p.paymentId] ?? 0;
      final remaining = p.amount - linkedAmount;
      // Fully covered by other deposits: nothing left to link.
      if (remaining <= 0.005 && !isCurrent) continue;
      if (!showAllTypes && p.paymentType != type && !isCurrent) continue;

      var days = _daysBetween(p.effectiveDateEpoch, tx.date);
      if (p.actualDateEpoch > 0) {
        final actual = _daysBetween(p.actualDateEpoch, tx.date);
        if (actual < days) days = actual;
      }
      if (days > _windowDays && !isCurrent) continue;

      result.add(
        _PaymentCandidate(
          payment: p,
          days: days,
          linkedAmount: linkedAmount,
          remaining: remaining,
          amountMatch: (remaining - target).abs() < 0.005,
          covers: remaining >= target - 0.005,
        ),
      );
    }

    result.sort((a, b) {
      if (a.amountMatch != b.amountMatch) return a.amountMatch ? -1 : 1;
      final c = a.days.compareTo(b.days);
      return c != 0 ? c : a.payment.amount.compareTo(b.payment.amount);
    });
    return result;
  }

  Future<void> _choosePayment(_AllocRow row) async {
    final tx = widget.item.tx;
    final picked = await showModalBottomSheet<_PaymentCandidate>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _PaymentPicker(
        candidates: (all) => _candidates(row, all),
        typeLabel: _typeOf(row),
        windowDays: _windowDays,
        collapsedCount: _collapsedCount,
        bankDate: tx.date,
        target: _targetFor(row),
        selectedId: row.paymentId,
        loading: _paymentsLoading && !_paymentsLoaded,
        error: _paymentsLoaded ? null : _paymentsError,
        onRetry: _loadPayments,
      ),
    );
    if (picked == null || !mounted) return;

    final p = picked.payment;
    final target = _targetFor(row);
    setState(() {
      row.link = true;
      row.paymentId = p.paymentId;
      row.payment = p;
      row.propertyId = p.propertyId;
      row.unitId = p.unitId;
      row.tenantId = p.tenantId;
      final use = picked.remaining < target ? picked.remaining : target;
      row.amount.text = use.toStringAsFixed(2);
    });
  }

  // ------------------------------------------------------------
  // Allocation options (property -> unit -> tenant)
  // ------------------------------------------------------------
  List<PropertyModel> _properties(AppSession s) {
    final list = s.propertyCache.values.where(_activeProperty).toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  List<UnitModel> _units(AppSession s, String propertyId) {
    final list = s.unitCache.values
        .where((u) => u.propertyId == propertyId && _activeUnit(u))
        .toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  /// Tenants on the unit's current lease, the one already chosen, and the
  /// tenants chosen on the other rows (an agency, or a tenant responsible
  /// for several units, pays for units that aren't on their own lease).
  List<TenantModel> _tenants(
    AppSession s,
    String? unitId, {
    String? current,
    Iterable<String?> extra = const [],
  }) {
    final result = <TenantModel>[];
    void add(TenantModel? t) {
      if (t != null && !t.isDeleted && !result.any((r) => r.tenantId == t.tenantId)) {
        result.add(t);
      }
    }

    final unit = unitId == null ? null : s.unitCache[unitId];
    final leaseId = unit?.currentLeaseId;
    final lease = leaseId == null ? null : s.currentLeaseCache[leaseId];
    if (lease != null) {
      for (final id in lease.tenantIds) {
        add(s.tenantCache[id]);
      }
    }
    // The unit no longer points at a lease (it was ended or replaced) but the
    // tenant may still be paying: use the tenants found on its lease history.
    if (result.isEmpty && unitId != null) {
      for (final t in _fallbackTenants[unitId] ?? const <TenantModel>[]) {
        add(t);
      }
    }
    if (current != null) add(s.tenantCache[current]);
    for (final id in extra) {
      if (id != null) add(s.tenantCache[id]);
    }
    return result;
  }

  String? _defaultTenantId(AppSession s, UnitModel? unit) {
    if (unit == null) return null;
    final leaseId = unit.currentLeaseId;
    final lease = leaseId == null ? null : s.currentLeaseCache[leaseId];
    if (lease == null) return null;

    final tenants = lease.tenantIds
        .map((id) => s.tenantCache[id])
        .whereType<TenantModel>()
        .where((t) => !t.isDeleted)
        .toList();
    if (tenants.isEmpty) return null;

    for (final t in tenants) {
      if (lease.tenantRoles[t.tenantId] == 'Lease Holder') return t.tenantId;
    }
    return tenants.first.tenantId;
  }

  final Map<String, List<TenantModel>> _fallbackTenants = {};
  final Set<String> _fallbackAsked = {};

  /// A unit with no current lease (or whose lease has no tenants) would block
  /// the payment. Look through its lease history for the lease that has not
  /// ended yet (else the latest one) and offer its tenants.
  Future<void> _ensureTenants(_AllocRow row) async {
    final unitId = row.unitId;
    if (unitId == null || _fallbackAsked.contains(unitId)) return;
    final s = context.read<AppSession>();
    if (_tenants(s, unitId).isNotEmpty) return;
    _fallbackAsked.add(unitId);
    try {
      final org = s.activeOrgId;
      final unit = s.unitCache[unitId];
      if (org == null || unit == null) return;
      final ids = <String>{
        ...unit.leaseHistory.reversed,
        for (final l in s.currentLeaseCache.values)
          if (l.unitId == unitId) l.leaseId,
      };
      final leases = <LeaseDetailsModel>[];
      for (final id in ids) {
        if (id.isEmpty) continue;
        final snap = await FirebaseDatabase.instance.ref('orgs/$org/LeaseDetails/$id').get();
        if (snap.value is! Map) continue;
        final l = LeaseDetailsModel.fromMap(id, Map<String, dynamic>.from(snap.value as Map));
        if (l.isDeleted || l.status == 'archived' || l.status == 'deleted' || l.tenantIds.isEmpty) continue;
        leases.add(l);
      }
      if (leases.isEmpty) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      leases.sort((a, b) {
        final ao = a.endDateEpoch <= 0 || a.endDateEpoch >= now ? 1 : 0;
        final bo = b.endDateEpoch <= 0 || b.endDateEpoch >= now ? 1 : 0;
        if (ao != bo) return bo.compareTo(ao); // not ended yet first
        return b.endDateEpoch.compareTo(a.endDateEpoch);
      });
      final lease = leases.first;
      final got = await s.tenantRepo
          .getTenantsByIds(org, lease.tenantIds.map((e) => e.toString()).toList());
      if (!mounted) return;
      setState(() {
        _fallbackTenants[unitId] = got.where((t) => !t.isDeleted).toList();
        if (row.unitId == unitId && row.tenantId == null && got.isNotEmpty) {
          final holder = got.where((t) => lease.tenantRoles[t.tenantId] == 'Lease Holder');
          row.tenantId = (holder.isNotEmpty ? holder.first : got.first).tenantId;
        }
      });
    } catch (_) {}
  }

  /// With only one property (and one unit in it) there is nothing to choose:
  /// pick it. Never overrides a choice that is already made.
  void _autoSelectLocation(AppSession session) {
    final props = _properties(session);
    if (props.length != 1) return;
    final pid = props.first.propertyId;
    final units = _units(session, pid);
    final uid = units.length == 1 ? units.first.unitId : null;
    if (!_isIncome && _propertyId == null) {
      _propertyId = pid;
      _unitId ??= uid;
    }
    for (final r in _rows) {
      if (r.link || r.propertyId != null) continue;
      r.propertyId = pid;
      if (uid != null) {
        r.unitId = uid;
        r.tenantId = _defaultTenantId(session, units.first);
      }
    }
  }

  void _autoSelectPart(AppSession session, _SplitPart part) {
    final props = _properties(session);
    if (props.length != 1 || part.propertyId != null) return;
    part.propertyId = props.first.propertyId;
    final units = _units(session, props.first.propertyId);
    if (units.length == 1) part.unitId = units.first.unitId;
  }

  void _onPropertyChanged(String? id) {
    final session = context.read<AppSession>();
    setState(() {
      _propertyId = id;
      _unitId = null;
      if (id != null) {
        final units = _units(session, id);
        if (units.length == 1) _unitId = units.first.unitId;
      }
    });
  }

  void _onRowPropertyChanged(_AllocRow row, String? id) {
    final session = context.read<AppSession>();
    setState(() {
      row.propertyId = id;
      row.unitId = null;
      row.tenantId = null;

      // A single-unit property needs no further choice.
      if (id != null) {
        final units = _units(session, id);
        if (units.length == 1) {
          row.unitId = units.first.unitId;
          row.tenantId = _defaultTenantId(session, units.first);
        }
      }
    });
    if (row.unitId != null && row.tenantId == null) _ensureTenants(row);
  }

  void _onRowUnitChanged(_AllocRow row, String? id) {
    final session = context.read<AppSession>();
    final unit = id == null ? null : session.unitCache[id];
    setState(() {
      row.unitId = id;
      row.tenantId = _defaultTenantId(session, unit);
    });
    if (row.tenantId == null) _ensureTenants(row);
  }

  void _setMode(_AllocRow row, bool link) {
    setState(() {
      if (row.link == link) return;
      row.link = link;
      row.paymentId = null;
      row.payment = null;
      row.propertyId = null;
      row.unitId = null;
      row.tenantId = null;
    });
  }

  void _addRow() {
    final left = _depositCents - _rows.fold<int>(0, (s, r) => s + r.cents);
    // A second slice is usually the same tenant (rent + deposit): start from
    // the previous row's property / unit / tenant.
    final prev = _rows.isNotEmpty && !_rows.last.link ? _rows.last : null;
    setState(() {
      _rows.add(
        _AllocRow(
          link: false,
          text: left > 0 ? (left / 100).toStringAsFixed(2) : '',
        )
          ..propertyId = prev?.propertyId
          ..unitId = prev?.unitId
          ..tenantId = prev?.tenantId
          ..type = prev == null ? null : (_typeOf(prev) == 'Rent' ? 'Security Deposit' : null),
      );
    });
  }

  void _removeRow(_AllocRow row) {
    setState(() {
      _rows.remove(row);
      row.amount.dispose();
      if (_rows.isEmpty) {
        _rows.add(_AllocRow(text: (_depositCents / 100).toStringAsFixed(2)));
      }
    });
  }

  void _useRemaining(_AllocRow row) {
    var others = 0;
    for (final r in _rows) {
      if (!identical(r, row)) others += r.cents;
    }
    final left = _depositCents - others;
    if (left <= 0) return;
    setState(() => row.amount.text = (left / 100).toStringAsFixed(2));
  }

  // ------------------------------------------------------------
  // Split (expense / debt over several categories)
  // ------------------------------------------------------------
  void _enterSplit() {
    final bucket = _isIncome ? FinanceBucket.expense : _bucket;
    for (final p in _parts) {
      p.amount.dispose();
    }
    _parts
      ..clear()
      ..add(
        _SplitPart(
          bucket: bucket,
          text: (_depositCents / 100).toStringAsFixed(2),
        )
          ..category = _category
          ..subcategory = _subcategory
          ..propertyId = _propertyId
          ..unitId = _unitId,
      )
      ..add(_SplitPart(bucket: bucket));
    _autoSelectPart(context.read<AppSession>(), _parts.last);
    _splitMode = true;
  }

  void _leaveSplit() {
    setState(() {
      for (final p in _parts) {
        p.amount.dispose();
      }
      _parts.clear();
      _splitMode = false;
      // A saved split carries the placeholder category "Split".
      if (_linked != null && _linked!.splits.length > 1) {
        _category = null;
        _subcategory = null;
      }
    });
  }

  void _addPart() {
    final left = _depositCents - _partsCents;
    final part = _SplitPart(
      bucket: _parts.isEmpty ? FinanceBucket.expense : _parts.last.bucket,
      text: left > 0 ? (left / 100).toStringAsFixed(2) : '',
    );
    _autoSelectPart(context.read<AppSession>(), part);
    setState(() => _parts.add(part));
  }

  void _removePart(_SplitPart part) {
    setState(() {
      _parts.remove(part);
      part.amount.dispose();
    });
  }

  void _usePartRemaining(_SplitPart part) {
    var others = 0;
    for (final p in _parts) {
      if (!identical(p, part)) others += p.cents;
    }
    final left = _depositCents - others;
    if (left <= 0) return;
    setState(() => part.amount.text = (left / 100).toStringAsFixed(2));
  }

  int get _partsCents => _parts.fold<int>(0, (sum, p) => sum + p.cents);

  bool get _splitValid =>
      _parts.length >= 2 &&
      _parts.every((p) => p.cents > 0 && p.category != null) &&
      _partsCents == _depositCents;

  String _partSignature() {
    final l = [
      for (final p in _parts)
        '${p.bucket.key}|${p.category}|${_blankToNull(p.subcategory)}|'
            '${p.propertyId}|${p.unitId}|${p.cents}',
    ]..sort();
    return l.join(';');
  }

  String _linkedSplitSignature(ReappTransaction t) {
    final l = [
      for (final sp in t.splits)
        '${sp.bucket}|${sp.category}|${_blankToNull(sp.subcategory)}|'
            '${sp.propertyId}|${sp.unitId}|${(sp.amount * 100).round()}',
    ]..sort();
    return l.join(';');
  }

  // ------------------------------------------------------------
  // State helpers
  // ------------------------------------------------------------
  int get _allocatedCents => _rows.fold<int>(0, (s, r) => s + r.cents);
  int get _unallocatedCents => _depositCents - _allocatedCents;

  /// Why a row can't be saved yet (null when it is fine).
  String? _rowProblem(_AllocRow row) {
    if (row.cents <= 0) return 'Enter an amount';
    if (row.link) {
      if (row.paymentId == null) return 'Choose a payment';
      final p = row.payment;
      if (p != null) {
        final open = ((p.amount - (_linkedTotals[p.paymentId] ?? 0)) * 100).round();
        if (row.cents > open) {
          return 'More than the ${_money.format(open / 100)} open on that payment';
        }
      }
    } else if (row.propertyId == null ||
        row.unitId == null ||
        row.tenantId == null) {
      return 'Choose property, unit and tenant';
    }
    return null;
  }

  /// Income is recorded as payments, so the whole deposit must be allocated.
  bool get _allocationValid {
    if (!_isIncome) return true;
    if (_rows.isEmpty) return false;
    // Wait for the payments to load, so a saved rent / deposit split keeps
    // its types instead of being saved as the category's type.
    if (_paymentsLoading &&
        (_linked?.allocations.any((a) => !a.isLinked) ?? false)) {
      return false;
    }
    if (_rows.any((r) => _rowProblem(r) != null)) return false;
    final ids = [
      for (final r in _rows)
        if (r.link) r.paymentId,
    ];
    if (ids.toSet().length != ids.length) return false;
    return _unallocatedCents == 0;
  }

  String _rowSignature() {
    final l = [
      for (final r in _rows)
        '${r.link ? 'L:${r.paymentId}' : 'C'}|${r.unitId}|${r.tenantId}|${r.cents}|${_typeOf(r)}',
    ]..sort();
    return l.join(';');
  }

  /// The type of the payment behind a saved allocation (the category's type
  /// when the payments are not loaded yet, so nothing looks changed).
  String _savedTypeOf(PaymentAllocation a) {
    for (final p in _allPayments) {
      if (p.paymentId == a.paymentId) return p.paymentType;
    }
    return _defaultType;
  }

  String _linkedSignature(ReappTransaction t) {
    final l = [
      for (final a in t.allocations)
        '${a.isLinked ? 'L:${a.paymentId}' : 'C'}|${a.unitId}|${a.tenantId}|${(a.amount * 100).round()}|${_savedTypeOf(a)}',
    ]..sort();
    return l.join(';');
  }

  bool get _changed {
    final linked = _linked;
    if (_splitMode) {
      if (linked == null) return true;
      return _partSignature() != _linkedSplitSignature(linked);
    }
    if (linked == null) return _category != null;

    if (_bucket.key != linked.bucket ||
        !_same(_category, linked.category) ||
        !_same(_subcategory, linked.subcategory)) {
      return true;
    }
    if (_isIncome) return _rowSignature() != _linkedSignature(linked);
    return _propertyId != linked.propertyId || _unitId != linked.unitId;
  }

  bool get _canSave =>
      (_splitMode ? _splitValid : (_category != null && _allocationValid)) &&
      _changed &&
      !_saving;

  // ------------------------------------------------------------
  // Category options
  // ------------------------------------------------------------
  List<String> _categoryNames() {
    final names =
        widget.categories.active(_bucket).map((c) => c.name).toList();

    // Keep the current category visible even if it was archived, renamed
    // or was saved before categories existed.
    final linked = _linked;
    if (linked != null &&
        linked.splits.isEmpty &&
        _bucket.key == linked.bucket &&
        linked.category.trim().isNotEmpty &&
        !names.any((n) => _same(n, linked.category))) {
      names.insert(0, linked.category);
    }
    return names;
  }

  List<String> _subcategoryNames() {
    final names = [
      ...?widget.categories.find(_bucket, _category)?.subcategories,
    ];
    final linked = _linked;
    if (linked != null &&
        _same(_category, linked.category) &&
        _blankToNull(linked.subcategory) != null &&
        !names.any((n) => _same(n, linked.subcategory))) {
      names.insert(0, linked.subcategory!);
    }
    return names;
  }

  // ------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------
  TransactionCategorizationService _service() {
    return TransactionCategorizationService(
      session: context.read<AppSession>(),
      payments: context.read<PaymentService>(),
      transactions: TransactionRepository(),
    );
  }

  Future<void> _save() async {
    final split = _splitMode;
    final category = split ? _parts.first.category : _category;
    if (category == null || !(split ? _splitValid : _allocationValid)) return;

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      await _service().categorize(
        widget.item,
        CategorizationRequest(
          bucket: split ? _parts.first.bucket : _bucket,
          category: category,
          subcategory: split ? _parts.first.subcategory : _subcategory,
          propertyId: (_isIncome || split) ? null : _propertyId,
          unitId: (_isIncome || split) ? null : _unitId,
          splits: split
              ? [
                  for (final p in _parts)
                    SplitRequest(
                      bucket: p.bucket,
                      category: p.category!,
                      subcategory: p.subcategory,
                      propertyId: p.propertyId,
                      unitId: p.unitId,
                      amount: p.cents / 100,
                    ),
                ]
              : const [],
          allocations: _isIncome
              ? [
                  for (final r in _rows)
                    AllocationRequest(
                      amount: r.cents / 100,
                      propertyId: r.propertyId,
                      unitId: r.unitId,
                      tenantId: r.tenantId,
                      linkPaymentId: r.link ? r.paymentId : null,
                      paymentType: r.link ? null : r.type,
                    ),
                ]
              : const [],
        ),
      );
      await _recordDecision(split: split, category: category);
      final inv = _invoice;
      final repairOnly = split
          ? _parts.every((p) => isRepairCategory(p.category ?? ''))
          : isRepairCategory(category);
      if (inv != null && !_isIncome && repairOnly && mounted) {
        final s = context.read<AppSession>();
        final orgId = s.activeOrgId;
        if (orgId != null) {
          final rec = await TransactionRepository().getByPlaidTransactionId(
              orgId: orgId, plaidTransactionId: widget.item.tx.transactionId);
          if (rec != null) {
            final ledger = RepairLedger(orgId, s.user?.userId.toString() ?? '');
            final by = s.user?.fullName.trim() ?? '';
            final amounts = {for (final p in inv.parts) p.issueId: p.amount};
            if (inv.parts.length == 1) {
              if (!inv.alreadyPaid) {
                await ledger.settleInvoicePublic(inv.invoiceId, amounts, byName: by);
              }
              await ledger.link(rec, inv.parts.first.issueId, byName: by);
            } else {
              await ledger.linkInvoice(rec, inv.invoiceId, amounts,
                  invoicePaid: inv.alreadyPaid, byName: by);
            }
          }
        }
      } else if (!split && !_isIncome && isRepairCategory(category) && mounted) {
        final s = context.read<AppSession>();
        final orgId = s.activeOrgId;
        if (orgId != null) {
          final rec = await TransactionRepository().getByPlaidTransactionId(
              orgId: orgId, plaidTransactionId: widget.item.tx.transactionId);
          if (rec != null && mounted) {
            await showRepairLinkDialog(context,
                session: s,
                tx: rec,
                vendor: widget.item.tx.merchantName.isNotEmpty
                    ? widget.item.tx.merchantName
                    : widget.item.tx.name);
          }
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save: $e';
      });
    }
  }

  Future<void> _remove() async {
    final linked = _linked;
    if (linked == null) return;

    final created = linked.allocations.where((a) => !a.isLinked).length;
    final links = linked.allocations.length - created;
    final message = StringBuffer(
      'This bank transaction goes back to Uncategorized.',
    );
    if (created > 0) {
      message.write(
        ' The ${created == 1 ? 'payment' : '$created payments'} created from '
        'it ${created == 1 ? 'is' : 'are'} removed from Payments.',
      );
    }
    if (links > 0) {
      message.write(
        ' ${links == 1 ? 'The linked payment stays' : 'The $links linked payments stay'} '
        'in Payments; only the link is removed.',
      );
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove categorization?'),
        content: Text(message.toString()),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      await _service().removeCategorization(widget.item);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not remove: $e';
      });
    }
  }

  void _openManager() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TransactionCategoryManagerPage(
          controller: widget.categories,
          initialBucket: _bucket,
        ),
      ),
    );
  }

  // ------------------------------------------------------------
  // UI
  // ------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tx = widget.item.tx;
    final moneyIn = FinanceClassifier.isMoneyIn(tx);
    final linked = _linked;

    return PopScope(
      canPop: _saving || !_changed,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final discard = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Discard your changes?'),
            content: const Text('Nothing has been saved yet. Tap “Save” to keep your choices.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep editing'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Discard'),
              ),
            ],
          ),
        );
        if (discard == true && mounted) Navigator.pop(context, false);
      },
      child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: ListenableBuilder(
          listenable: widget.categories,
          builder: (context, _) {
            final names = _categoryNames();
            final subs = _subcategoryNames();

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ---- Transaction summary ----
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(children: [
                    Expanded(
                      child: Text(
                        tx.merchantName.isNotEmpty ? tx.merchantName : tx.name,
                        style: theme.textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.maybePop(context),
                    ),
                  ]),
                ),
                const SizedBox(height: 4),
                Text(
                  '${_dateFmt.format(tx.date)}  ·  '
                  '${moneyIn ? 'Money in' : 'Money out'} '
                  '${_money.format(tx.amount.abs())}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: moneyIn ? Colors.green.shade700 : Colors.red.shade700,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (tx.name.isNotEmpty && tx.name != tx.merchantName) ...[
                  const SizedBox(height: 2),
                  Text(
                    tx.name,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
                if (tx.category.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Bank label: ${tx.category.join(' › ')}',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
                if (tx.pending) ...[
                  const SizedBox(height: 8),
                  _banner(
                    Icons.schedule,
                    'Pending at the bank. Your category carries over '
                    'automatically when it posts, and it is never counted twice.',
                    Colors.orange.shade800,
                  ),
                ],
                const SizedBox(height: 12),

                if (linked?.reviewReason != null) ...[
                  _banner(
                    Icons.fact_check_outlined,
                    '${linked!.reviewReason} Saving a change here clears this notice.',
                    Colors.orange.shade800,
                  ),
                  const SizedBox(height: 8),
                ],

                // ---- Current status ----
                linked != null
                    ? _banner(
                        Icons.check_circle_outline,
                        'Categorized as ${bucketFromKey(linked.bucket)?.shortLabel ?? linked.bucket}'
                        ' · ${linked.category}'
                        '${_blankToNull(linked.subcategory) != null ? ' · ${linked.subcategory}' : ''}',
                        Colors.green.shade700,
                      )
                    : (_suggestion != null
                        ? _banner(
                            Icons.auto_awesome,
                            'Suggested: ${_suggestion!.label} '
                            '(${(_suggestion!.confidence * 100).round()}%)'
                            '${describeSuggestedPayment(_suggestion!, context.read<AppSession>()) == null ? '' : '. ${describeSuggestedPayment(_suggestion!, context.read<AppSession>())}'}'
                            '. Change it if it is wrong.',
                            AppColors.primaryDark,
                          )
                        : _banner(
                            Icons.warning_amber_rounded,
                            'Not categorized yet — pick a category',
                            Colors.orange.shade800,
                          )),
                const SizedBox(height: 16),

                if (!_splitMode) ...[
                // ---- Bucket ----
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<FinanceBucket>(
                    showSelectedIcon: false,
                    segments: [
                      for (final b in FinanceBucket.values)
                        ButtonSegment(value: b, label: Text(b.shortLabel)),
                    ],
                    selected: {_bucket},
                    onSelectionChanged: _saving
                        ? null
                        : (s) {
                            setState(() {
                              final next = s.first;
                              _bucket = next;
                              if (linked != null && next.key == linked.bucket) {
                                // back to the original bucket: restore it
                                _category = _blankToNull(linked.category);
                                _subcategory = _blankToNull(linked.subcategory);
                              } else {
                                _category = null;
                                _subcategory = null;
                              }
                              _resetRows();
                            });
                            if (s.first == FinanceBucket.income) _loadPayments();
                          },
                  ),
                ),
                const SizedBox(height: 16),

                // ---- Category ----
                Text('Category', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                if (widget.categories.loading && names.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (widget.categories.error != null && names.isEmpty)
                  Row(
                    children: [
                      Expanded(child: Text(widget.categories.error!)),
                      TextButton(
                        onPressed: widget.categories.load,
                        child: const Text('Retry'),
                      ),
                    ],
                  )
                else if (names.isEmpty)
                  Text(
                    'No ${_bucket.shortLabel.toLowerCase()} categories yet. '
                    'Add some with “Manage categories”.',
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final n in names)
                        ChoiceChip(
                          label: Text(n),
                          selected: _same(_category, n),
                          onSelected: _saving
                              ? null
                              : (_) => setState(() {
                                    if (!_same(_category, n)) {
                                      _category = n;
                                      _subcategory = null;
                                      if (!isRepairCategory(n)) _invoice = null;
                                    }
                                  }),
                        ),
                    ],
                  ),

                // ---- Subcategory ----
                if (_category != null && subs.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text('Subcategory (optional)',
                      style: theme.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final s in subs)
                        ChoiceChip(
                          label: Text(s),
                          selected: _same(_subcategory, s),
                          onSelected: _saving
                              ? null
                              : (sel) =>
                                  setState(() => _subcategory = sel ? s : null),
                        ),
                    ],
                  ),
                ],

                // ---- Allocation ----
                if (_category != null) ...[
                  const SizedBox(height: 16),
                  if (!_isIncome && isRepairCategory(_category!) && linked == null) ...[
                    _invoiceCard(theme),
                    const SizedBox(height: 12),
                  ],
                  _isIncome
                      ? _incomeSection(theme)
                      : _allocationSection(theme),
                ],

                if (!_isIncome) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _saving ? null : () => setState(_enterSplit),
                      icon: const Icon(Icons.call_split, size: 18),
                      label: const Text('Split into parts (e.g. mortgage)'),
                    ),
                  ),
                ],
                ],

                if (_splitMode) ...[
                  if (_invoice != null) ...[
                    const SizedBox(height: 16),
                    _invoiceCard(theme),
                  ],
                  const SizedBox(height: 16),
                  _splitSection(theme),
                ],

                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],

                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _canSave ? _save : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(linked == null
                              ? 'Save category'
                              : 'Save change'),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    TextButton.icon(
                      onPressed: _saving ? null : _openManager,
                      icon: const Icon(Icons.tune, size: 18),
                      label: const Text('Manage categories'),
                    ),
                    const Spacer(),
                    if (linked != null)
                      TextButton(
                        onPressed: _saving ? null : _remove,
                        style: TextButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                        child: const Text('Remove'),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
      ),
    );
  }

  InputDecoration _deco(String label) => InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      );

  Future<void> _pickInvoice() async {
    final session = context.read<AppSession>();
    final m = await showInvoiceMatchSheet(context,
        session: session, amount: _depositCents / 100);
    if (m == null || !mounted) return;
    final groups = m.byUnit(_depositCents);
    String? nn(String v) => v.isEmpty ? null : v;
    setState(() {
      _invoice = m;
      for (final p in _parts) {
        p.amount.dispose();
      }
      _parts.clear();
      if (groups.length <= 1) {
        _splitMode = false;
        if (groups.isNotEmpty) {
          _propertyId = nn(groups.first.propertyId);
          _unitId = nn(groups.first.unitId);
        }
      } else {
        // The invoice covers several units: one part per unit.
        _splitMode = true;
        for (final g in groups) {
          _parts.add(_SplitPart(
              bucket: _bucket, text: (g.cents / 100).toStringAsFixed(2))
            ..category = _category
            ..subcategory = _subcategory
            ..propertyId = nn(g.propertyId)
            ..unitId = nn(g.unitId));
        }
      }
    });
  }

  /// Maintenance: match this payment to an invoice or a payment recorded on one.
  Widget _invoiceCard(ThemeData theme) {
    final m = _invoice;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: m == null
          ? Row(children: [
              const Icon(Icons.receipt_long_outlined, size: 20),
              const SizedBox(width: 8),
              const Expanded(child: Text('Is this an invoice you were billed?')),
              TextButton(
                onPressed: _saving ? null : _pickInvoice,
                child: const Text('Match invoice'),
              ),
            ])
          : Row(children: [
              const Icon(Icons.check_circle, size: 20, color: AppColors.positive),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${m.label} · ${m.parts.length} job${m.parts.length == 1 ? '' : 's'}'
                  '${m.alreadyPaid ? ' (payment already recorded)' : ' will be marked paid'}',
                ),
              ),
              TextButton(
                onPressed: _saving ? null : _pickInvoice,
                child: const Text('Change'),
              ),
              IconButton(
                tooltip: 'Remove',
                icon: const Icon(Icons.close, size: 18),
                onPressed: _saving ? null : () => setState(() => _invoice = null),
              ),
            ]),
    );
  }

  /// Expense / debt: optional property and unit labels.
  Widget _allocationSection(ThemeData theme) {
    final session = context.read<AppSession>();
    final properties = _properties(session);
    final units =
        _propertyId == null ? <UnitModel>[] : _units(session, _propertyId!);

    final propertyValue =
        properties.any((p) => p.propertyId == _propertyId) ? _propertyId : null;
    final unitValue = units.any((u) => u.unitId == _unitId) ? _unitId : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Allocate to (optional)', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        DropdownButtonFormField<String?>(
          value: propertyValue,
          isExpanded: true,
          decoration: _deco('Property'),
          items: [
            const DropdownMenuItem<String?>(value: null, child: Text('None')),
            for (final p in properties)
              DropdownMenuItem<String?>(
                value: p.propertyId,
                child: Text(p.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: _saving ? null : _onPropertyChanged,
        ),
        if (propertyValue != null) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            value: unitValue,
            isExpanded: true,
            decoration: _deco('Unit'),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Whole property'),
              ),
              for (final u in units)
                DropdownMenuItem<String?>(
                  value: u.unitId,
                  child: Text(u.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged:
                _saving ? null : (v) => setState(() => _unitId = v),
          ),
        ],
      ],
    );
  }

  // ------------------------------------------------------------
  // Expense / debt split over several categories
  // ------------------------------------------------------------
  Widget _splitSection(ThemeData theme) {
    final left = _depositCents - _partsCents;
    final balanced = left == 0;
    final color = balanced ? Colors.green.shade700 : Colors.orange.shade800;
    final status = balanced
        ? 'Fully assigned · ${_money.format(_depositCents / 100)}'
        : left > 0
            ? '${_money.format(left / 100)} left to assign of '
                '${_money.format(_depositCents / 100)}'
            : 'Over by ${_money.format(-left / 100)}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Split into parts', style: theme.textTheme.titleSmall),
            ),
            TextButton(
              onPressed: _saving ? null : _leaveSplit,
              child: const Text('Single category'),
            ),
          ],
        ),
        Text(
          'Divide this payment over several categories, for example a '
          'mortgage payment: principal as Debt, interest, property tax and '
          'insurance as Expenses. The parts must add up to the bank amount.',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        _banner(
          balanced ? Icons.check_circle_outline : Icons.pie_chart_outline,
          status,
          color,
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < _parts.length; i++) _partCard(theme, i, _parts[i]),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _saving ? null : _addPart,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Add part'),
          ),
        ),
      ],
    );
  }

  Widget _partCard(ThemeData theme, int index, _SplitPart part) {
    final session = context.read<AppSession>();
    final names = [
      for (final c in widget.categories.active(part.bucket)) c.name,
    ];
    if (part.category != null && !names.contains(part.category)) {
      names.insert(0, part.category!); // archived or renamed
    }
    final subs = [
      ...?widget.categories.find(part.bucket, part.category)?.subcategories,
    ];
    if (part.subcategory != null && !subs.contains(part.subcategory)) {
      subs.insert(0, part.subcategory!);
    }

    final properties = _properties(session);
    final units = part.propertyId == null
        ? <UnitModel>[]
        : _units(session, part.propertyId!);
    final propertyValue =
        properties.any((p) => p.propertyId == part.propertyId)
            ? part.propertyId
            : null;
    final unitValue =
        units.any((u) => u.unitId == part.unitId) ? part.unitId : null;

    final left = _depositCents - _partsCents;
    final canFill = (left + part.cents) > 0 && part.cents != left + part.cents;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('Part ${index + 1}',
                      style: theme.textTheme.titleSmall),
                ),
                if (_parts.length > 2)
                  IconButton(
                    tooltip: 'Remove part',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: _saving ? null : () => _removePart(part),
                  ),
              ],
            ),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<FinanceBucket>(
                showSelectedIcon: false,
                segments: [
                  for (final b in const [
                    FinanceBucket.expense,
                    FinanceBucket.debt,
                    FinanceBucket.excluded,
                  ])
                    ButtonSegment(value: b, label: Text(b.shortLabel)),
                ],
                selected: {part.bucket},
                onSelectionChanged: _saving
                    ? null
                    : (sel) => setState(() {
                          if (part.bucket != sel.first) {
                            part.bucket = sel.first;
                            part.category = null;
                            part.subcategory = null;
                          }
                        }),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              value: names.contains(part.category) ? part.category : null,
              isExpanded: true,
              decoration: _deco('Category'),
              items: [
                for (final n in names)
                  DropdownMenuItem<String?>(
                    value: n,
                    child: Text(n, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (v) => setState(() {
                        part.category = v;
                        part.subcategory = null;
                      }),
            ),
            if (subs.isNotEmpty) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String?>(
                value: subs.contains(part.subcategory) ? part.subcategory : null,
                isExpanded: true,
                decoration: _deco('Subcategory (optional)'),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('None'),
                  ),
                  for (final n in subs)
                    DropdownMenuItem<String?>(
                      value: n,
                      child: Text(n, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (v) => setState(() => part.subcategory = v),
              ),
            ],
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              value: propertyValue,
              isExpanded: true,
              decoration: _deco('Property (optional)'),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('None'),
                ),
                for (final p in properties)
                  DropdownMenuItem<String?>(
                    value: p.propertyId,
                    child: Text(p.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (v) => setState(() {
                        part.propertyId = v;
                        part.unitId = null;
                      }),
            ),
            if (propertyValue != null) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String?>(
                value: unitValue,
                isExpanded: true,
                decoration: _deco('Unit (optional)'),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Whole property'),
                  ),
                  for (final u in units)
                    DropdownMenuItem<String?>(
                      value: u.unitId,
                      child: Text(u.name, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged:
                    _saving ? null : (v) => setState(() => part.unitId = v),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    controller: part.amount,
                    enabled: !_saving,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                    ],
                    decoration: _deco('Amount').copyWith(prefixText: '\$ '),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                if (canFill)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: TextButton(
                      onPressed: _saving ? null : () => _usePartRemaining(part),
                      child: const Text('Use remaining'),
                    ),
                  ),
              ],
            ),
            if (part.category == null) ...[
              const SizedBox(height: 6),
              Text(
                'Choose a category',
                style: TextStyle(fontSize: 12, color: theme.colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------
  // Income: the deposit split over one or more payments
  // ------------------------------------------------------------
  Widget _incomeSection(ThemeData theme) {
    final left = _unallocatedCents;
    final balanced = left == 0;
    final color = balanced ? Colors.green.shade700 : Colors.orange.shade800;
    final status = balanced
        ? 'Fully allocated · ${_money.format(_depositCents / 100)}'
        : left > 0
            ? '${_money.format(left / 100)} left to allocate of '
                '${_money.format(_depositCents / 100)}'
            : 'Over by ${_money.format(-left / 100)}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Apply to', style: theme.textTheme.titleSmall),
            ),
            TextButton.icon(
              onPressed: _saving ? null : _addRow,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add split'),
            ),
          ],
        ),
        Text(
          'One deposit can be split: over several units or tenants, or into '
          'rent plus a security deposit for the same tenant (add a row for '
          'each and choose what it pays). Each row becomes its own payment, '
          'or links to a payment that already exists.',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        _banner(
          balanced ? Icons.check_circle_outline : Icons.pie_chart_outline,
          status,
          color,
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < _rows.length; i++) _rowCard(theme, i, _rows[i]),
        const SizedBox(height: 4),
        _banner(
          Icons.receipt_long_outlined,
          _rows.length == 1
              ? 'Saving records a '
                  '${_typeOf(_rows.first)} '
                  'payment in Payments (or links the one you chose) and '
                  'updates the unit’s balance.'
              : 'Saving records or links ${_rows.length} payments, one per '
                  'row, and updates each unit’s balance.',
          theme.colorScheme.primary,
        ),
      ],
    );
  }

  Widget _rowCard(ThemeData theme, int index, _AllocRow row) {
    final session = context.read<AppSession>();
    final problem = _rowProblem(row);
    final others = _unallocatedCents + row.cents; // what this row could take
    final canFill = others > 0 && row.cents != others;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _rows.length == 1 ? 'Payment' : 'Payment ${index + 1}',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (_rows.length > 1)
                  IconButton(
                    tooltip: 'Remove row',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: _saving ? null : () => _removeRow(row),
                  ),
              ],
            ),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: true,
                    icon: Icon(Icons.link),
                    label: Text('Link existing'),
                  ),
                  ButtonSegment(
                    value: false,
                    icon: Icon(Icons.add),
                    label: Text('Create new'),
                  ),
                ],
                selected: {row.link},
                onSelectionChanged:
                    _saving ? null : (s) => _setMode(row, s.first),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: _typeOf(row),
              isExpanded: true,
              decoration: _deco('This part pays'),
              items: [
                for (final t in TransactionCategorizationService.paymentTypes)
                  DropdownMenuItem<String>(
                    value: t,
                    child: Text(t == 'Security Deposit'
                        ? 'Security Deposit (held, not rent)'
                        : t),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (v) => setState(() {
                        row.type = v;
                        // The linked payment was chosen for another type.
                        if (row.link &&
                            row.payment != null &&
                            row.payment!.paymentType != v) {
                          row.paymentId = null;
                          row.payment = null;
                        }
                      }),
            ),
            const SizedBox(height: 12),
            if (row.link)
              _linkField(theme, session, row)
            else ...[
              _createFields(theme, session, row),
              _owedPicker(theme, row),
            ],
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    controller: row.amount,
                    enabled: !_saving,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                    ],
                    decoration: _deco('Amount').copyWith(prefixText: '\$ '),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                if (canFill)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: TextButton(
                      onPressed: _saving ? null : () => _useRemaining(row),
                      child: const Text('Use remaining'),
                    ),
                  ),
              ],
            ),
            if (problem != null && row.cents >= 0 && _rowTouched(row)) ...[
              const SizedBox(height: 6),
              Text(
                problem,
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            if (row.link && row.payment != null) ..._partialNote(theme, row),
          ],
        ),
      ),
    );
  }

  /// What the unit's tenant still owes, per payment type, before this
  /// deposit: charges minus money and credits already applied. Payments this
  /// saved deposit created are left out (they are what we are editing), and
  /// so are the other rows on the sheet for the same unit and type.
  Map<String, int> _owedCents(_AllocRow row) {
    final unitId = row.unitId;
    if (unitId == null || !_paymentsLoaded) return {};
    final own = {
      for (final a in _linked?.allocations ?? const <PaymentAllocation>[])
        if (!a.isLinked) a.paymentId,
    };
    final net = <String, int>{};
    for (final p in _allPayments) {
      if (p.unitId != unitId || own.contains(p.paymentId)) continue;
      if (row.tenantId != null && p.tenantId != row.tenantId) continue;
      if (p.isDeleted) continue;
      final st = p.status.toLowerCase();
      if (st == 'void' || st == 'archived' || st == 'deleted') continue;
      // A rent credit (discount for work) pays down rent.
      final type = p.paymentType == 'Rent Credit' ? 'Rent' : p.paymentType;
      final c = (p.amount * 100).round();
      net[type] = (net[type] ?? 0) + (p.transactionType == 'debit' ? c : -c);
    }
    for (final r in _rows) {
      if (identical(r, row) || r.link || r.unitId != unitId) continue;
      final t = _typeOf(r);
      if (net.containsKey(t)) net[t] = net[t]! - r.cents;
    }
    net.removeWhere((_, v) => v <= 0);
    return net;
  }

  /// "Fill from what's owed": pick Rent, a late fee, the deposit ... and the
  /// type and amount are filled in, so the split needs no remembering.
  Widget _owedPicker(ThemeData theme, _AllocRow row) {
    if (row.unitId == null) return const SizedBox.shrink();
    if (!_paymentsLoaded) {
      return const Padding(
        padding: EdgeInsets.only(top: 12),
        child: Text('Loading what is owed…'),
      );
    }
    final owed = _owedCents(row);
    final others = _rows
        .where((r) => !identical(r, row))
        .fold<int>(0, (s, r) => s + r.cents);
    final left = _depositCents - others;
    final total = owed.values.fold<int>(0, (s, v) => s + v);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: DropdownButtonFormField<String?>(
        value: null,
        isExpanded: true,
        decoration: _deco('Fill from what is owed'),
        hint: Text(owed.isEmpty
            ? 'Nothing owed on this unit'
            : 'Total owed ${_money.format(total / 100)}'),
        items: [
          for (final e in owed.entries)
            DropdownMenuItem<String?>(
              value: e.key,
              child: Text(
                '${e.key} · ${_money.format(e.value / 100)} owed',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (left > 0)
            DropdownMenuItem<String?>(
              value: '__left',
              child: Text(
                'Rest of the deposit · ${_money.format(left / 100)}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: _saving
            ? null
            : (v) {
                if (v == null) return;
                setState(() {
                  if (v == '__left') {
                    row.amount.text = (left / 100).toStringAsFixed(2);
                    return;
                  }
                  row.type = v;
                  final due = owed[v] ?? 0;
                  // Never more than is left of the deposit.
                  final use = left > 0 && left < due ? left : due;
                  row.amount.text = (use / 100).toStringAsFixed(2);
                });
              },
      ),
    );
  }

  /// Hide "Choose a payment" style hints until the user has started on the
  /// row, so a fresh sheet isn't covered in errors.
  bool _rowTouched(_AllocRow row) =>
      row.paymentId != null ||
      row.propertyId != null ||
      row.unitId != null ||
      row.cents > 0 && row.cents != _depositCents;

  List<Widget> _partialNote(ThemeData theme, _AllocRow row) {
    final p = row.payment!;
    final open = p.amount - (_linkedTotals[p.paymentId] ?? 0) - row.cents / 100;
    if (open <= 0.005) return const [];
    return [
      const SizedBox(height: 6),
      Text(
        'Partial payment: ${_money.format(open)} stays open on this payment. '
        'The payment itself isn’t changed.',
        style: theme.textTheme.bodySmall
            ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    ];
  }

  Widget _linkField(ThemeData theme, AppSession session, _AllocRow row) {
    if (row.paymentId == null) {
      return SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _saving ? null : () => _choosePayment(row),
          icon: const Icon(Icons.search),
          label: Text(
            _paymentsLoading && !_paymentsLoaded
                ? 'Loading payments…'
                : 'Choose a payment',
          ),
        ),
      );
    }

    final p = row.payment;
    final unit = session.unitCache[row.unitId]?.name ?? 'Unit';
    final tenant = session.tenantCache[row.tenantId]?.name;
    final detail = p == null
        ? 'Linked payment'
        : '${_dateFmt.format(DateTime.fromMillisecondsSinceEpoch(p.effectiveDateEpoch, isUtc: true))}'
            ' · ${p.paymentType} · ${_money.format(p.amount)}';

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.primary),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.link, size: 18, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tenant == null ? unit : '$unit · $tenant',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(detail, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          TextButton(
            onPressed: _saving ? null : () => _choosePayment(row),
            child: const Text('Change'),
          ),
        ],
      ),
    );
  }

  Widget _createFields(ThemeData theme, AppSession session, _AllocRow row) {
    final properties = _properties(session);
    final units = row.propertyId == null
        ? <UnitModel>[]
        : _units(session, row.propertyId!);
    final tenants = _tenants(
      session,
      row.unitId,
      current: row.tenantId,
      extra: [
        for (final r in _rows)
          if (!identical(r, row)) r.tenantId,
      ],
    );

    final propertyValue = properties.any((p) => p.propertyId == row.propertyId)
        ? row.propertyId
        : null;
    final unitValue =
        units.any((u) => u.unitId == row.unitId) ? row.unitId : null;
    final tenantValue =
        tenants.any((t) => t.tenantId == row.tenantId) ? row.tenantId : null;

    return Column(
      children: [
        DropdownButtonFormField<String?>(
          value: propertyValue,
          isExpanded: true,
          decoration: _deco('Property'),
          items: [
            for (final p in properties)
              DropdownMenuItem<String?>(
                value: p.propertyId,
                child: Text(p.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: _saving ? null : (v) => _onRowPropertyChanged(row, v),
        ),
        if (propertyValue != null) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            value: unitValue,
            isExpanded: true,
            decoration: _deco('Unit'),
            items: [
              for (final u in units)
                DropdownMenuItem<String?>(
                  value: u.unitId,
                  child: Text(u.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _saving ? null : (v) => _onRowUnitChanged(row, v),
          ),
        ],
        if (unitValue != null) ...[
          const SizedBox(height: 12),
          if (tenants.isEmpty)
            Text(
              'This unit has no active tenant, so a payment can’t be recorded '
              'for it.',
              style: TextStyle(color: theme.colorScheme.error),
            )
          else
            DropdownButtonFormField<String?>(
              value: tenantValue,
              isExpanded: true,
              decoration: _deco('Tenant'),
              items: [
                for (final t in tenants)
                  DropdownMenuItem<String?>(
                    value: t.tenantId,
                    child: Text(t.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged:
                  _saving ? null : (v) => setState(() => row.tenantId = v),
            ),
        ],
      ],
    );
  }

  Widget _banner(IconData icon, String text, Color color) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontWeight: FontWeight.w600, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _PaymentCandidate {
  final PaymentModel payment;
  final int days; // days between the payment date and the bank date
  final double linkedAmount; // already covered by other bank deposits
  final double remaining; // payment amount minus linkedAmount
  final bool amountMatch; // what is open equals the amount to place
  final bool covers; // what is open is at least the amount to place
  const _PaymentCandidate({
    required this.payment,
    required this.days,
    required this.linkedAmount,
    required this.remaining,
    required this.amountMatch,
    required this.covers,
  });
}

/// Bottom sheet listing the payments around the bank date for one row.
class _PaymentPicker extends StatefulWidget {
  final List<_PaymentCandidate> Function(bool showAllTypes) candidates;
  final String typeLabel;
  final int windowDays;
  final int collapsedCount;
  final DateTime bankDate;
  final double target;
  final String? selectedId;
  final bool loading;
  final String? error;
  final VoidCallback onRetry;

  const _PaymentPicker({
    required this.candidates,
    required this.typeLabel,
    required this.windowDays,
    required this.collapsedCount,
    required this.bankDate,
    required this.target,
    required this.selectedId,
    required this.loading,
    required this.error,
    required this.onRetry,
  });

  @override
  State<_PaymentPicker> createState() => _PaymentPickerState();
}

class _PaymentPickerState extends State<_PaymentPicker> {
  final _money = NumberFormat.currency(symbol: '\$');
  final _dateFmt = DateFormat('MMM d, yyyy');
  bool _showAllTypes = false;
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final all = widget.loading || widget.error != null
        ? <_PaymentCandidate>[]
        : widget.candidates(_showAllTypes);
    final shown = _showAll ? all : all.take(widget.collapsedCount).toList();

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Choose a payment',
              style: theme.textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              '${_showAllTypes ? 'Payments' : '${widget.typeLabel} payments'} '
              'received within ${widget.windowDays} days of '
              '${_dateFmt.format(widget.bankDate)} with an open amount. A '
              'payment can be covered by several deposits (partial payments).',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Show all payment types'),
              value: _showAllTypes,
              onChanged: (v) => setState(() => _showAllTypes = v),
            ),
            if (widget.loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (widget.error != null)
              Row(
                children: [
                  Expanded(child: Text(widget.error!)),
                  TextButton(
                    onPressed: () {
                      widget.onRetry();
                      Navigator.pop(context);
                    },
                    child: const Text('Retry'),
                  ),
                ],
              )
            else if (shown.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'No payments to link in this range. Close this and use '
                  '“Create new” to make a payment from the deposit.',
                  style: theme.textTheme.bodyMedium,
                ),
              )
            else ...[
              for (final c in shown) _tile(theme, c),
              if (all.length > shown.length)
                TextButton(
                  onPressed: () => setState(() => _showAll = true),
                  child: Text('Show all ${all.length}'),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tag(_PaymentCandidate c) {
    final String text;
    final Color color;
    if (c.amountMatch) {
      text = 'Exact match';
      color = Colors.green.shade700;
    } else if (c.covers) {
      text = 'Partial · ${_money.format(widget.target)}';
      color = Colors.orange.shade800;
    } else {
      text = 'Covers ${_money.format(c.remaining)}';
      color = Colors.orange.shade800;
    }
    return Text(
      text,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
    );
  }

  Widget _tile(ThemeData theme, _PaymentCandidate c) {
    final session = context.read<AppSession>();
    final p = c.payment;
    final selected = p.paymentId == widget.selectedId;

    final unit = session.unitCache[p.unitId]?.name ?? 'Unit';
    final tenant = session.tenantCache[p.tenantId]?.name;
    final date = _dateFmt.format(
      DateTime.fromMillisecondsSinceEpoch(p.effectiveDateEpoch, isUtc: true),
    );
    final apart = c.days == 0 ? 'same day' : '${c.days}d apart';

    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: selected
              ? theme.colorScheme.primary
              : theme.colorScheme.outlineVariant,
          width: selected ? 2 : 1,
        ),
      ),
      child: ListTile(
        dense: true,
        onTap: () => Navigator.pop(context, c),
        leading: Icon(
          selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
          color: selected ? theme.colorScheme.primary : null,
        ),
        title: Text(
          tenant == null ? unit : '$unit · $tenant',
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          '$date · ${p.paymentType} · $apart'
          '${c.linkedAmount > 0 ? ' · ${_money.format(c.remaining)} open' : ''}',
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              _money.format(p.amount),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            _tag(c),
          ],
        ),
      ),
    );
  }
}

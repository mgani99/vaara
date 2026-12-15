import 'rent_credit_finance.dart';
import 'package:my_app/payments/service/ledger_sync.dart';
import 'package:my_app/finance/domain/finance_classification.dart';
import 'package:my_app/finance/model/transaction_repository.dart';
import 'package:my_app/payments/service/payment_service.dart';
import 'package:my_app/property/domain/balance_model.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/session/app_data.dart';

/// One slice of an income deposit: part of the money applied to one unit /
/// tenant, either by creating a payment or by linking an existing one.
class AllocationRequest {
  final String? propertyId;
  final String? unitId;
  final String? tenantId;

  /// The part of the deposit applied here.
  final double amount;

  /// When set, this existing payment is linked (its property / unit / tenant
  /// are used) instead of creating a new payment.
  final String? linkPaymentId;

  /// Rent, Security Deposit, Late Fee ... for a payment created here. null =
  /// the type that goes with the category. This is what lets one bank deposit
  /// pay rent AND a security deposit for the same tenant.
  final String? paymentType;

  const AllocationRequest({
    this.paymentType,
    required this.amount,
    this.propertyId,
    this.unitId,
    this.tenantId,
    this.linkPaymentId,
  });
}

/// One part of a split expense / debt / excluded transaction.
class SplitRequest {
  final FinanceBucket bucket; // expense, debt or excluded
  final String category;
  final String? subcategory;
  final String? propertyId;
  final String? unitId;
  final double amount;

  const SplitRequest({
    required this.bucket,
    required this.category,
    required this.amount,
    this.subcategory,
    this.propertyId,
    this.unitId,
  });
}

/// What the user picked in the categorize sheet.
class CategorizationRequest {
  final FinanceBucket bucket;
  final String category;
  final String? subcategory;

  /// Expense / debt: optional property / unit the cost belongs to.
  final String? propertyId;
  final String? unitId;

  /// Income only: one entry per unit / tenant the deposit is split over.
  /// Together they must add up to the whole deposit.
  final List<AllocationRequest> allocations;

  /// Expense / debt: split the transaction over several categories. Must
  /// add up to the whole bank amount. Empty = a single category.
  final List<SplitRequest> splits;

  const CategorizationRequest({
    required this.bucket,
    required this.category,
    this.subcategory,
    this.propertyId,
    this.unitId,
    this.allocations = const [],
    this.splits = const [],
  });
}

class TransactionCategorizationService {
  final AppSession session;
  final PaymentService payments;
  final TransactionRepository transactions;

  TransactionCategorizationService({
    required this.session,
    required this.payments,
    required this.transactions,
  });

  /// The payment types the Payment form offers. An income category with any
  /// other name (e.g. one you added yourself) is stored as "Other" so the
  /// payment can still be edited in the Payment form.
  static const paymentTypes = [
    'Rent',
    'Security Deposit',
    'Late Fee',
    'Utility',
    'Damage Fee',
    'Other',
  ];

  static String paymentTypeFor(String category) {
    final key = category.trim().toLowerCase();
    for (final type in paymentTypes) {
      if (type.toLowerCase() == key) return type;
    }
    return 'Other';
  }

  /// The payment type for one row: what the user chose, else the category's.
  static String _typeFor(CategorizationRequest req, AllocationRequest r) =>
      r.paymentType ?? paymentTypeFor(req.category);

  String get _orgId {
    final id = session.activeOrgId;
    if (id == null) throw StateError('No active organization selected.');
    return id;
  }

  // ------------------------------------------------------------
  // Categorize (new) or re-categorize (existing)
  // ------------------------------------------------------------
  Future<void> categorize(
    ClassifiedBankTransaction item,
    CategorizationRequest req,
  ) async {
    final units = <String?>{
      for (final a in item.categorizedAs?.allocations ?? const <PaymentAllocation>[])
        a.unitId,
      for (final r in req.allocations)
        r.unitId ?? session.paymentCache[r.linkPaymentId]?.unitId,
    };
    try {
      await _categorizeCore(item, req);
    } finally {
      await _refreshLedger(units, item.tx.date);
    }
  }

  /// A payment dated in an earlier month was added, changed or removed: ask
  /// the ledger service to rebuild those units' balances now (the nightly job
  /// would catch it by morning). Never throws.
  Future<void> _refreshLedger(Iterable<String?> unitIds, DateTime day) async {
    final epoch = DateTime.utc(day.year, day.month, day.day, 12).millisecondsSinceEpoch;
    for (final u in unitIds.whereType<String>().toSet()) {
      await LedgerSync.afterPaymentChange(session, unitId: u, epochs: [epoch]);
    }
  }

  Future<void> _categorizeCore(
    ClassifiedBankTransaction item,
    CategorizationRequest req,
  ) async {
    final orgId = _orgId;
    final tx = item.tx;
    final linked = item.categorizedAs;
    final isIncome = req.bucket == FinanceBucket.income;

    // ---- Split (expense / debt over several categories) ----
    final splitRows = isIncome ? const <SplitRequest>[] : req.splits;
    if (splitRows.isNotEmpty) {
      final depositCents = _cents(tx.amount.abs());
      if (splitRows.any((r) => r.bucket == FinanceBucket.income)) {
        throw StateError(
          'A split part can only be an expense, debt or excluded.');
      }
      if (splitRows.any((r) => r.category.trim().isEmpty)) {
        throw StateError('Every part needs a category.');
      }
      if (splitRows.any((r) => _cents(r.amount) <= 0)) {
        throw StateError('Every part needs an amount greater than zero.');
      }
      final total = splitRows.fold<int>(0, (sum, r) => sum + _cents(r.amount));
      if (total != depositCents) {
        final diff = (depositCents - total) / 100;
        throw StateError(
          diff > 0
              ? '\$${diff.toStringAsFixed(2)} of the amount is not '
                  'assigned to a part yet.'
              : 'The parts add up to \$${(-diff).toStringAsFixed(2)} more '
                  'than the transaction.',
        );
      }
    }

    // One part is just a normal categorization; several are stored as a
    // split. A split record carries the bucket of its largest part.
    var recordBucket = req.bucket.key;
    var recordCategory = req.category;
    var recordSubcategory = req.subcategory;
    var recordPropertyId = req.propertyId;
    var recordUnitId = req.unitId;
    var savedSplits = const <TransactionSplit>[];

    if (splitRows.length == 1) {
      final only = splitRows.first;
      recordBucket = only.bucket.key;
      recordCategory = only.category;
      recordSubcategory = only.subcategory;
      recordPropertyId = only.propertyId;
      recordUnitId = only.unitId;
    } else if (splitRows.length > 1) {
      final largest = splitRows.reduce(
        (a, b) => _cents(b.amount) > _cents(a.amount) ? b : a,
      );
      recordBucket = largest.bucket.key;
      recordCategory = 'Split';
      recordSubcategory = null;
      recordPropertyId = null;
      recordUnitId = null;
      savedSplits = [
        for (final r in splitRows)
          TransactionSplit(
            bucket: r.bucket.key,
            category: r.category,
            subcategory: r.subcategory,
            propertyId: r.propertyId,
            unitId: r.unitId,
            amount: r.amount,
          ),
      ];
    }

    // Payments we created from this bank transaction earlier. They may be
    // reused or removed; payments the user linked are never deleted by us.
    final prevCreated = <String, PaymentAllocation>{
      for (final a in linked?.allocations ?? const <PaymentAllocation>[])
        if (!a.isLinked) a.paymentId: a,
    };

    final newAllocations = <PaymentAllocation>[];
    final newlyCreatedIds = <String>[];

    if (isIncome) {
      final rows = req.allocations;
      if (rows.isEmpty) {
        throw StateError('Add at least one unit for this deposit.');
      }

      // The deposit must be fully accounted for.
      final deposit = _cents(tx.amount.abs());
      final allocated = rows.fold<int>(0, (sum, r) => sum + _cents(r.amount));
      if (rows.any((r) => _cents(r.amount) <= 0)) {
        throw StateError('Every unit needs an amount greater than zero.');
      }
      if (rows.any((r) =>
          r.paymentType != null && !paymentTypes.contains(r.paymentType))) {
        throw StateError('Unknown payment type.');
      }
      if (allocated != deposit) {
        final diff = (deposit - allocated) / 100;
        throw StateError(
          diff > 0
              ? '\$${diff.toStringAsFixed(2)} of the deposit is not '
                  'allocated yet.'
              : 'The units add up to \$${(-diff).toStringAsFixed(2)} more '
                  'than the deposit.',
        );
      }

      final linkIds = [
        for (final r in rows)
          if (r.linkPaymentId != null) r.linkPaymentId!,
      ];
      if (linkIds.toSet().length != linkIds.length) {
        throw StateError('The same payment is linked more than once.');
      }

      // How much of each payment other deposits already cover.
      final all = await transactions.getAllTransactions(orgId: orgId);
      double coveredByOthers(String paymentId) {
        var sum = 0.0;
        for (final t in all) {
          if (t.id == linked?.id) continue;
          for (final a in t.allocations) {
            if (a.paymentId == paymentId) sum += a.amount;
          }
        }
        return sum;
      }

      // Created payments we can update in place instead of recreating.
      final reusable = Map<String, PaymentAllocation>.of(prevCreated);

      try {
        for (final r in rows) {
          final linkId = r.linkPaymentId;

          if (linkId != null) {
            // ---- Link an existing payment (partial amounts allowed) ----
            final target =
                await payments.paymentRepo.getPaymentById(orgId, linkId);
            if (target == null) {
              throw StateError('A payment you linked no longer exists.');
            }
            final remaining = target.amount - coveredByOthers(target.paymentId);
            if (_cents(r.amount) > _cents(remaining < 0 ? 0 : remaining)) {
              throw StateError(
                '\$${r.amount.toStringAsFixed(2)} is more than the '
                '\$${(remaining < 0 ? 0 : remaining).toStringAsFixed(2)} '
                'still open on a linked payment.',
              );
            }
            newAllocations.add(PaymentAllocation(
              paymentId: target.paymentId,
              origin: 'linked',
              propertyId: target.propertyId,
              unitId: target.unitId,
              tenantId: target.tenantId,
              amount: r.amount,
            ));
          } else {
            // ---- Create (or update our own) payment ----
            if (r.propertyId == null ||
                r.unitId == null ||
                r.tenantId == null) {
              throw StateError('Every row needs a property, unit and tenant.');
            }

            // Reuse one of our earlier payments for the same unit AND the
            // same type (rent and a deposit for one tenant are two payments).
            final wantType = _typeFor(req, r);
            String? reuseId;
            for (final e in reusable.entries) {
              if (e.value.unitId == r.unitId &&
                  e.value.propertyId == r.propertyId) {
                final old = await payments.paymentRepo
                    .getPaymentById(orgId, e.key);
                if (old != null && old.paymentType == wantType) {
                  reuseId = e.key;
                  break;
                }
              }
            }
            if (reuseId != null) reusable.remove(reuseId);

            final result = await _savePayment(
              item,
              req,
              r,
              existingPaymentId: reuseId,
            );
            if (result.created) newlyCreatedIds.add(result.paymentId);
            newAllocations.add(PaymentAllocation(
              paymentId: result.paymentId,
              origin: 'created',
              propertyId: r.propertyId,
              unitId: r.unitId,
              tenantId: r.tenantId,
              amount: r.amount,
            ));
          }
        }
      } catch (_) {
        // Undo what this attempt created (never touch linked payments).
        for (final id in newlyCreatedIds) {
          await _removePaymentById(id);
        }
        rethrow;
      }
    }

    // Single allocation: mirror it on the transaction like older records.
    final single = newAllocations.length == 1 ? newAllocations.first : null;
    final propertyId = isIncome ? single?.propertyId : recordPropertyId;
    final unitId = isIncome ? single?.unitId : recordUnitId;
    final tenantId = isIncome ? single?.tenantId : null;

    try {
      if (linked == null) {
        await transactions.createTransaction(
          orgId: orgId,
          amount: tx.amount.abs(),
          transactionDate: tx.date,
          bucket: recordBucket,
          category: recordCategory,
          subcategory: recordSubcategory,
          source: TransactionSource.plaid,
          sourceTransactionId: tx.transactionId,
          createdBy: session.user?.userId.toString() ?? '',
          propertyId: propertyId,
          unitId: unitId,
          tenantId: tenantId,
          paymentId: single?.paymentId,
          paymentOrigin: single?.origin,
          allocations: newAllocations,
          splits: savedSplits,
        );
      } else {
        await transactions.updateCategorization(
          orgId: orgId,
          transactionId: linked.id,
          bucket: recordBucket,
          category: recordCategory,
          subcategory: recordSubcategory,
          propertyId: propertyId,
          unitId: unitId,
          tenantId: tenantId,
          paymentId: single?.paymentId,
          paymentOrigin: single?.origin,
          allocations: newAllocations,
          splits: savedSplits,
        );
      }
    } catch (_) {
      for (final id in newlyCreatedIds) {
        await _removePaymentById(id);
      }
      rethrow;
    }

    // Saved. Payments we created earlier and no longer use can go now.
    final keep = {for (final a in newAllocations) a.paymentId};
    await _removeObsolete(
      prevCreated.keys.where((id) => !keep.contains(id)),
      exceptTransactionId: linked?.id,
    );
  }

  // ------------------------------------------------------------
  // Back to uncategorized (removes payments we created; keeps linked ones)
  // ------------------------------------------------------------
  Future<void> removeCategorization(ClassifiedBankTransaction item) async {
    final linked = item.categorizedAs;
    if (linked == null) return;
    try {
      await _removeCategorizationCore(item, linked);
    } finally {
      await _refreshLedger([for (final a in linked.allocations) a.unitId], item.tx.date);
    }
  }

  Future<void> _removeCategorizationCore(
      ClassifiedBankTransaction item, ReappTransaction linked) async {
    final created = [
      for (final a in linked.allocations)
        if (!a.isLinked) a.paymentId,
    ];

    await transactions.deleteTransaction(
      orgId: _orgId,
      transactionId: linked.id,
    );

    // Only payments we created are removed; linked ones stay in Payments.
    await _removeObsolete(created, exceptTransactionId: linked.id);
  }

  /// Deletes a saved categorization that no longer matches a bank
  /// transaction. Payments created from it are removed too (linked ones stay).
  Future<void> removeRecord(ReappTransaction record) async {
    try {
      await _removeRecordCore(record);
    } finally {
      await _refreshLedger(
          [for (final a in record.allocations) a.unitId], record.transactionDate);
    }
  }

  Future<void> _removeRecordCore(ReappTransaction record) async {
    final created = [
      for (final a in record.allocations)
        if (!a.isLinked) a.paymentId,
    ];
    await transactions.deleteTransaction(
      orgId: _orgId,
      transactionId: record.id,
    );
    await _removeObsolete(created, exceptTransactionId: record.id);
  }

  // ------------------------------------------------------------
  // Cash income / expense (typed in; never matched to a bank transaction)
  // ------------------------------------------------------------
  /// Saves a cash entry as a manual record. Cash rent with a unit also
  /// creates a received-money payment, so the rent tracker shows it paid.
  Future<String?> saveCash({
    required bool isIncome,
    required double amount,
    required DateTime date,
    required String category,
    String? subcategory,
    String? propertyId,
    String? unitId,
    String? tenantId,
    String? note,
  }) async {
    final orgId = _orgId;
    if (amount <= 0) throw StateError('Enter an amount above zero.');
    final day = DateTime(date.year, date.month, date.day);
    final desc = (note ?? '').trim();

    var allocations = <PaymentAllocation>[];
    String? createdId;

    // The tenant ledger lists a unit's payments by tenant, so a payment with
    // no tenant would move the balance but never show up there. When none was
    // picked, use the lease holder of the unit's current lease.
    if (isIncome && unitId != null && (tenantId == null || tenantId.isEmpty)) {
      final unit = session.unitCache[unitId];
      final lease =
          unit == null ? null : session.currentLeaseCache[unit.currentLeaseId];
      if (lease != null && lease.tenantIds.isNotEmpty) {
        tenantId = lease.tenantIds.first;
      }
    }

    if (isIncome && unitId != null && propertyId != null) {
      final type = paymentTypeFor(category);
      final effective = DateTime.utc(day.year, day.month, day.day, 12)
          .millisecondsSinceEpoch;
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      final payment = PaymentModel(
        paymentId: now.toString(),
        orgId: orgId,
        propertyId: propertyId,
        unitId: unitId,
        tenantId: tenantId,
        transactionType: 'credit',
        paymentType: type,
        amount: amount,
        effectiveDateEpoch: effective,
        actualDateEpoch: effective,
        recordedAtEpoch: now,
        isSystemGenerated: false,
        note: 'Cash${desc.isEmpty ? '' : ': $desc'}',
        status: 'active',
        validFromEpoch: now,
      );
      createdId = await payments.addPayment(payment);
      session.updatePaymentInCache(payment.copyWith(paymentId: createdId));
      await _refreshLedger([unitId], day);
      allocations = [
        PaymentAllocation(
          paymentId: createdId,
          origin: 'created',
          propertyId: propertyId,
          unitId: unitId,
          tenantId: tenantId,
          amount: amount,
        ),
      ];
    }

    try {
      return await transactions.createTransaction(
        orgId: orgId,
        amount: amount,
        transactionDate: day,
        bucket: isIncome ? 'income' : 'expense',
        category: category,
        subcategory: subcategory,
        source: TransactionSource.manual,
        createdBy: session.user?.userId.toString() ?? '',
        propertyId: propertyId,
        unitId: unitId,
        tenantId: isIncome ? tenantId : null,
        paymentId: createdId,
        paymentOrigin: createdId == null ? null : 'created',
        allocations: allocations,
        note: desc.isEmpty ? null : desc,
        isCash: true,
      );
    } catch (_) {
      if (createdId != null) await _removePaymentById(createdId);
      rethrow;
    }
  }

  // ------------------------------------------------------------
  // Deleting a payment from the Payments side
  // ------------------------------------------------------------
  /// What a payment is tied to in Finance, for the delete confirmation.
  Future<PaymentLinkInfo> linkInfoForPayment(PaymentModel p) async {
    final all = await transactions.getAllTransactions(orgId: _orgId);
    for (final t in all) {
      final ids = {for (final a in t.allocations) a.paymentId};
      if (t.paymentId != null) ids.add(t.paymentId!);
      if (!ids.contains(p.paymentId)) continue;
      return PaymentLinkInfo(
        record: t,
        isCash: t.isCash,
        isBank: !t.isCash && (t.sourceTransactionId ?? '').isNotEmpty,
        partOfSplit: ids.length > 1,
      );
    }
    return const PaymentLinkInfo();
  }

  /// Deletes a payment and everything Finance holds for it:
  ///  - the payment is archived and its amount comes out of the unit balance;
  ///  - the Finance record that used it is removed. For a bank transaction
  ///    that puts it back to "uncategorized" (the bank line itself is never
  ///    deleted); for a cash entry the manual record simply goes.
  /// A deposit split over several payments is refused: undo the
  /// categorization in Finance instead.
  Future<void> deletePaymentEverywhere(PaymentModel p) async {
    try {
      await _deletePaymentCore(p);
    } finally {
      await _refreshLedger(
          [p.unitId],
          DateTime.fromMillisecondsSinceEpoch(p.effectiveDateEpoch, isUtc: true));
    }
  }

  Future<void> _deletePaymentCore(PaymentModel p) async {
    final info = await linkInfoForPayment(p);
    if (info.partOfSplit) {
      throw StateError('This payment is one part of a split bank deposit. '
          'Undo the categorization in Finance instead.');
    }
    final record = info.record;
    if (record != null) {
      await transactions.deleteTransaction(
        orgId: _orgId,
        transactionId: record.id,
      );
    }
    // Always clear the credit's Finance pair (ids are per payment, so this is
    // harmless when there is none), even if the payment was edited away from
    // a credit earlier.
    final rc = RentCreditFinance(_orgId, '');
    if (p.paymentType == 'Rent Credit') {
      await rc.remove(p);
    } else {
      await rc.removeEntries(p.paymentId);
    }
    await _removePayment(p);
  }

  /// Marks an existing received-money payment as cash: creates a cash record
  /// that links to it, so it stops showing as "not on the bank".
  Future<void> markPaymentAsCash(PaymentModel p) async {
    final d = DateTime.fromMillisecondsSinceEpoch(p.effectiveDateEpoch,
        isUtc: true);
    await transactions.createTransaction(
      orgId: _orgId,
      amount: p.amount,
      transactionDate: DateTime(d.year, d.month, d.day),
      bucket: 'income',
      category: p.paymentType,
      source: TransactionSource.manual,
      createdBy: session.user?.userId.toString() ?? '',
      propertyId: p.propertyId,
      unitId: p.unitId,
      tenantId: p.tenantId,
      paymentId: p.paymentId,
      paymentOrigin: 'linked',
      allocations: [
        PaymentAllocation(
          paymentId: p.paymentId,
          origin: 'linked', // deleting the record never deletes the payment
          propertyId: p.propertyId,
          unitId: p.unitId,
          tenantId: p.tenantId,
          amount: p.amount,
        ),
      ],
      note: 'Marked as cash',
      isCash: true,
    );
  }

  // ------------------------------------------------------------
  // Repair: bank deposits an earlier version saved as charges
  // ------------------------------------------------------------
  /// Payments this app created from a bank deposit but stored as charges
  /// ('debit'). Found through the allocations of bank-categorized records.
  Future<List<PaymentModel>> findDepositsSavedAsCharges() async {
    final orgId = _orgId;
    final all = await transactions.getAllTransactions(orgId: orgId);
    final ids = <String>{
      for (final t in all)
        if (t.source == TransactionSource.plaid)
          for (final a in t.allocations)
            if (!a.isLinked) a.paymentId,
    };
    final result = <PaymentModel>[];
    for (final id in ids) {
      final p = await payments.paymentRepo.getPaymentById(orgId, id);
      if (p == null || p.isDeleted || p.status != 'active') continue;
      if (p.transactionType == 'debit') result.add(p);
    }
    return result;
  }

  /// Flips them to 'credit'. The balance is untouched: PaymentService adds
  /// the amount to "paid" for either type, and oldAmount == amount here.
  Future<int> repairDepositsSavedAsCharges() async {
    final list = await findDepositsSavedAsCharges();
    for (final p in list) {
      final fixed = p.copyWith(transactionType: 'credit');
      await payments.updatePayment(fixed, oldAmount: p.amount);
      session.updatePaymentInCache(fixed);
    }
    return list.length;
  }

  // ------------------------------------------------------------
  // Repair: deposits linked to a charge instead of the tenant's payment
  // ------------------------------------------------------------
  /// Bank deposits whose linked "payment" is a charge (or is gone) and the
  /// tenant payment that should be linked instead: same unit, same amount,
  /// closest date within [maxDays] of the bank date, not used by another
  /// deposit. [match] is null when nothing fits (left alone).
  Future<List<RelinkProposal>> findLinksToCharges({int maxDays = 10}) async {
    final orgId = _orgId;
    final records = await transactions.getAllTransactions(orgId: orgId);
    final all = await payments.getAllPayments(orgId);
    final byId = {for (final p in all) p.paymentId: p};

    bool live(PaymentModel p) =>
        p.status == 'active' && !p.isDeleted;

    // Tenant payments already tied to a bank deposit or a cash entry.
    final used = <String>{
      for (final r in records)
        for (final a in r.allocations)
          if (byId[a.paymentId]?.transactionType == 'credit') a.paymentId,
    };

    final deposits = records
        .where((r) =>
            r.source == TransactionSource.plaid && r.allocations.isNotEmpty)
        .toList()
      ..sort((a, b) => a.transactionDate.compareTo(b.transactionDate));

    int daysApart(int epochMs, DateTime d) {
      final a = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true);
      final day = DateTime.utc(a.year, a.month, a.day);
      return day.difference(DateTime.utc(d.year, d.month, d.day)).inDays.abs();
    }

    final result = <RelinkProposal>[];
    for (final r in deposits) {
      for (var i = 0; i < r.allocations.length; i++) {
        final a = r.allocations[i];
        if (!a.isLinked) continue;
        final linked = byId[a.paymentId];
        final badLink = linked == null ||
            !live(linked) ||
            (linked.transactionType == 'debit' && !_isBankDeposit(linked));
        if (!badLink) continue;

        PaymentModel? best;
        var bestDays = maxDays + 1;
        for (final p in all) {
          if (p.transactionType != 'credit' || !live(p)) continue;
          if (p.paymentType == 'Rent Credit') continue;
          if (used.contains(p.paymentId)) continue;
          if (p.unitId != a.unitId) continue;
          if ((p.amount - a.amount).abs() > 0.005) continue;
          var d = daysApart(p.effectiveDateEpoch, r.transactionDate);
          if (p.actualDateEpoch > 0) {
            final d2 = daysApart(p.actualDateEpoch, r.transactionDate);
            if (d2 < d) d = d2;
          }
          if (d <= maxDays && d < bestDays) {
            best = p;
            bestDays = d;
          }
        }
        if (best != null) used.add(best.paymentId);
        result.add(RelinkProposal(r, i, a, linked, best));
      }
    }
    return result;
  }

  static bool _isBankDeposit(PaymentModel p) => p.note.startsWith('Bank deposit');

  /// Points each proposal's deposit at the matching tenant payment.
  /// Proposals without a match are skipped. Returns how many were changed.
  Future<int> applyRelinks(List<RelinkProposal> proposals) async {
    final byRecord = <String, List<RelinkProposal>>{};
    for (final p in proposals) {
      if (p.match == null) continue;
      (byRecord[p.record.id] ??= []).add(p);
    }
    var changed = 0;
    for (final list in byRecord.values) {
      final r = list.first.record;
      final allocs = [...r.allocations];
      for (final p in list) {
        final m = p.match!;
        allocs[p.index] = PaymentAllocation(
          paymentId: m.paymentId,
          origin: 'linked',
          propertyId: m.propertyId ?? p.alloc.propertyId,
          unitId: m.unitId ?? p.alloc.unitId,
          tenantId: m.tenantId ?? p.alloc.tenantId,
          amount: p.alloc.amount,
        );
        changed++;
      }
      final single = allocs.length == 1 ? allocs.first : null;
      await transactions.updateCategorization(
        orgId: _orgId,
        transactionId: r.id,
        bucket: r.bucket,
        category: r.category,
        subcategory: r.subcategory,
        propertyId: single?.propertyId ?? r.propertyId,
        unitId: single?.unitId ?? r.unitId,
        tenantId: single?.tenantId ?? r.tenantId,
        paymentId: single?.paymentId,
        paymentOrigin: single?.origin,
        allocations: allocs,
        splits: r.splits,
      );
    }
    return changed;
  }

  static int _cents(double v) => (v * 100).round();

  /// Removes payments we created, unless another bank transaction was linked
  /// to them in the meantime.
  Future<void> _removeObsolete(
    Iterable<String> paymentIds, {
    String? exceptTransactionId,
  }) async {
    final ids = paymentIds.toList();
    if (ids.isEmpty) return;

    final all = await transactions.getAllTransactions(orgId: _orgId);
    final stillUsed = <String>{
      for (final t in all)
        if (t.id != exceptTransactionId)
          for (final a in t.allocations) a.paymentId,
    };
    for (final id in ids) {
      if (stillUsed.contains(id)) continue;
      await _removePaymentById(id);
    }
  }

  // ------------------------------------------------------------
  // Payments (orgs/{orgId}/Payments)
  // debit = a charge to the tenant, credit = money received (the same
  // convention the Payments pages and the rent job use).
  // ------------------------------------------------------------
  Future<({String paymentId, bool created})> _savePayment(
    ClassifiedBankTransaction item,
    CategorizationRequest req,
    AllocationRequest alloc, {
    String? existingPaymentId,
  }) async {
    final orgId = _orgId;
    final tx = item.tx;

    final type = _typeFor(req, alloc);
    // The bank's own description (e.g. "Zelle payment from J DOE 1234"), so
    // the payment carries what the bank printed. The merchant name is only a
    // fallback. Keep the "Bank deposit" prefix: other code recognises it.
    final label = tx.name.trim().isNotEmpty ? tx.name.trim() : tx.merchantName;
    final note = 'Bank deposit: $label'
        '${type != req.category ? ' (${req.category})' : ''}';

    // Noon UTC on the bank date, so the month is the same in every timezone.
    final effective = DateTime.utc(tx.date.year, tx.date.month, tx.date.day, 12)
        .millisecondsSinceEpoch;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;

    PaymentModel? existing;
    if (existingPaymentId != null) {
      existing = await payments.paymentRepo
          .getPaymentById(orgId, existingPaymentId);
    }

    // Same unit: update the payment in place (the service adjusts the
    // balance by the change in amount).
    if (existing != null &&
        existing.unitId == alloc.unitId &&
        existing.propertyId == alloc.propertyId) {
      final updated = existing.copyWith(
        transactionType: 'credit', // heals rows saved as a charge earlier
        paymentType: type,
        tenantId: alloc.tenantId,
        amount: alloc.amount,
        note: note,
        recordedAtEpoch: now,
      );
      await payments.updatePayment(updated, oldAmount: existing.amount);
      session.updatePaymentInCache(updated);
      return (paymentId: existing.paymentId, created: false);
    }

    // Different unit: take the old payment out of the old unit's balance.
    if (existing != null) {
      await _removePayment(existing);
    }

    final payment = PaymentModel(
      paymentId: now.toString(), // replaced by the generated key below
      orgId: orgId,
      propertyId: alloc.propertyId,
      unitId: alloc.unitId,
      tenantId: alloc.tenantId,
      transactionType: 'credit',
      paymentType: type,
      amount: alloc.amount,
      effectiveDateEpoch: effective,
      actualDateEpoch: effective,
      recordedAtEpoch: now,
      isSystemGenerated: false,
      note: note,
      status: 'active',
      validFromEpoch: now,
    );

    final id = await payments.addPayment(payment);
    session.updatePaymentInCache(payment.copyWith(paymentId: id));
    return (paymentId: id, created: true);
  }

  Future<void> _removePaymentById(String paymentId) async {
    final payment =
        await payments.paymentRepo.getPaymentById(_orgId, paymentId);
    if (payment == null) return; // already gone
    await _removePayment(payment);
  }

  /// Archives the payment (its amount stays on the archived record) and
  /// takes the amount back out of the unit's balance for that month.
  /// Uses only PaymentService members that already exist (paymentRepo,
  /// balanceRepo), so no change to PaymentService is needed.
  Future<void> _removePayment(PaymentModel payment) async {
    await payments.paymentRepo.deletePayment(payment.orgId, payment.paymentId);

    final unitId = payment.unitId;
    final propertyId = payment.propertyId;
    if (unitId != null && propertyId != null) {
      // Same period format PaymentService._updateBalance writes (YYYY-MM).
      final d = DateTime.fromMillisecondsSinceEpoch(payment.effectiveDateEpoch);
      final period = '${d.year}-${d.month.toString().padLeft(2, '0')}';

      final existing =
          await payments.balanceRepo.getBalance(payment.orgId, period, unitId);
      if (existing != null) {
        final newPaid = existing.totalPaid - payment.amount;
        await payments.balanceRepo.updateBalance(
          BalanceModel(
            unitId: unitId,
            propertyId: propertyId,
            orgId: payment.orgId,
            totalPaid: newPaid < 0 ? 0 : newPaid,
            totalDue: existing.totalDue,
            period: period,
          ),
        );
      }
    }

    session.paymentCache.remove(payment.paymentId);
    session.noifyListeners();
  }
}

/// One bank-deposit allocation that is linked to a charge, plus the tenant
/// payment it should be linked to ([match], or null when none fits).
class RelinkProposal {
  final ReappTransaction record;
  final int index;
  final PaymentAllocation alloc;
  final PaymentModel? current;
  final PaymentModel? match;
  const RelinkProposal(
      this.record, this.index, this.alloc, this.current, this.match);
}


/// What a payment is linked to in Finance.
class PaymentLinkInfo {
  final ReappTransaction? record;
  final bool isCash;
  final bool isBank;
  final bool partOfSplit;
  const PaymentLinkInfo({
    this.record,
    this.isCash = false,
    this.isBank = false,
    this.partOfSplit = false,
  });

  bool get hasRecord => record != null;
}

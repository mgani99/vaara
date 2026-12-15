import 'package:firebase_database/firebase_database.dart';
import '../../property/domain/property_model.dart';

class TransactionRepository {
  final DatabaseReference db =
  FirebaseDatabase.instance.ref();

  String _path(String orgId) =>
      'orgs/$orgId/financial/transactions';

  // ==========================================================
  // CREATE
  // ==========================================================

  Future<void> saveTransaction({
    required String orgId,
    required ReappTransaction transaction,
  }) async {
    await db
        .child(
      '${_path(orgId)}/${transaction.id}',
    )
        .set(
      transaction.toMap(),
    );
  }

  Future<String> createTransaction({
    required String orgId,
    required double amount,
    required DateTime transactionDate,
    required String bucket, // income | expense | debt
    required String category, // e.g. Rent, Maintenance
    required TransactionSource source,
    required String createdBy,
    String? subcategory,
    String? paymentId,
    String? paymentOrigin,
    List<PaymentAllocation> allocations = const [],
    List<TransactionSplit> splits = const [],
    String? sourceTransactionId,
    String? propertyId,
    String? unitId,
    String? tenantId,
    String? note,
    bool isCash = false,
    String? issueId,
  }) async {
    final ref = db.child(_path(orgId)).push();

    final id = ref.key!;

    final transaction = ReappTransaction(
      id: id,
      amount: amount,
      transactionDate: transactionDate,
      bucket: bucket,
      category: category,
      subcategory: subcategory,
      paymentId: paymentId,
      paymentOrigin: paymentOrigin,
      allocations: allocations,
      splits: splits,
      source: source,
      sourceTransactionId: sourceTransactionId,
      propertyId: propertyId,
      unitId: unitId,
      tenantId: tenantId,
      createdAt: DateTime.now(),
      createdBy: createdBy,
      note: note,
      isCash: isCash,
      issueId: issueId,
    );

    await ref.set(
      transaction.toMap(),
    );

    return id;
  }

  // ==========================================================
  // REPAIR LINKS
  // ==========================================================

  /// Every entry tied to one repair job (the auto entry and any cash / bank
  /// entries a person linked).
  Future<List<ReappTransaction>> forIssue({
    required String orgId,
    required String issueId,
  }) async {
    final snap = await db
        .child(_path(orgId))
        .orderByChild('issueId')
        .equalTo(issueId)
        .get();
    if (!snap.exists) return [];
    return [
      for (final c in snap.children)
        if (c.value is Map)
          ReappTransaction.fromMap(Map<String, dynamic>.from(c.value as Map)),
    ];
  }

  /// Points an entry at a repair job (null removes the link).
  Future<void> setIssueId({
    required String orgId,
    required String transactionId,
    required String? issueId,
    String? kind,
  }) =>
      db
          .child('${_path(orgId)}/$transactionId')
          .update({'issueId': issueId, 'repairKind': issueId == null ? null : kind});

  /// Live list of entries dated in [from, to).
  Stream<List<ReappTransaction>> watchRange({
    required String orgId,
    required DateTime from,
    required DateTime to,
  }) {
    return db
        .child(_path(orgId))
        .orderByChild('transactionDate')
        .startAt(from.toIso8601String())
        .endAt(to.subtract(const Duration(milliseconds: 1)).toIso8601String())
        .onValue
        .map((e) {
      final v = e.snapshot.value;
      final out = <ReappTransaction>[];
      if (v is Map) {
        for (final m in v.values) {
          if (m is Map) {
            try {
              out.add(ReappTransaction.fromMap(Map<String, dynamic>.from(m)));
            } catch (_) {}
          }
        }
      }
      return out;
    });
  }

  // ==========================================================
  // READ
  // ==========================================================

  Future<ReappTransaction?> getTransaction({
    required String orgId,
    required String transactionId,
  }) async {
    final snapshot = await db
        .child(
      '${_path(orgId)}/$transactionId',
    )
        .get();

    if (!snapshot.exists) {
      return null;
    }

    return ReappTransaction.fromMap(
      Map<String, dynamic>.from(
        snapshot.value as Map,
      ),
    );
  }

  Future<List<ReappTransaction>>
  getAllTransactions({
    required String orgId,
  }) async {
    final snapshot = await db
        .child(
      _path(orgId),
    )
        .get();

    if (!snapshot.exists) {
      return [];
    }

    final results =
    <ReappTransaction>[];

    for (final child
    in snapshot.children) {
      results.add(
        ReappTransaction.fromMap(
          Map<String, dynamic>.from(
            child.value as Map,
          ),
        ),
      );
    }

    results.sort(
          (a, b) =>
          b.transactionDate.compareTo(
            a.transactionDate,
          ),
    );

    return results;
  }

  /// Records dated from [from] to [to] (inclusive). Uses a range query on
  /// `transactionDate`, so only that slice is downloaded, not the whole
  /// history. Needs `".indexOn": ["transactionDate"]` on this node in the
  /// database rules (see database.rules.snippet.json).
  Future<List<ReappTransaction>> getTransactionsInRange({
    required String orgId,
    required DateTime from,
    required DateTime to,
  }) async {
    final snapshot = await db
        .child(_path(orgId))
        .orderByChild('transactionDate')
        .startAt(from.toIso8601String())
        .endAt(to.toIso8601String())
        .get();

    if (!snapshot.exists) return [];

    final results = <ReappTransaction>[];
    for (final child in snapshot.children) {
      final value = child.value;
      if (value is! Map) continue;
      results.add(
        ReappTransaction.fromMap(Map<String, dynamic>.from(value)),
      );
    }

    results.sort((a, b) => b.transactionDate.compareTo(a.transactionDate));
    return results;
  }

  Future<List<ReappTransaction>>
  getTransactionsForMonth({
    required String orgId,
    required DateTime month,
  }) async {
    final all = await getTransactionsInRange(
      orgId: orgId,
      from: DateTime(month.year, month.month, 1),
      to: DateTime(month.year, month.month + 1, 1)
          .subtract(const Duration(milliseconds: 1)),
    );

    return all.where((tx) {
      return tx.transactionDate.year ==
          month.year &&
          tx.transactionDate.month ==
              month.month;
    }).toList();
  }

  Future<List<ReappTransaction>>
  getTransactionsByCategory({
    required String orgId,
    required String category,
    required DateTime month,
  }) async {
    final monthly =
    await getTransactionsForMonth(
      orgId: orgId,
      month: month,
    );

    return monthly.where((tx) {
      return tx.category
          .toLowerCase() ==
          category.toLowerCase();
    }).toList();
  }

  Future<List<ReappTransaction>>
  getTransactionsBySource({
    required String orgId,
    required TransactionSource source,
    required DateTime month,
  }) async {
    final monthly =
    await getTransactionsForMonth(
      orgId: orgId,
      month: month,
    );

    return monthly.where((tx) {
      return tx.source == source;
    }).toList();
  }

  Future<ReappTransaction?>
  getByPlaidTransactionId({
    required String orgId,
    required String plaidTransactionId,
  }) async {
    final transactions =
    await getAllTransactions(
      orgId: orgId,
    );

    try {
      return transactions.firstWhere(
            (tx) =>
        tx.source == TransactionSource.plaid &&
            tx.sourceTransactionId ==
                plaidTransactionId,
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool>
  isPlaidTransactionCategorized({
    required String orgId,
    required String plaidTransactionId,
  }) async {
    final tx =
    await getByPlaidTransactionId(
      orgId: orgId,
      plaidTransactionId:
      plaidTransactionId,
    );

    return tx != null;
  }

  Future<List<ReappTransaction>>
  getTransactionsByBucket({
    required String orgId,
    required String bucket,
    required DateTime month,
  }) async {
    final monthly =
    await getTransactionsForMonth(
      orgId: orgId,
      month: month,
    );

    return monthly.where((tx) {
      return tx.bucket.toLowerCase() ==
          bucket.toLowerCase();
    }).toList();
  }

  // ==========================================================
  // UPDATE
  // ==========================================================

  Future<void> updateTransaction({
    required String orgId,
    required ReappTransaction transaction,
  }) async {
    await db
        .child(
      '${_path(orgId)}/${transaction.id}',
    )
        .update(
      transaction.toMap(),
    );
  }

  /// Changes the bucket / category / subcategory of a categorized
  /// transaction (a null subcategory clears it).
  Future<void> updateCategorization({
    required String orgId,
    required String transactionId,
    required String bucket,
    required String category,
    String? subcategory,
    String? propertyId,
    String? unitId,
    String? tenantId,
    String? paymentId,
    String? paymentOrigin,
    List<PaymentAllocation> allocations = const [],
    List<TransactionSplit> splits = const [],
  }) async {
    // A null value removes that field, so every call states the full picture.
    await db
        .child(
      '${_path(orgId)}/$transactionId',
    )
        .update({
      'bucket': bucket,
      'category': category,
      'subcategory': subcategory,
      'propertyId': propertyId,
      'unitId': unitId,
      'tenantId': tenantId,
      'paymentId': paymentId,
      'paymentOrigin': paymentOrigin,
      'allocations': allocations.isEmpty
          ? null
          : [for (final a in allocations) a.toMap()],
      'splits': splits.isEmpty ? null : [for (final s in splits) s.toMap()],
      'reviewReason': null,
    });
  }

  /// A pending bank transaction posted under a new id. Points the record at
  /// the posted id (and its final amount) so the category carries over. The
  /// old id is kept in `previousSourceTransactionId` for the audit trail.
  Future<void> relinkBankSource({
    required String orgId,
    required String recordId,
    required String previousSourceId,
    required String newSourceId,
    double? newAmount,
    String? reviewReason,
  }) async {
    await db.child('${_path(orgId)}/$recordId').update({
      'sourceTransactionId': newSourceId,
      'previousSourceTransactionId': previousSourceId,
      if (newAmount != null) 'amount': newAmount,
      if (reviewReason != null) 'reviewReason': reviewReason,
    });
  }

  /// The person checked a changed amount: clear the review flag.
  Future<void> confirmReview({
    required String orgId,
    required String recordId,
  }) async {
    await db.child('${_path(orgId)}/$recordId').update({'reviewReason': null});
  }

  Future<void> updateCategory({
    required String orgId,
    required String transactionId,
    required String category,
  }) async {
    await db
        .child(
      '${_path(orgId)}/$transactionId',
    )
        .update({
      'category': category,
    });
  }

  // ==========================================================
  // DELETE
  // ==========================================================

  Future<void> deleteTransaction({
    required String orgId,
    required String transactionId,
  }) async {
    await db
        .child(
      '${_path(orgId)}/$transactionId',
    )
        .remove();
  }

  // ==========================================================
  // REPORTING
  // ==========================================================

  Future<double> getCategoryTotal({
    required String orgId,
    required String category,
    required DateTime month,
  }) async {
    final txs =
    await getTransactionsByCategory(
      orgId: orgId,
      category: category,
      month: month,
    );

    return txs.fold<double>(
      0,
          (sum, tx) =>
      sum + tx.amount,
    );
  }

  Future<double> getTotalIncome({
    required String orgId,
    required DateTime month,
  }) async {
    final txs =
    await getTransactionsByBucket(
      orgId: orgId,
      bucket: 'income',
      month: month,
    );

    return txs.fold<double>(
      0,
          (sum, tx) =>
      sum + tx.amount,
    );
  }

  Future<double> getTotalExpenses({
    required String orgId,
    required DateTime month,
  }) async {
    final txs =
    await getTransactionsByBucket(
      orgId: orgId,
      bucket: 'expense',
      month: month,
    );

    return txs.fold<double>(
      0,
          (sum, tx) =>
      sum + tx.amount,
    );
  }

  Future<double> getTotalDebt({
    required String orgId,
    required DateTime month,
  }) async {
    final txs =
    await getTransactionsByBucket(
      orgId: orgId,
      bucket: 'debt',
      month: month,
    );

    return txs.fold<double>(
      0,
          (sum, tx) =>
      sum + tx.amount,
    );
  }

  Future<int> getMonthlyTransactionCount({
    required String orgId,
    required DateTime month,
  }) async {
    final txs =
    await getTransactionsForMonth(
      orgId: orgId,
      month: month,
    );

    return txs.length;
  }
}
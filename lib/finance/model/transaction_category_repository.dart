import 'package:firebase_database/firebase_database.dart';

import '../domain/default_categories.dart';
import '../domain/finance_classification.dart';
import '../domain/transaction_category.dart';

class TransactionCategoryRepository {
  final DatabaseReference _db = FirebaseDatabase.instance.ref();

  String _root(String orgId) => 'orgs/$orgId/TransactionCategoryType';

  /// True when the node exists (so defaults must not be seeded again).
  Future<bool> hasAny(String orgId) async {
    final snapshot = await _db.child(_root(orgId)).get();
    return snapshot.exists;
  }

  /// True when [bucket] already has a node (used to add Excluded to orgs
  /// that were seeded before that bucket existed).
  Future<bool> hasBucket(String orgId, FinanceBucket bucket) async {
    final snapshot = await _db.child('${_root(orgId)}/${bucket.key}').get();
    return snapshot.exists;
  }

  Future<List<TransactionCategory>> fetchAll(String orgId) async {
    final snapshot = await _db.child(_root(orgId)).get();
    if (!snapshot.exists) return [];

    final result = <TransactionCategory>[];
    for (final bucketNode in snapshot.children) {
      final bucket = bucketFromKey(bucketNode.key);
      if (bucket == null) continue;

      for (final child in bucketNode.children) {
        final value = child.value;
        if (value is! Map) continue;
        final category = TransactionCategory.fromMap(
          child.key!,
          bucket,
          Map<String, dynamic>.from(value),
        );
        if (category.name.isEmpty) continue;
        result.add(category);
      }
    }

    result.sort((a, b) {
      final c = a.sortOrder.compareTo(b.sortOrder);
      return c != 0 ? c : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return result;
  }

  /// Adds the default Excluded categories once, when the bucket has none.
  Future<void> ensureExcluded(String orgId) async {
    if (await hasBucket(orgId, FinanceBucket.excluded)) return;
    await seedDefaults(orgId, only: FinanceBucket.excluded);
  }

  Future<void> seedDefaults(String orgId, {FinanceBucket? only}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final updates = <String, Object?>{};

    void addAll(FinanceBucket bucket, Map<String, List<String>> defaults) {
      if (only != null && only != bucket) return;
      var order = 0;
      defaults.forEach((name, subcategories) {
        final id = _db.child('${_root(orgId)}/${bucket.key}').push().key!;
        updates['${bucket.key}/$id'] = TransactionCategory(
          id: id,
          bucket: bucket,
          name: name,
          subcategories: subcategories,
          sortOrder: order++,
          createdAt: now,
          updatedAt: now,
        ).toMap();
      });
    }

    addAll(FinanceBucket.income, DefaultTransactionCategories.income);
    addAll(FinanceBucket.expense, DefaultTransactionCategories.expense);
    addAll(FinanceBucket.debt, DefaultTransactionCategories.debt);
    addAll(FinanceBucket.excluded, DefaultTransactionCategories.excluded);

    if (updates.isEmpty) return;
    await _db.child(_root(orgId)).update(updates);
  }

  Future<TransactionCategory> create(
    String orgId,
    TransactionCategory category,
  ) async {
    final ref = _db.child('${_root(orgId)}/${category.bucket.key}').push();
    await ref.set(category.toMap());
    return category.copyWith(id: ref.key!);
  }

  Future<void> update(String orgId, TransactionCategory category) async {
    await _db
        .child('${_root(orgId)}/${category.bucket.key}/${category.id}')
        .update({
      'name': category.name,
      'subcategories': category.subcategories,
      'isActive': category.isActive,
      'sortOrder': category.sortOrder,
      'updatedAt': category.updatedAt,
    });
  }
}

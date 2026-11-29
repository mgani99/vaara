import 'package:flutter/foundation.dart';
import 'package:my_app/session/app_data.dart';

import '../domain/finance_classification.dart';
import '../domain/transaction_category.dart';
import '../model/transaction_category_repository.dart';

class TransactionCategoryController extends ChangeNotifier {
  final TransactionCategoryRepository repository;
  final AppSession session;

  TransactionCategoryController({
    required this.repository,
    required this.session,
  });

  List<TransactionCategory> _all = [];
  bool loading = false;
  bool loaded = false;
  String? error;
  bool _disposed = false;

  String? get _orgId => session.activeOrgId;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ------------------------------------------------------------
  // READ
  // ------------------------------------------------------------
  List<TransactionCategory> active(FinanceBucket bucket) =>
      _all.where((c) => c.bucket == bucket && c.isActive).toList();

  List<TransactionCategory> archived(FinanceBucket bucket) =>
      _all.where((c) => c.bucket == bucket && !c.isActive).toList();

  /// Looks a category up by name (case-insensitive), archived ones included.
  TransactionCategory? find(FinanceBucket bucket, String? name) {
    if (name == null) return null;
    final key = name.trim().toLowerCase();
    for (final c in _all) {
      if (c.bucket == bucket && c.name.toLowerCase() == key) return c;
    }
    return null;
  }

  Set<String> namesInBucket(FinanceBucket bucket, {String? exceptId}) => {
        for (final c in _all)
          if (c.bucket == bucket && c.id != exceptId) c.name.toLowerCase(),
      };

  // ------------------------------------------------------------
  // LOAD (seeds the defaults the first time an org has none)
  // ------------------------------------------------------------
  Future<void> load() async {
    final orgId = _orgId;
    if (orgId == null) {
      error = 'No active organization selected.';
      _notify();
      return;
    }

    loading = true;
    error = null;
    _notify();

    try {
      var all = await repository.fetchAll(orgId);
      if (all.isEmpty && !await repository.hasAny(orgId)) {
        await repository.seedDefaults(orgId);
        all = await repository.fetchAll(orgId);
      } else if (!all.any((c) => c.bucket == FinanceBucket.excluded)) {
        // Organizations seeded before the Excluded bucket existed.
        await repository.ensureExcluded(orgId);
        all = await repository.fetchAll(orgId);
      }
      _all = all;
      loaded = true;
    } catch (e) {
      error = 'Could not load categories: $e';
    } finally {
      loading = false;
      _notify();
    }
  }

  // ------------------------------------------------------------
  // WRITE (each returns an error message, or null on success)
  // ------------------------------------------------------------
  Future<String?> add({
    required FinanceBucket bucket,
    required String name,
    required List<String> subcategories,
  }) async {
    final orgId = _orgId;
    if (orgId == null) return 'No active organization selected.';

    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'Name is required.';
    if (namesInBucket(bucket).contains(trimmed.toLowerCase())) {
      return 'A category named “$trimmed” already exists.';
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final inBucket = _all.where((c) => c.bucket == bucket);
    final nextOrder = inBucket.isEmpty
        ? 0
        : inBucket.map((c) => c.sortOrder).reduce((a, b) => a > b ? a : b) + 1;

    try {
      final created = await repository.create(
        orgId,
        TransactionCategory(
          id: '',
          bucket: bucket,
          name: trimmed,
          subcategories: TransactionCategory.cleanSubcategories(subcategories),
          sortOrder: nextOrder,
          createdAt: now,
          updatedAt: now,
        ),
      );
      _all = [..._all, created];
      _notify();
      return null;
    } catch (e) {
      return 'Could not save category: $e';
    }
  }

  Future<String?> update(
    TransactionCategory category, {
    required String name,
    required List<String> subcategories,
  }) async {
    final orgId = _orgId;
    if (orgId == null) return 'No active organization selected.';

    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'Name is required.';
    if (namesInBucket(category.bucket, exceptId: category.id)
        .contains(trimmed.toLowerCase())) {
      return 'A category named “$trimmed” already exists.';
    }

    final updated = category.copyWith(
      name: trimmed,
      subcategories: TransactionCategory.cleanSubcategories(subcategories),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );

    try {
      await repository.update(orgId, updated);
      _replace(updated);
      return null;
    } catch (e) {
      return 'Could not save category: $e';
    }
  }

  Future<String?> setActive(TransactionCategory category, bool active) async {
    final orgId = _orgId;
    if (orgId == null) return 'No active organization selected.';

    final updated = category.copyWith(
      isActive: active,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );

    try {
      await repository.update(orgId, updated);
      _replace(updated);
      return null;
    } catch (e) {
      return 'Could not update category: $e';
    }
  }

  void _replace(TransactionCategory updated) {
    _all = [
      for (final c in _all)
        if (c.id == updated.id && c.bucket == updated.bucket) updated else c,
    ];
    _notify();
  }
}

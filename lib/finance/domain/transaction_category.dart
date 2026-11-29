import 'finance_classification.dart';

/// A category the user can assign to a transaction, e.g. Income > Rent or
/// Expenses > Maintenance > Cleaning.
///
/// Stored at: orgs/{orgId}/TransactionCategoryType/{income|expense|debt}/{id}
class TransactionCategory {
  final String id;
  final FinanceBucket bucket;
  final String name;
  final List<String> subcategories;

  /// Archived categories are hidden from the pickers but kept, so that
  /// transactions that already use them stay readable.
  final bool isActive;
  final int sortOrder;
  final int createdAt;
  final int updatedAt;

  const TransactionCategory({
    required this.id,
    required this.bucket,
    required this.name,
    this.subcategories = const [],
    this.isActive = true,
    this.sortOrder = 0,
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  Map<String, dynamic> toMap() {
    return {
      'name': name,
      'subcategories': subcategories,
      'isActive': isActive,
      'sortOrder': sortOrder,
      'createdAt': createdAt,
      'updatedAt': updatedAt,
    };
  }

  factory TransactionCategory.fromMap(
    String id,
    FinanceBucket bucket,
    Map<String, dynamic> map,
  ) {
    return TransactionCategory(
      id: id,
      bucket: bucket,
      name: (map['name'] ?? '').toString().trim(),
      subcategories: cleanSubcategories(map['subcategories']),
      isActive: map['isActive'] != false,
      sortOrder: (map['sortOrder'] as num?)?.toInt() ?? 0,
      createdAt: (map['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (map['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  /// Accepts a list, a map (how Firebase returns sparse arrays) or junk such
  /// as "" and returns trimmed, de-duplicated subcategory names.
  static List<String> cleanSubcategories(dynamic raw) {
    final Iterable<dynamic> values = raw is Map
        ? raw.values
        : (raw is Iterable ? raw : const <dynamic>[]);

    final seen = <String>{};
    final result = <String>[];
    for (final v in values) {
      final s = v?.toString().trim() ?? '';
      if (s.isEmpty || s == '""') continue;
      if (seen.add(s.toLowerCase())) result.add(s);
    }
    return result;
  }

  TransactionCategory copyWith({
    String? id,
    String? name,
    List<String>? subcategories,
    bool? isActive,
    int? sortOrder,
    int? updatedAt,
  }) {
    return TransactionCategory(
      id: id ?? this.id,
      bucket: bucket,
      name: name ?? this.name,
      subcategories: subcategories ?? this.subcategories,
      isActive: isActive ?? this.isActive,
      sortOrder: sortOrder ?? this.sortOrder,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

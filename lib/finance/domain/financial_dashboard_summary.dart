import 'package:my_app/property/domain/property_model.dart';

import 'finance_classification.dart';

class FinancialDashboardSummary {
  final double incomeCategorized;
  final double incomeUncategorized;
  final int incomeUncategorizedCount;

  final double expenseCategorized;
  final double expenseUncategorized;
  final int expenseUncategorizedCount;

  final double debtCategorized;
  final double debtUncategorized;
  final int debtUncategorizedCount;

  /// Money kept out of the P&L (owner draws, transfers, personal, mistakes).
  /// Only categorized items exist here. [excludedIn] / [excludedOut] split
  /// the same total by the direction of the bank transaction.
  final double excludedCategorized;
  final double excludedIn;
  final double excludedOut;

  final List<PlaidTransaction> uncategorizedTransactions;

  /// Categorized money by bucket and category, e.g. 'income|Rent'. Built next
  /// to the totals above, so the parts always add up to them.
  final Map<String, double> categoryTotals;

  /// Every bank transaction of the month, classified into a bucket and
  /// linked to its categorized transaction when there is one.
  final List<ClassifiedBankTransaction> bankTransactions;

  /// Categorizations saved from a bank transaction that is not in this
  /// month's bank list any more (for example it was pending and posted under
  /// a new id). They are left out of the totals so nothing is counted twice.
  final List<ReappTransaction> unmatchedRecords;

  const FinancialDashboardSummary({
    required this.incomeCategorized,
    required this.incomeUncategorized,
    required this.incomeUncategorizedCount,
    required this.expenseCategorized,
    required this.expenseUncategorized,
    required this.expenseUncategorizedCount,
    required this.debtCategorized,
    required this.debtUncategorized,
    required this.debtUncategorizedCount,
    required this.uncategorizedTransactions,
    this.excludedCategorized = 0,
    this.excludedIn = 0,
    this.excludedOut = 0,
    this.categoryTotals = const {},
    this.bankTransactions = const [],
    this.unmatchedRecords = const [],
  });

  static String categoryKey(FinanceBucket bucket, String category) =>
      '${bucket.key}|${category.trim()}';

  /// Category name -> categorized amount, for one bucket.
  Map<String, double> categoriesIn(FinanceBucket bucket) {
    final prefix = '${bucket.key}|';
    return {
      for (final e in categoryTotals.entries)
        if (e.key.startsWith(prefix)) e.key.substring(prefix.length): e.value,
    };
  }

  double get unmatchedAmount =>
      unmatchedRecords.fold<double>(0, (sum, t) => sum + t.amount);

  double get totalIncome => incomeCategorized + incomeUncategorized;

  double get totalExpenses => expenseCategorized + expenseUncategorized;

  double get totalDebt => debtCategorized + debtUncategorized;

  int get totalUncategorizedCount =>
      incomeUncategorizedCount +
      expenseUncategorizedCount +
      debtUncategorizedCount;

  /// Bank transactions of the month, and how many of them a person has
  /// categorized (the numbers behind the progress bar).
  int get bankCount => bankTransactions.length;

  int get categorizedCount =>
      bankTransactions.where((t) => t.isCategorized).length;

  double get categorizedShare =>
      bankCount == 0 ? 1.0 : categorizedCount / bankCount;

  bool get hasUncategorizedTransactions => totalUncategorizedCount > 0;

  double get categorizedAmount =>
      incomeCategorized + expenseCategorized + debtCategorized;

  double get uncategorizedAmount =>
      incomeUncategorized + expenseUncategorized + debtUncategorized;

  double get totalActivity => categorizedAmount + uncategorizedAmount;

  double get categorizedPercentage {
    if (totalActivity <= 0) return 0;
    return categorizedAmount / totalActivity;
  }

  /// All bank transactions of one bucket (categorized and uncategorized).
  List<ClassifiedBankTransaction> transactionsFor(FinanceBucket bucket) =>
      bankTransactions.where((t) => t.involves(bucket)).toList();

  /// Number of bank transactions already categorized into [bucket].
  int categorizedBankCount(FinanceBucket bucket) => bankTransactions
      .where((t) => t.involves(bucket) && t.isCategorized)
      .length;

  /// Uncategorized bank transactions of [bucket] that have a suggestion
  /// waiting for approval.
  int reviewCount(FinanceBucket bucket) =>
      bankTransactions.where((t) => t.isReview && t.involves(bucket)).length;

  double reviewAmount(FinanceBucket bucket) => bankTransactions
      .where((t) => t.isReview && t.involves(bucket))
      .fold<double>(0, (sum, t) => sum + t.amountIn(bucket));

  int get totalReviewCount => bankTransactions.where((t) => t.isReview).length;

  FinancialDashboardSummary copyWith({
    double? incomeCategorized,
    double? incomeUncategorized,
    int? incomeUncategorizedCount,
    double? expenseCategorized,
    double? expenseUncategorized,
    int? expenseUncategorizedCount,
    double? debtCategorized,
    double? debtUncategorized,
    int? debtUncategorizedCount,
    List<PlaidTransaction>? uncategorizedTransactions,
    double? excludedCategorized,
    double? excludedIn,
    double? excludedOut,
    Map<String, double>? categoryTotals,
    List<ClassifiedBankTransaction>? bankTransactions,
    List<ReappTransaction>? unmatchedRecords,
  }) {
    return FinancialDashboardSummary(
      incomeCategorized: incomeCategorized ?? this.incomeCategorized,
      incomeUncategorized: incomeUncategorized ?? this.incomeUncategorized,
      incomeUncategorizedCount:
          incomeUncategorizedCount ?? this.incomeUncategorizedCount,
      expenseCategorized: expenseCategorized ?? this.expenseCategorized,
      expenseUncategorized: expenseUncategorized ?? this.expenseUncategorized,
      expenseUncategorizedCount:
          expenseUncategorizedCount ?? this.expenseUncategorizedCount,
      debtCategorized: debtCategorized ?? this.debtCategorized,
      debtUncategorized: debtUncategorized ?? this.debtUncategorized,
      debtUncategorizedCount:
          debtUncategorizedCount ?? this.debtUncategorizedCount,
      uncategorizedTransactions:
          uncategorizedTransactions ?? this.uncategorizedTransactions,
      excludedCategorized: excludedCategorized ?? this.excludedCategorized,
      excludedIn: excludedIn ?? this.excludedIn,
      excludedOut: excludedOut ?? this.excludedOut,
      categoryTotals: categoryTotals ?? this.categoryTotals,
      bankTransactions: bankTransactions ?? this.bankTransactions,
      unmatchedRecords: unmatchedRecords ?? this.unmatchedRecords,
    );
  }

  factory FinancialDashboardSummary.empty() {
    return const FinancialDashboardSummary(
      incomeCategorized: 0,
      incomeUncategorized: 0,
      incomeUncategorizedCount: 0,
      expenseCategorized: 0,
      expenseUncategorized: 0,
      expenseUncategorizedCount: 0,
      debtCategorized: 0,
      debtUncategorized: 0,
      debtUncategorizedCount: 0,
      uncategorizedTransactions: [],
    );
  }
}

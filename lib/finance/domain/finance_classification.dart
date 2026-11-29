import 'package:my_app/finance/domain/transaction_suggestion.dart';
import 'package:my_app/property/domain/property_model.dart';

/// The buckets shown on the Financial Dashboard.
///
/// [excluded] holds money that is NOT part of the property's profit & loss:
/// owner draws / contributions, transfers between own accounts, personal
/// or accidental payments and their reversals. It is only ever chosen by a
/// person (or an approved suggestion), never by [FinanceClassifier], and it
/// is left out of income, expense and debt totals.
enum FinanceBucket { income, expense, debt, excluded }

extension FinanceBucketX on FinanceBucket {
  String get label => switch (this) {
        FinanceBucket.income => 'Income',
        FinanceBucket.expense => 'Expenses',
        FinanceBucket.debt => 'Debt Servicing',
        FinanceBucket.excluded => 'Excluded',
      };

  /// Short label for segmented controls.
  String get shortLabel => switch (this) {
        FinanceBucket.income => 'Income',
        FinanceBucket.expense => 'Expenses',
        FinanceBucket.debt => 'Debt',
        FinanceBucket.excluded => 'Excluded',
      };

  /// Key used in the database (orgs/{orgId}/TransactionCategoryType/{key})
  /// and stored on categorized transactions.
  String get key => switch (this) {
        FinanceBucket.income => 'income',
        FinanceBucket.expense => 'expense',
        FinanceBucket.debt => 'debt',
        FinanceBucket.excluded => 'excluded',
      };
}

/// 'income' | 'expense' | 'debt' (or 'debt servicing') | 'excluded' -> bucket,
/// else null.
FinanceBucket? bucketFromKey(String? key) {
  switch (key?.trim().toLowerCase()) {
    case 'income':
      return FinanceBucket.income;
    case 'expense':
      return FinanceBucket.expense;
    case 'debt':
    case 'debt servicing':
      return FinanceBucket.debt;
    case 'excluded':
    case 'exclude':
      return FinanceBucket.excluded;
    default:
      return null;
  }
}

/// Kept for older records where `category` held the bucket name.
FinanceBucket? bucketFromCategory(String category) => bucketFromKey(category);

/// The single place that decides which bucket an *uncategorized* bank
/// transaction belongs to. Every transaction lands in exactly one bucket,
/// so nothing is counted twice.
///
/// Rule: the bank amounts stored in this app are raw Plaid values, where a
/// NEGATIVE amount is money in (income) and a POSITIVE amount is money out
/// (expense). Debt Servicing is only assigned when the user categorizes a
/// transaction as debt (see [detectDebtFromKeywords] to change that), and
/// Excluded is only assigned by a person, so Debt and Excluded are always
/// carved out of what would otherwise be uncategorized income / expense.
class FinanceClassifier {
  /// Sign convention of the stored bank amounts. Plaid reports money coming
  /// in as negative, so this is false. Every screen follows this one flag.
  static const bool positiveAmountIsMoneyIn = false;

  /// Optionally route loan / mortgage style outflows to Debt Servicing by
  /// looking at the bank's category labels. Off, so that the sign rule above
  /// is the only thing that decides income vs expense. Even when on, it never
  /// touches money coming in.
  static const bool detectDebtFromKeywords = false;

  /// True when the transaction is money coming in.
  static bool isMoneyIn(PlaidTransaction tx) =>
      positiveAmountIsMoneyIn ? tx.amount > 0 : tx.amount < 0;

  static bool _looksLikeDebt(PlaidTransaction tx) {
    final text = tx.category.join(' ').toLowerCase();
    return text.contains('loan') ||
        text.contains('mortgage') ||
        text.contains('debt');
  }

  static FinanceBucket classify(PlaidTransaction tx) {
    if (isMoneyIn(tx)) return FinanceBucket.income;
    if (detectDebtFromKeywords && _looksLikeDebt(tx)) return FinanceBucket.debt;
    return FinanceBucket.expense;
  }
}

/// A bank (Plaid) transaction together with where it landed.
class ClassifiedBankTransaction {
  final PlaidTransaction tx;

  /// The user's category if the transaction was categorized, otherwise the
  /// classifier's best guess.
  final FinanceBucket bucket;

  /// The transaction the user created from this bank transaction
  /// (null = still uncategorized).
  final ReappTransaction? categorizedAs;

  /// What the categorizer service proposes while the transaction is still
  /// uncategorized (null when there is no confident suggestion).
  final TransactionSuggestion? suggestion;

  const ClassifiedBankTransaction({
    required this.tx,
    required this.bucket,
    this.categorizedAs,
    this.suggestion,
  });

  bool get isCategorized => categorizedAs != null;

  /// Uncategorized, with a suggestion waiting for a person to approve it.
  bool get isReview =>
      categorizedAs == null && (suggestion?.isPending ?? false);

  /// The parts when the user split this transaction (empty otherwise).
  List<TransactionSplit> get splits => categorizedAs?.splits ?? const [];

  bool get isSplit => splits.length > 1;

  /// Whether this transaction has an amount in [b]'s list. A split
  /// transaction appears in the list of every bucket one of its parts uses.
  bool involves(FinanceBucket b) =>
      isSplit ? splits.any((s) => s.bucket == b.key) : bucket == b;

  /// The part of the bank amount that belongs to [b]: the whole amount for a
  /// normal transaction, the matching parts for a split one.
  double amountIn(FinanceBucket b) {
    if (!isSplit) return tx.amount.abs();
    return splits
        .where((s) => s.bucket == b.key)
        .fold<double>(0, (sum, s) => sum + s.amount);
  }
}

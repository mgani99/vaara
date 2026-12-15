import 'package:flutter/foundation.dart';
import 'package:my_app/finance/domain/bank_transaction.dart';
import 'package:my_app/finance/domain/finance_classification.dart';
import 'package:my_app/finance/domain/financial_dashboard_summary.dart';
import 'package:my_app/finance/domain/transaction_suggestion.dart';
import 'package:my_app/finance/model/suggestion_repository.dart';
import 'package:my_app/finance/model/transaction_repository.dart';
import 'package:my_app/portfolio/model/linked_bank_repository.dart';
import 'package:my_app/property/domain/property_model.dart';

class FinancialRepository {
  final LinkedBankRepository linkedBankRepository;
  final TransactionRepository transactionRepository;

  /// Optional: suggestions from the categorizer service.
  final SuggestionRepository? suggestionRepository;

  FinancialRepository({
    required this.linkedBankRepository,
    required this.transactionRepository,
    this.suggestionRepository,
  });

  /// Why a person should look at a record whose pending amount changed when
  /// the bank posted it, or null when the change is small (a tip, a rounding).
  /// Flagged: more than $1 and 2% apart, or a split that no longer adds up.
  static String? _amountReviewReason(ReappTransaction record, double posted) {
    String m(double v) => '\$${v.toStringAsFixed(2)}';
    if (record.splits.length > 1) {
      final sum = record.splits.fold<double>(0, (s, p) => s + p.amount);
      if ((sum - posted).abs() > 0.5) {
        return 'Posted amount ${m(posted)} no longer matches your split (${m(sum)}).';
      }
      return null;
    }
    final diff = (record.amount - posted).abs();
    final threshold = record.amount * 0.02 > 1 ? record.amount * 0.02 : 1.0;
    if (diff > threshold) {
      return 'Amount changed from ${m(record.amount)} (pending) to ${m(posted)} (posted).';
    }
    return null;
  }

  static bool _sameMonth(DateTime d, DateTime month) =>
      d.year == month.year && d.month == month.month;

  Future<FinancialDashboardSummary> buildFinancialDashboardSummary({
    required String orgId,
    required DateTime month,
    bool force = false,

    /// Only these bank accounts (null = all). Manual records have no account,
    /// so they are left out while a filter is on.
    Set<String>? accountIds,
  }) async {
    final filtering = accountIds != null;
    // The categorizations around this month. A record belongs to its bank
    // transaction through sourceTransactionId; the week of margin on each
    // side keeps items near a month boundary matching. Only this slice is
    // downloaded, so the cost does not grow with the organization's history.
    // The three reads below do not depend on each other, so they run at the
    // same time instead of one after the other.
    final recordsFuture = transactionRepository.getTransactionsInRange(
      orgId: orgId,
      from: DateTime(month.year, month.month, 1)
          .subtract(const Duration(days: 7)),
      to: DateTime(month.year, month.month + 1, 1)
          .add(const Duration(days: 7)),
    );
    final bankFuture = linkedBankRepository.getMonthlyTransactionsForOrg(
      orgId: orgId,
      month: month,
      force: force,
    );
    final suggestionsFuture = suggestionRepository == null
        ? Future.value(const <String, TransactionSuggestion>{})
        : suggestionRepository!.getPendingForMonth(orgId: orgId, month: month);

    final allRecords = await recordsFuture;

    // Everything the bank reported for the month, pending items included so
    // they can be categorized right away.
    //
    // A pending transaction is replaced by a new posted transaction (with a
    // new id) once it clears. The bank layer already drops the pending copy
    // when the posted one is read; the check below is a second guard so the
    // two can never both be counted.
    final fromBank = (await bankFuture)
        .where((t) =>
            !filtering || (t is BankTransaction && accountIds!.contains(t.accountId)))
        .toList();
    final replacedPendingIds = <String>{
      for (final t in fromBank)
        if (!t.pending && (t.pendingTransactionId ?? '').isNotEmpty)
          t.pendingTransactionId!,
    };
    final plaidTransactions = [
      for (final t in fromBank)
        if (!(t.pending && replacedPendingIds.contains(t.transactionId))) t,
    ];

    // Bank transaction id -> the record created from it. If an item was
    // saved twice, the newest record wins and the older one is reported
    // as unmatched below.
    final linkedByPlaidId = <String, ReappTransaction>{};
    for (final t in allRecords) {
      final sourceId = t.sourceTransactionId;
      if (sourceId == null || sourceId.isEmpty) continue;
      final existing = linkedByPlaidId[sourceId];
      if (existing == null || t.createdAt.isAfter(existing.createdAt)) {
        linkedByPlaidId[sourceId] = t;
      }
    }

    // Suggestions waiting for approval (empty when the service isn't used).
    final suggestions = await suggestionsFuture;

    // Classify every bank transaction into exactly one bucket.
    // A categorized transaction keeps the bucket the user chose; an
    // uncategorized one with a suggestion goes where it is suggested.
    final classified = <ClassifiedBankTransaction>[];

    // Records made while a transaction was pending are filed under the
    // pending id. When the posted copy arrives, find the record through the
    // pending id it replaced, and point the record at the posted id.
    final relinks = <({ReappTransaction record, String fromId, String toId, double amount, String? reason})>[];

    for (final tx in plaidTransactions) {
      final pendingId = tx.pendingTransactionId ?? '';
      ReappTransaction? linked =
          tx.transactionId.isEmpty ? null : linkedByPlaidId[tx.transactionId];
      if (linked == null && !tx.pending && pendingId.isNotEmpty) {
        final viaPending = linkedByPlaidId[pendingId];
        // Not already taken by another posted transaction.
        if (viaPending != null && viaPending.sourceTransactionId == pendingId) {
          final posted = tx.amount.abs();
          final reason = _amountReviewReason(viaPending, posted);
          final updated = viaPending.relinked(
            sourceTransactionId: tx.transactionId,
            amount: viaPending.splits.length > 1 ? null : posted,
            reviewReason: reason,
          );
          linked = updated;
          relinks.add((
            record: viaPending,
            fromId: pendingId,
            toId: tx.transactionId,
            amount: posted,
            reason: reason,
          ));
          // The record now belongs to this posted transaction only.
          linkedByPlaidId.remove(pendingId);
          linkedByPlaidId[tx.transactionId] = updated;
        }
      }
      final suggestion = linked == null
          ? (suggestions[tx.transactionId] ??
              (pendingId.isEmpty ? null : suggestions[pendingId]))
          : null;
      final bucket = (linked == null ? null : bucketFromKey(linked.bucket)) ??
          (suggestion == null ? null : bucketFromKey(suggestion.bucket)) ??
          FinanceClassifier.classify(tx);

      classified.add(
        ClassifiedBankTransaction(
          tx: tx,
          bucket: bucket,
          categorizedAs: linked,
          suggestion: suggestion,
        ),
      );
    }

    final bankWithoutId =
        plaidTransactions.where((t) => t.transactionId.isEmpty).length;
    if (bankWithoutId > 0) {
      debugPrint('[Financials] $bankWithoutId bank transactions have no '
          'transaction id and can not be matched to a category.');
    }

    // ---------- Categorized totals: one source, no double counting ----------
    // 1) bank transactions that have a record: counted once, by the bucket
    //    the user chose;
    // 2) manual / imported records of this month (no bank transaction).
    double incomeCategorized = 0;
    double expenseCategorized = 0;
    double debtCategorized = 0;
    double excludedCategorized = 0;
    double excludedIn = 0;
    double excludedOut = 0;

    final categoryTotals = <String, double>{};

    void addCategorized(
      FinanceBucket bucket,
      double amount, {
      bool? moneyIn,
      String category = '',
    }) {
      final ck = FinancialDashboardSummary.categoryKey(bucket, category);
      categoryTotals[ck] = (categoryTotals[ck] ?? 0) + amount;
      switch (bucket) {
        case FinanceBucket.income:
          incomeCategorized += amount;
          break;
        case FinanceBucket.expense:
          expenseCategorized += amount;
          break;
        case FinanceBucket.debt:
          debtCategorized += amount;
          break;
        case FinanceBucket.excluded:
          excludedCategorized += amount;
          if (moneyIn == true) excludedIn += amount;
          if (moneyIn == false) excludedOut += amount;
          break;
      }
    }

    final matchedRecordIds = <String>{};
    for (final item in classified) {
      final record = item.categorizedAs;
      if (record == null) continue;
      matchedRecordIds.add(record.id);
      if (record.splits.length > 1) {
        // Split transaction: each part counts in its own bucket.
        for (final part in record.splits) {
          addCategorized(
            bucketFromKey(part.bucket) ?? FinanceBucket.expense,
            part.amount,
            moneyIn: FinanceClassifier.isMoneyIn(item.tx),
            category: part.category,
          );
        }
      } else {
        // A record relinked from a pending copy takes the posted amount
        // (a tip or a final hold amount can differ from the pending one).
        final relinked = relinks.any((r) => r.record.id == record.id);
        addCategorized(
          item.bucket,
          relinked ? item.tx.amount.abs() : record.amount,
          moneyIn: FinanceClassifier.isMoneyIn(item.tx),
          category: record.category,
        );
      }
    }

    // Save the new link in the background so later reads match directly.
    // A failure is harmless: the next read finds the record the same way.
    for (final r in relinks) {
      final single = r.record.splits.length <= 1;
      transactionRepository
          .relinkBankSource(
            orgId: orgId,
            recordId: r.record.id,
            previousSourceId: r.fromId,
            newSourceId: r.toId,
            newAmount: single && (r.record.amount - r.amount).abs() > 0.004
                ? r.amount
                : null,
            reviewReason: r.reason,
          )
          .catchError((Object e) {
        debugPrint('[Financials] could not relink ${r.record.id}: $e');
      });
    }

    final unmatched = <ReappTransaction>[];
    for (final r in allRecords) {
      if (filtering) break; // records of other accounts are not "unmatched"
      if (!_sameMonth(r.transactionDate, month)) continue;
      if (matchedRecordIds.contains(r.id)) continue;

      final sourceId = r.sourceTransactionId;
      final fromBank = r.source == TransactionSource.plaid &&
          sourceId != null &&
          sourceId.isNotEmpty;

      if (fromBank) {
        // Made from a bank transaction that is not in this month's list.
        unmatched.add(r);
        debugPrint('[Financials] unmatched record ${r.id} '
            '(source ${r.sourceTransactionId}, ${r.category}, \$${r.amount})');
      } else {
        addCategorized(bucketFromKey(r.bucket) ?? FinanceBucket.expense, r.amount,
            category: r.category);
      }
    }

    // ---------- Uncategorized totals: bank transactions with no record ----------
    double incomeUncategorized = 0;
    double expenseUncategorized = 0;
    double debtUncategorized = 0;
    int incomeUncategorizedCount = 0;
    int expenseUncategorizedCount = 0;
    int debtUncategorizedCount = 0;

    for (final item in classified) {
      if (item.isCategorized) continue;

      final amount = item.tx.amount.abs();
      switch (item.bucket) {
        case FinanceBucket.income:
          incomeUncategorized += amount;
          incomeUncategorizedCount++;
          break;
        case FinanceBucket.expense:
          expenseUncategorized += amount;
          expenseUncategorizedCount++;
          break;
        case FinanceBucket.debt:
          debtUncategorized += amount;
          debtUncategorizedCount++;
          break;
        case FinanceBucket.excluded:
          // Never produced by the classifier; nothing uncategorized is
          // excluded until a person says so.
          break;
      }
    }

    return FinancialDashboardSummary(
      incomeCategorized: incomeCategorized,
      incomeUncategorized: incomeUncategorized,
      incomeUncategorizedCount: incomeUncategorizedCount,
      expenseCategorized: expenseCategorized,
      expenseUncategorized: expenseUncategorized,
      expenseUncategorizedCount: expenseUncategorizedCount,
      debtCategorized: debtCategorized,
      debtUncategorized: debtUncategorized,
      debtUncategorizedCount: debtUncategorizedCount,
      excludedCategorized: excludedCategorized,
      excludedIn: excludedIn,
      excludedOut: excludedOut,
      categoryTotals: categoryTotals,
      uncategorizedTransactions: [
        for (final item in classified)
          if (!item.isCategorized) item.tx,
      ],
      bankTransactions: classified,
      unmatchedRecords: unmatched,
    );
  }
}

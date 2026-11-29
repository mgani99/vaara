import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:my_app/finance/domain/expense_baseline.dart';
import 'package:my_app/finance/model/transaction_repository.dart';
import 'package:my_app/finance/view/expense_delta.dart';
import 'package:my_app/theme/app_colors.dart';

import '../domain/property_model.dart';

class _CategorySpend {
  final String category;
  final double amount;
  final ExpenseDelta? delta;
  const _CategorySpend(this.category, this.amount, this.delta);
}

class _MonthSpend {
  final double total;
  final ExpenseDelta? totalDelta;
  final double? avg;
  final int months;
  final List<_CategorySpend> top;
  final int more;
  const _MonthSpend(this.total, this.totalDelta, this.avg, this.months, this.top, this.more);
}

/// Home card (under the Repairs card): this month's expenses so far, and the
/// 3 biggest categories, each against the average month of the last 12 months.
/// Same rules as the Expense report.
class ExpenseOutliersCard extends StatefulWidget {
  final String orgId;
  final VoidCallback onSeeAll;
  const ExpenseOutliersCard(
      {super.key, required this.orgId, required this.onSeeAll});

  @override
  State<ExpenseOutliersCard> createState() => _ExpenseOutliersCardState();
}

class _ExpenseOutliersCardState extends State<ExpenseOutliersCard> {
  static final _money = NumberFormat.currency(symbol: '\$', decimalDigits: 0);

  late Future<_MonthSpend> _future = _load();

  Future<_MonthSpend> _load() async {
    final now = DateTime.now();
    final month = DateTime(now.year, now.month);
    final txs = await TransactionRepository().getTransactionsInRange(
      orgId: widget.orgId,
      from: DateTime(month.year, month.month - 12, 1),
      to: DateTime(month.year, month.month + 1, 1)
          .subtract(const Duration(milliseconds: 1)),
    );

    final current = <String, double>{};
    var total = 0.0;
    void add(DateTime d, double amount, String category) {
      if (d.year != month.year || d.month != month.month) return;
      total += amount;
      final k = category.isEmpty ? 'Uncategorized' : category;
      current[k] = (current[k] ?? 0) + amount;
    }

    for (final r in txs) {
      if (r.splits.length > 1) {
        for (final p in r.splits) {
          if (p.bucket == 'expense') add(r.transactionDate, p.amount, p.category);
        }
      } else if (r.bucket == 'expense') {
        add(r.transactionDate, r.amount, r.category);
      }
    }

    final base = ExpenseBaseline.build(txs, month);
    final sorted = current.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = [
      for (final e in sorted.take(3))
        _CategorySpend(e.key, e.value,
            base == null ? null : ExpenseDelta.of(e.value, base.avgFor(e.key))),
    ];
    return _MonthSpend(
      total,
      base == null ? null : ExpenseDelta.of(total, base.totalAvg),
      base?.totalAvg,
      base?.months ?? 0,
      top,
      sorted.length - top.length,
    );
  }

  @override
  void didUpdateWidget(ExpenseOutliersCard old) {
    super.didUpdateWidget(old);
    if (old.orgId != widget.orgId) _future = _load();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
        ),
        child: FutureBuilder<_MonthSpend>(
          future: _future,
          builder: (context, snap) {
            final d = snap.data;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                    child: Text('Expenses · ${DateFormat.MMMM().format(now)} to date',
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink)),
                  ),
                  const Icon(Icons.receipt_long_outlined,
                      size: 18, color: AppColors.muted),
                ]),
                const SizedBox(height: 10),
                if (snap.connectionState != ConnectionState.done)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: LinearProgressIndicator(),
                  )
                else if (snap.hasError)
                  Text('Could not load expenses: ${snap.error}',
                      style: const TextStyle(color: AppColors.muted))
                else if (d != null) ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(_money.format(d.total),
                          style: const TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w800,
                              color: AppColors.ink)),
                      const SizedBox(width: 10),
                      if (d.totalDelta != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: ExpenseDeltaChip(delta: d.totalDelta!),
                        ),
                    ],
                  ),
                  Text(
                      d.avg == null
                          ? 'No earlier months to compare with yet'
                          : 'vs ${_money.format(d.avg!)} average month, last ${d.months} month${d.months == 1 ? '' : 's'}',
                      style: const TextStyle(fontSize: 12.5, color: AppColors.muted)),
                  if (d.top.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text('Top expenses this month',
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.muted)),
                    const SizedBox(height: 6),
                    for (var i = 0; i < d.top.length; i++) ...[
                      if (i > 0) const Divider(height: 14),
                      _row(d.top[i]),
                    ],
                  ] else
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('No expenses recorded this month yet.',
                          style: TextStyle(color: AppColors.muted)),
                    ),
                ],
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: widget.onSeeAll,
                    child: Text((d?.more ?? 0) > 0
                        ? 'See ${d!.more} more in Expense report'
                        : 'Open Expense report'),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _row(_CategorySpend c) {
    return Row(
      children: [
        Expanded(
          child: Text(c.category,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontWeight: FontWeight.w600, color: AppColors.ink)),
        ),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(_money.format(c.amount),
                style: const TextStyle(
                    fontWeight: FontWeight.w700, color: AppColors.ink)),
            if (c.delta != null) ExpenseDeltaChip(delta: c.delta!),
          ],
        ),
      ],
    );
  }
}

import 'package:flutter/material.dart';
import 'package:my_app/theme/menu_row.dart';
import 'package:intl/intl.dart';
import 'package:my_app/finance/controller/transaction_category_controller.dart';
import 'package:my_app/finance/domain/bank_transaction.dart';
import 'package:my_app/finance/domain/finance_classification.dart';
import 'package:my_app/finance/domain/financial_dashboard_summary.dart';
import 'package:my_app/finance/domain/transaction_suggestion.dart';
import 'package:my_app/finance/model/suggestion_repository.dart';
import 'package:my_app/finance/model/transaction_repository.dart';
import 'package:my_app/finance/service/transaction_categorization_service.dart';
import 'package:my_app/payments/service/payment_service.dart';
import 'package:my_app/finance/view/categorize_transaction_sheet.dart';
import 'package:my_app/finance/view/suggestion_text.dart';
import 'package:my_app/finance/view/transaction_category_manager_page.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/session/app_data.dart';
import 'package:provider/provider.dart';
import 'package:my_app/theme/app_colors.dart';

enum BucketFilter { all, categorized, uncategorized, review }

/// Lists every bank transaction of [month] that belongs to [bucket].
/// Tapping a transaction opens the category sheet: it shows the current
/// category when there is one (and lets you change or remove it), or the
/// available categories when the transaction is still uncategorized.
class BucketTransactionsPage extends StatefulWidget {
  final FinanceBucket bucket;
  final DateTime month;
  final List<ClassifiedBankTransaction> transactions;
  final BucketFilter initialFilter;
  final TransactionCategoryController categories;

  /// Optional: show only transactions whose category passes [categoryTest]
  /// (used by the overview rows such as Owner draw), under [title].
  final bool Function(String category)? categoryTest;
  final String? title;

  /// Reloads the month after a categorization changed (the dashboard
  /// updates itself too) and returns the fresh summary.
  final Future<FinancialDashboardSummary?> Function() reload;

  const BucketTransactionsPage({
    super.key,
    required this.bucket,
    required this.month,
    required this.transactions,
    required this.categories,
    required this.reload,
    this.initialFilter = BucketFilter.uncategorized,
    this.categoryTest,
    this.title,
  });

  @override
  State<BucketTransactionsPage> createState() => _BucketTransactionsPageState();
}

class _BucketTransactionsPageState extends State<BucketTransactionsPage> {
  late BucketFilter _filter = widget.initialFilter;
  late List<ClassifiedBankTransaction> _items = _scoped(widget.transactions);

  List<ClassifiedBankTransaction> _scoped(List<ClassifiedBankTransaction> all) {
    final test = widget.categoryTest;
    if (test == null) return all;
    return [
      for (final t in all)
        if (t.categorizedAs != null && test(t.categorizedAs!.category)) t
    ];
  }

  /// Bank transactions categorized in this session. They leave the
  /// Uncategorized list at once, before the month has been reloaded.
  final Set<String> _justCategorized = {};

  bool _isDone(ClassifiedBankTransaction t) =>
      t.isCategorized || _justCategorized.contains(t.tx.transactionId);

  /// Suggestions the user dismissed in this session (they go back to
  /// Uncategorized).
  final Set<String> _dismissed = {};

  /// Transactions currently being approved / dismissed.
  final Set<String> _busy = {};

  /// Decisions on suggestions made on this screen: each one teaches the
  /// categorizer.
  int _learned = 0;

  final _searchCtl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  bool _isReview(ClassifiedBankTransaction t) =>
      t.isReview &&
      !_isDone(t) &&
      !_dismissed.contains(t.tx.transactionId);

  final _suggestionRepo = SuggestionRepository();

  final _money = NumberFormat.currency(symbol: '\$');
  final _dateFmt = DateFormat('MMM d, yyyy');

  Color get _bucketColor => switch (widget.bucket) {
        FinanceBucket.income => Colors.green,
        FinanceBucket.expense => Colors.red,
        FinanceBucket.debt => Colors.orange,
        FinanceBucket.excluded => Colors.blueGrey,
      };

  List<ClassifiedBankTransaction> get _sorted {
    final list = [..._items];
    list.sort((a, b) => b.tx.date.compareTo(a.tx.date));
    return list;
  }

  List<ClassifiedBankTransaction> _applyFilter(
    List<ClassifiedBankTransaction> all,
  ) {
    switch (_filter) {
      case BucketFilter.all:
        return all;
      case BucketFilter.categorized:
        return all.where(_isDone).toList();
      case BucketFilter.uncategorized:
        return all.where((t) => !_isDone(t) && !_isReview(t)).toList();
      case BucketFilter.review:
        return all.where(_isReview).toList();
    }
  }

  String get _emptyMessage {
    switch (_filter) {
      case BucketFilter.all:
        return 'No ${widget.bucket.label.toLowerCase()} bank transactions this month';
      case BucketFilter.categorized:
        return 'Nothing categorized yet';
      case BucketFilter.uncategorized:
        return 'All caught up — nothing left to categorize';
      case BucketFilter.review:
        return 'Nothing waiting for review';
    }
  }

  // ------------------------------------------------------------
  // Suggestions: approve / dismiss
  // ------------------------------------------------------------
  /// Reloads the month and refreshes the list after something changed.
  Future<void> _refreshAfterChange() async {
    final summary = await widget.reload();
    if (!mounted) return;
    if (summary != null) {
      setState(() {
        _items = _scoped(summary.transactionsFor(widget.bucket));
        _justCategorized.clear();
        _dismissed.clear();
      });
    }
  }

  /// Income can be approved with one tap only when the payment is clear: a
  /// confident match to link, or a unit / tenant that still exist to create
  /// one for. Part payments and anything with a warning open the sheet.
  bool _incomePaymentIsClear(TransactionSuggestion s) {
    final p = s.payment;
    if (p == null || !s.isHighConfidence || p.warning != null || p.partial) {
      return false;
    }
    if (p.isLink) return p.paymentId != null;

    final session = context.read<AppSession>();
    final property = session.propertyCache[s.propertyId];
    final unit = session.unitCache[s.unitId];
    return property != null &&
        !property.isDeleted &&
        unit != null &&
        !unit.isDeleted &&
        unit.propertyId == s.propertyId &&
        session.tenantCache[s.tenantId] != null;
  }

  bool _validProperty(String? id) {
    final p = context.read<AppSession>().propertyCache[id];
    return p != null && !p.isDeleted;
  }

  bool _validUnit(String? id) {
    final u = context.read<AppSession>().unitCache[id];
    return u != null && !u.isDeleted;
  }

  /// A repeated split can be approved with one tap when the amount is the
  /// same, every part's category still exists and the parts add up.
  bool _splitIsClear(ClassifiedBankTransaction item, TransactionSuggestion s) {
    if (!s.isSplit || s.splitWarning != null || !s.isHighConfidence) {
      return false;
    }
    var sum = 0;
    for (final p in s.splits) {
      final bucket = bucketFromKey(p.bucket);
      if (bucket == null || bucket == FinanceBucket.income) return false;
      final cat = widget.categories.find(bucket, p.category);
      if (cat == null || !cat.isActive) return false;
      sum += (p.amount * 100).round();
    }
    return sum == (item.tx.amount.abs() * 100).round();
  }

  CategorizationRequest _splitRequest(TransactionSuggestion s) {
    final first = s.splits.first;
    return CategorizationRequest(
      bucket: bucketFromKey(first.bucket)!,
      category: first.category,
      subcategory: first.subcategory,
      splits: [
        for (final p in s.splits)
          SplitRequest(
            bucket: bucketFromKey(p.bucket)!,
            category: p.category,
            subcategory: p.subcategory,
            propertyId: _validProperty(p.propertyId) ? p.propertyId : null,
            unitId: _validProperty(p.propertyId) && _validUnit(p.unitId)
                ? p.unitId
                : null,
            amount: p.amount,
          ),
      ],
    );
  }

  /// Can this suggestion be saved with one tap?
  bool _canQuickApprove(ClassifiedBankTransaction item) {
    final s = item.suggestion;
    if (s == null) return false;
    if (s.isSplit) return _splitIsClear(item, s);
    final bucket = bucketFromKey(s.bucket);
    if (bucket == null) return false;
    if (bucket == FinanceBucket.income && !_incomePaymentIsClear(s)) {
      return false;
    }
    final cat = widget.categories.find(bucket, s.category);
    if (cat == null || !cat.isActive) return false;
    final sub = s.subcategory;
    if (sub != null &&
        !cat.subcategories.any((n) => n.toLowerCase() == sub.toLowerCase())) {
      return false;
    }
    return true;
  }

  Future<void> _saveSuggestion(ClassifiedBankTransaction item) async {
    final s = item.suggestion!;
    final session = context.read<AppSession>();
    final orgId = session.activeOrgId;

    // Same split as this payee's last payment.
    if (s.isSplit) {
      await TransactionCategorizationService(
        session: session,
        payments: context.read<PaymentService>(),
        transactions: TransactionRepository(),
      ).categorize(item, _splitRequest(s));
      if (orgId != null) {
        await _suggestionRepo.resolve(
          orgId: orgId,
          txId: s.txId,
          status: 'approved',
          userId: session.user?.userId.toString(),
        );
      }
      return;
    }

    final property = session.propertyCache[s.propertyId];
    final unit = session.unitCache[s.unitId];
    final propertyId = property != null && !property.isDeleted ? s.propertyId : null;
    final unitId = propertyId != null && unit != null && !unit.isDeleted
        ? s.unitId
        : null;

    final bucket = bucketFromKey(s.bucket)!;
    final pay = s.payment;

    await TransactionCategorizationService(
      session: session,
      payments: context.read<PaymentService>(),
      transactions: TransactionRepository(),
    ).categorize(
      item,
      CategorizationRequest(
        bucket: bucket,
        category: s.category,
        subcategory: s.subcategory,
        propertyId: bucket == FinanceBucket.income ? null : propertyId,
        unitId: bucket == FinanceBucket.income ? null : unitId,
        // Income: the whole deposit goes to the matched payment, or to a new
        // payment for the unit / tenant this payer was applied to before.
        allocations: bucket == FinanceBucket.income
            ? [
                AllocationRequest(
                  amount: item.tx.amount.abs(),
                  propertyId: s.propertyId,
                  unitId: s.unitId,
                  tenantId: s.tenantId,
                  linkPaymentId: (pay != null && pay.isLink) ? pay.paymentId : null,
                ),
              ]
            : const [],
      ),
    );

    if (orgId != null) {
      await _suggestionRepo.resolve(
        orgId: orgId,
        txId: s.txId,
        status: 'approved',
        userId: session.user?.userId.toString(),
      );
    }
  }

  Future<void> _approve(ClassifiedBankTransaction item) async {
    if (!_canQuickApprove(item)) {
      // Income, or the category was renamed / archived: confirm in the sheet,
      // which already has the suggestion filled in.
      return _categorize(item);
    }
    final id = item.tx.transactionId;
    setState(() => _busy.add(id));
    try {
      await _saveSuggestion(item);
      if (!mounted) return;
      setState(() => _justCategorized.add(id));
      await _refreshAfterChange();
      setState(() => _learned++);
      _snack('Approved. The categorizer learns from this.');
    } catch (e) {
      _snack('Could not approve: $e');
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  Future<void> _dismiss(ClassifiedBankTransaction item) async {
    final s = item.suggestion;
    final orgId = context.read<AppSession>().activeOrgId;
    if (s == null || orgId == null) return;
    final id = item.tx.transactionId;
    setState(() {
      _busy.add(id);
      _dismissed.add(id);
    });
    await _suggestionRepo.resolve(
      orgId: orgId,
      txId: s.txId,
      status: 'rejected',
      userId: context.read<AppSession>().user?.userId.toString(),
    );
    if (!mounted) return;
    setState(() {
      _busy.remove(id);
      _learned++;
    });
    _snack('Dismissed. It will not suggest that again for this payee.');
  }

  /// Approves every high-confidence expense / debt suggestion in the list.
  Future<void> _approveAllHigh() async {
    final todo = [
      for (final t in _items)
        if (_isReview(t) &&
            (t.suggestion?.isHighConfidence ?? false) &&
            _canQuickApprove(t))
          t,
    ];
    if (todo.isEmpty) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Approve ${todo.length} suggestions?'),
        content: const Text(
          'Each one is saved with the category suggested for it. '
          'You can still change any of them afterwards.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Approve all'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    var done = 0;
    var failed = 0;
    for (final t in todo) {
      final id = t.tx.transactionId;
      setState(() => _busy.add(id));
      try {
        await _saveSuggestion(t);
        done++;
        if (mounted) setState(() => _justCategorized.add(id));
      } catch (_) {
        failed++;
      } finally {
        if (mounted) setState(() => _busy.remove(id));
      }
    }
    if (mounted) setState(() => _learned += done);
    await _refreshAfterChange();
    _snack(failed == 0
        ? 'Approved $done. The categorizer learns from these.'
        : 'Approved $done, $failed could not be saved');
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _categorize(ClassifiedBankTransaction item) async {
    // Saving a transaction that had a suggestion (as suggested or changed)
    // teaches the categorizer.
    final hadSuggestion = !item.isCategorized && (item.suggestion?.isPending ?? false);
    final changed = await showCategorizeTransactionSheet(
      context,
      item: item,
      categories: widget.categories,
    );
    if (changed != true || !mounted) return;

    // An uncategorized item that was just categorized disappears right away.
    if (!item.isCategorized) {
      setState(() => _justCategorized.add(item.tx.transactionId));
    }

    if (hadSuggestion) setState(() => _learned++);

    final summary = await widget.reload();
    if (!mounted) return;

    if (summary != null) {
      setState(() {
        _items = summary.transactionsFor(widget.bucket);
        _justCategorized.clear();
      });
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(hadSuggestion
            ? 'Saved. The categorizer learned from your choice.'
            : 'Category saved'),
      ));
  }

  /// The person checked an amount that changed when the bank posted it.
  Future<void> _confirmReview(ClassifiedBankTransaction item) async {
    final record = item.categorizedAs;
    final orgId = context.read<AppSession>().activeOrgId;
    if (record == null || orgId == null) return;
    final id = item.tx.transactionId;
    setState(() => _busy.add(id));
    try {
      await TransactionRepository()
          .confirmReview(orgId: orgId, recordId: record.id);
      final summary = await widget.reload();
      if (mounted && summary != null) {
        setState(() => _items = summary.transactionsFor(widget.bucket));
      }
    } catch (e) {
      _snack('Could not save: $e');
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  void _openManager() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TransactionCategoryManagerPage(
          controller: widget.categories,
          initialBucket: widget.bucket,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = _sorted;
    final q = _query.trim().toLowerCase();
    final shown = _applyFilter(all).where((t) {
      if (q.isEmpty) return true;
      final tx = t.tx;
      final hay = '${tx.merchantName} ${tx.name} ${tx.amount.abs().toStringAsFixed(2)} '
          '${t.categorizedAs?.category ?? ''} ${t.categorizedAs?.subcategory ?? ''}'
          .toLowerCase();
      return hay.contains(q);
    }).toList();
    final categorizedCount = all.where(_isDone).length;
    final reviewCount = all.where(_isReview).length;
    final uncategorizedCount = all.length - categorizedCount - reviewCount;
    final approvable = all
        .where((t) =>
            _isReview(t) &&
            (t.suggestion?.isHighConfidence ?? false) &&
            _canQuickApprove(t))
        .length;
    final total =
        shown.fold<double>(0, (sum, t) => sum + t.amountIn(widget.bucket));

    return Scaffold(
      backgroundColor: const Color(0xfff5f7fa),
      appBar: AppBar(
        title: Text(widget.title ?? widget.bucket.label),
        actions: [
          IconButton(
            tooltip: 'Manage categories',
            icon: const Icon(Icons.tune),
            onPressed: _openManager,
          ),
        ],
      ),
      body: Column(
        children: [
          // ---- Summary header ----
          Container(
            width: double.infinity,
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  DateFormat('MMMM yyyy').format(widget.month),
                  style: TextStyle(color: Colors.grey.shade700),
                ),
                const SizedBox(height: 4),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      _money.format(total),
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        color: _bucketColor,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '${shown.length} bank transaction${shown.length == 1 ? '' : 's'}',
                        style: TextStyle(color: Colors.grey.shade700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _searchCtl,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Search payee, amount or category',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              _searchCtl.clear();
                              setState(() => _query = '');
                            },
                          ),
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      if (reviewCount > 0)
                        _filterChip(
                          'Suggested ($reviewCount)',
                          BucketFilter.review,
                        ),
                      _filterChip(
                        'To categorize ($uncategorizedCount)',
                        BucketFilter.uncategorized,
                      ),
                      _filterChip(
                        'Done ($categorizedCount)',
                        BucketFilter.categorized,
                      ),
                      _filterChip('All (${all.length})', BucketFilter.all),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_filter == BucketFilter.review)
            Container(
              width: double.infinity,
              color: AppColors.primarySoft,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  Icon(Icons.auto_awesome,
                      size: 16, color: AppColors.primaryDark),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _learned == 0
                          ? 'Suggested by the categorizer. Your decisions teach it.'
                          : 'Learning from your decisions: $_learned this session',
                      style: TextStyle(color: AppColors.primaryDark),
                    ),
                  ),
                  if (approvable > 0)
                    TextButton.icon(
                      onPressed: _busy.isEmpty ? _approveAllHigh : null,
                      icon: const Icon(Icons.done_all),
                      label: Text('Approve $approvable high-confidence'),
                    ),
                ],
              ),
            ),
          const Divider(height: 1),

          // ---- List ----
          Expanded(
            child: shown.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _emptyMessage,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey.shade700),
                          ),
                          if (_filter == BucketFilter.uncategorized &&
                              categorizedCount > 0)
                            TextButton(
                              onPressed: () => setState(
                                () => _filter = BucketFilter.categorized,
                              ),
                              child: const Text('View categorized'),
                            ),
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: shown.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, i) => _row(shown[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(String label, BucketFilter value) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: _filter == value,
        onSelected: (_) => setState(() => _filter = value),
      ),
    );
  }

  /// "Unit 2A · Jane Doe" for transactions allocated to a unit / tenant.
  String? _allocationLabel(ReappTransaction t) {
    final session = context.read<AppSession>();

    // Split into several categories: list the parts that belong here
    if (t.splits.length > 1) {
      final here = [
        for (final s in t.splits)
          if (s.bucket == widget.bucket.key)
            '${s.category} ${_money.format(s.amount)}',
      ];
      return '${t.splits.length} parts'
          '${here.isEmpty ? '' : ' · ${here.join(', ')}'}';
    }

    // One deposit applied to several units / tenants
    if (t.allocations.length > 1) {
      final names = [
        for (final a in t.allocations) session.unitCache[a.unitId]?.name ?? '',
      ].where((n) => n.isNotEmpty).toList();
      final extra = names.length > 2 ? ' +${names.length - 2}' : '';
      return '${t.allocations.length} payments'
          '${names.isEmpty ? '' : ' · ${names.take(2).join(', ')}$extra'}';
    }

    final parts = <String>[
      if (t.unitId != null) session.unitCache[t.unitId]?.name ?? '',
      if (t.tenantId != null) session.tenantCache[t.tenantId]?.name ?? '',
    ].where((p) => p.isNotEmpty).toList();

    if (parts.isEmpty && t.propertyId != null) {
      final name = session.propertyCache[t.propertyId]?.name;
      if (name != null && name.isNotEmpty) parts.add(name);
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  String _categoryLabel(ReappTransaction t) {
    final sub = (t.subcategory ?? '').trim();
    final category = t.category.trim().isEmpty ? 'Categorized' : t.category;
    return sub.isEmpty ? category : '$category · $sub';
  }

  Widget _row(ClassifiedBankTransaction item) {
    final tx = item.tx;
    final moneyIn = FinanceClassifier.isMoneyIn(tx);
    final linked = item.categorizedAs;
    final shownAmount = item.amountIn(widget.bucket);
    final partOfBank = item.isSplit && shownAmount != tx.amount.abs();
    final where = linked == null ? null : _allocationLabel(linked);

    // One status line, whatever the state: done, suggested, or waiting.
    final Widget status = linked != null
        ? _pill(
            Icons.check_circle_outline,
            [_categoryLabel(linked), if (where != null) where].join(' · '),
            Colors.green.shade700)
        : (_isReview(item)
            ? _pill(
                Icons.auto_awesome,
                'Suggested: ${item.suggestion!.label} · '
                '${(item.suggestion!.confidence * 100).round()}%',
                AppColors.primaryDark)
            : _pill(Icons.label_outline, 'Needs a category', Colors.orange.shade800));

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: Colors.grey.shade300),
      ),
      child: ListTile(
        onTap: () => _categorize(item),
        contentPadding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
        leading: CircleAvatar(
          backgroundColor: moneyIn ? Colors.green.shade50 : Colors.red.shade50,
          child: Icon(
            moneyIn ? Icons.arrow_downward : Icons.arrow_upward,
            color: moneyIn ? Colors.green : Colors.red,
            size: 20,
          ),
        ),
        title: Text(
          tx.merchantName.isNotEmpty ? tx.merchantName : tx.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 2),
            Text(
              [
                _dateFmt.format(tx.date),
                if (tx.pending) 'Pending at bank',
                if (tx is BankTransaction && tx.accountLabel.isNotEmpty) tx.accountLabel,
              ].join(' · '),
              style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
            ),
            const SizedBox(height: 6),
            status,
            if (linked?.reviewReason != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    _pill(Icons.fact_check_outlined, 'Check: ${linked!.reviewReason}',
                        Colors.orange.shade800),
                    TextButton(
                      onPressed: _busy.contains(tx.transactionId)
                          ? null
                          : () => _confirmReview(item),
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      child: const Text('Looks right'),
                    ),
                  ],
                ),
              ),
            if (linked == null && _isReview(item)) ..._reviewActions(item),
          ],
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              '${moneyIn ? '+' : '-'} ${_money.format(shownAmount)}',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
                color: moneyIn ? Colors.green : Colors.red,
              ),
            ),
            if (partOfBank)
              Text(
                'of ${_money.format(tx.amount.abs())}',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
              ),
          ],
        ),
      ),
    );
  }

  /// One short line about why it was suggested, then Approve / more.
  List<Widget> _reviewActions(ClassifiedBankTransaction item) {
    final s = item.suggestion!;
    final busy = _busy.contains(item.tx.transactionId);
    final quick = _canQuickApprove(item);
    final detail = describeSuggestedPayment(s, context.read<AppSession>()) ??
        describeSuggestedSplit(s) ??
        (s.reasons.isNotEmpty ? s.reasons.first : null);
    final warning = s.splitWarning ?? s.payment?.warning;
    final approveLabel = !quick
        ? 'Review'
        : (s.isSplit
            ? 'Approve split'
            : (s.payment == null
                ? 'Approve'
                : (s.payment!.isLink ? 'Approve & link' : 'Approve & add payment')));

    return [
      if (detail != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(detail,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
        ),
      if (warning != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(warning,
              style: TextStyle(fontSize: 12, color: Colors.orange.shade800)),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 14)),
              onPressed: busy ? null : () => _approve(item),
              child: busy
                  ? const SizedBox(
                      width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(approveLabel),
            ),
            PopupMenuButton<String>(
              enabled: !busy,
              tooltip: 'More',
              icon: const Icon(Icons.more_horiz),
              onSelected: (v) {
                if (v == 'change') _categorize(item);
                if (v == 'dismiss') _dismiss(item);
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                    value: 'change',
                    child: MenuRow(Icons.edit_outlined, 'Choose a different category')),
                PopupMenuItem(
                    value: 'dismiss',
                    child: MenuRow(Icons.thumb_down_alt_outlined, 'Not right, dismiss')),
              ],
            ),
          ],
        ),
      ),
    ];
  }

  /// Icon + text so status never relies on color alone.
  Widget _pill(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              text,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

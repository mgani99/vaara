import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:my_app/finance/controller/transaction_category_controller.dart';
import 'package:my_app/finance/domain/categorizer_status.dart';
import 'package:my_app/finance/domain/month_status.dart';
import 'package:my_app/finance/domain/financial_dashboard_summary.dart';
import 'package:my_app/finance/model/financial_repository.dart';
import 'package:my_app/finance/model/transaction_category_repository.dart';
import 'package:my_app/finance/model/categorizer_status_repository.dart';
import 'package:my_app/finance/model/month_status_repository.dart';
import 'package:my_app/finance/model/suggestion_repository.dart';
import 'package:my_app/finance/view/link_bank_card.dart';
import 'package:my_app/finance/view/remove_month_data_dialog.dart';
import 'package:my_app/finance/domain/bank_overview.dart';
import 'package:my_app/finance/view/ai_learning_button.dart';
import 'package:my_app/finance/view/banking_tab.dart';
import 'package:my_app/finance/view/retrain_dialog.dart';
import 'package:my_app/finance/model/transaction_repository.dart';
import 'package:my_app/finance/service/transaction_categorization_service.dart';
import 'package:my_app/payments/service/payment_service.dart';
import 'package:my_app/finance/view/all_accounts_page.dart';
import 'package:my_app/finance/view/finance_overview.dart';
import 'package:my_app/finance/view/cash_entry_sheet.dart';
import 'package:my_app/finance/view/expense_report_page.dart';
import 'package:my_app/finance/view/off_bank_page.dart';
import 'package:my_app/finance/view/relink_repair.dart';
import 'package:my_app/receipts/view/contractor_payments_page.dart';
import 'package:my_app/finance/view/transaction_category_manager_page.dart';
import 'package:my_app/portfolio/model/linked_bank_repository.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';
import 'package:provider/provider.dart';

import '../../banktransaction/view/transaction_view_page.dart';
import 'package:my_app/theme/brand_header.dart';
import 'package:my_app/theme/menu_row.dart';

// FinancialDashboardSummary now lives in finance/domain only. Re-exported so
// existing imports of this page (e.g. LinkedBankRepository) keep working.
export 'package:my_app/finance/domain/financial_dashboard_summary.dart';

class FinancialDashboardPage extends StatefulWidget {
  const FinancialDashboardPage({super.key});

  @override
  State<FinancialDashboardPage> createState() =>
      _FinancialDashboardPageState();
}

class _FinancialDashboardPageState extends State<FinancialDashboardPage> {
  late final FinancialRepository _financialRepo;
  late final TransactionCategoryController _categories;

  DateTime selectedMonth =
      DateTime(DateTime.now().year, DateTime.now().month, 1);

  FinancialDashboardSummary? summary;
  CategorizerStatus? _status;
  final _statusRepo = CategorizerStatusRepository();
  final _monthRepo = MonthStatusRepository();
  Map<String, MonthStatus> _months = {};
  Map<String, String> _seen = {};
  bool loadingSummary = true;

  // Bank / account filter for the overview (null = all accounts).
  Set<String>? _accountFilter;
  List<BankItem> _bankItems = [];
  // True once the bank list has been read, so "no bank linked" is not shown
  // while it is still loading.
  bool _banksLoaded = false;
  String? loadError;

  // Ignore responses that arrive after the user has moved to another month.
  int _loadToken = 0;

  bool _isSearching = false;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();

    // "Categorized" = the user has created a transaction from the bank
    // transaction, so the dashboard merges both sources.
    _financialRepo = FinancialRepository(
      linkedBankRepository: context.read<LinkedBankRepository>(),
      transactionRepository: TransactionRepository(),
      suggestionRepository: SuggestionRepository(),
    );

    // Categories (Rent, Maintenance, ...) shared by the picker and manager.
    // Defaults are created the first time an organization opens this page.
    _categories = TransactionCategoryController(
      repository: TransactionCategoryRepository(),
      session: context.read<AppSession>(),
    )..load();

    _loadBankItems();
    _loadDashboard();
  }

  Future<void> _loadBankItems() async {
    final orgId = context.read<AppSession>().activeOrgId;
    if (orgId == null) return;
    try {
      final items =
          await context.read<LinkedBankRepository>().loadBankingOverview(orgId);
      if (!mounted) return;
      setState(() {
        _bankItems = items;
        _banksLoaded = true;
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _searchController.dispose();
    _categories.dispose();
    super.dispose();
  }

  /// Loads the selected month. Also returns the summary so a drill-down
  /// screen can refresh itself after a transaction was categorized.
  Future<FinancialDashboardSummary?> _loadDashboard({bool force = false}) async {
    final orgId = context.read<AppSession>().activeOrgId;
    if (orgId == null) {
      setState(() {
        loadingSummary = false;
        loadError = 'No active organization selected.';
      });
      return null;
    }

    final token = ++_loadToken;

    try {
      final result = await _financialRepo.buildFinancialDashboardSummary(
        orgId: orgId,
        month: selectedMonth,
        force: force,
        accountIds: _accountFilter,
      );

      if (!mounted || token != _loadToken) return null;

      setState(() {
        summary = result;
        loadingSummary = false;
        loadError = null;
      });
      _loadStatus(orgId, token);
      _loadMonthStatus(orgId, token, selectedMonth, result);
      return result;
    } catch (e) {
      if (!mounted || token != _loadToken) return null;

      setState(() {
        loadingSummary = false;
        loadError = 'Could not load financials: $e';
      });
      return null;
    }
  }

  /// Refreshes the counts of the opened month and reads the other months, so
  /// the Overview can point at earlier months that still need work.
  Future<void> _loadMonthStatus(
    String orgId,
    int token,
    DateTime month,
    FinancialDashboardSummary s,
  ) async {
    final userId = context.read<AppSession>().user?.userId.toString() ?? '';
    final all = await _monthRepo.fetchRecent(orgId);
    final seen =
        userId.isEmpty ? <String, String>{} : await _monthRepo.fetchSeen(orgId, userId);

    final key = MonthStatus.keyOf(month);
    final stored = all[key];
    final live = await _monthRepo.saveLive(
      orgId,
      month,
      s,
      keepNewestDownload: stored?.newestDownload ?? '',
    );
    if (live != null) all[key] = live;
    if (userId.isNotEmpty && (stored?.newestDownload ?? '').isNotEmpty) {
      await _monthRepo.markSeen(orgId, userId, month, stored!.newestDownload);
    }

    if (!mounted || token != _loadToken) return;
    setState(() {
      _months = all;
      _seen = seen;
    });
  }

  /// How much the AI has learned. Never blocks or breaks the dashboard.
  Future<void> _loadStatus(String orgId, int token) async {
    final status = await _statusRepo.fetch(orgId);
    if (!mounted || token != _loadToken) return;
    setState(() => _status = status);
  }

  /// Asks the categorizer to learn again, then reloads the month so new
  /// suggestions show up.
  Future<void> _retrain() async {
    final session = context.read<AppSession>();
    final orgId = session.activeOrgId;
    if (orgId == null) return;

    final done = await showRetrainDialog(
      context,
      orgId: orgId,
      month: selectedMonth,
      userId: session.user?.userId.toString(),
    );
    if (done == true && mounted) await _loadDashboard();
  }

  /// Bank accounts used to be a tab; now they open from the menu.
  Future<void> _openBanking({bool link = false}) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: const Color(0xfff5f7fa),
          appBar: AppBar(title: const Text('Bank accounts')),
          body: FinancialBankingTab(linkOnOpen: link),
        ),
      ),
    );
    if (!mounted) return;
    // Accounts may have been linked, removed or hidden.
    _loadBankItems();
    setState(() {
      loadingSummary = true;
      loadError = null;
    });
    _loadDashboard(force: true);
  }

  /// One account's month, loaded without touching what the overview shows.
  Future<FinancialDashboardSummary?> _loadAccountMonth(
      DateTime month, Set<String> accountIds,
      {bool force = false}) async {
    final orgId = context.read<AppSession>().activeOrgId;
    if (orgId == null) return null;
    return _financialRepo.buildFinancialDashboardSummary(
      orgId: orgId,
      month: month,
      force: force,
      accountIds: accountIds,
    );
  }

  /// Every linked account and Cash, each opening its own activity.
  Future<void> _openAllAccounts() async {
    await _loadBankItems(); // accounts may have changed in the Banking tab
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AllAccountsPage(
          banks: _bankItems,
          month: selectedMonth,
          categories: _categories,
          loadBankMonth: _loadAccountMonth,
          onManageBanks: () => _openBanking(),
        ),
      ),
    );
    if (!mounted) return;
    _loadDashboard(force: true); // something may have been categorized
  }

  void _goToThisMonth() {
    final now = DateTime.now();
    setState(() {
      selectedMonth = DateTime(now.year, now.month, 1);
      loadingSummary = true;
      loadError = null;
    });
    _loadDashboard();
  }

  bool get _isCurrentMonth {
    final now = DateTime.now();
    return selectedMonth.year == now.year && selectedMonth.month == now.month;
  }

  void _openCategoryManager() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TransactionCategoryManagerPage(
          controller: _categories,
        ),
      ),
    );
  }

  Future<void> _addCash() async {
    final ok = await showCashEntrySheet(context,
        categories: _categories, date: selectedMonth);
    if (ok) _loadDashboard(force: true);
  }

  void _openExpenseReport() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            ExpenseReportPage(categories: _categories, month: selectedMonth),
      ),
    ).then((_) => _loadDashboard(force: true));
  }

  void _openOffBank() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            OffBankPage(categories: _categories, month: selectedMonth),
      ),
    ).then((_) => _loadDashboard(force: true));
  }

  /// Bank deposits an earlier version saved as charges: count, confirm, fix.
  Future<void> _repairDeposits() async {
    final service = TransactionCategorizationService(
      session: context.read<AppSession>(),
      payments: context.read<PaymentService>(),
      transactions: TransactionRepository(),
    );
    final messenger = ScaffoldMessenger.of(context);
    try {
      final found = await service.findDepositsSavedAsCharges();
      if (!mounted) return;
      if (found.isEmpty) {
        messenger.showSnackBar(const SnackBar(
            content: Text('No bank deposits are saved as charges.')));
        return;
      }
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Fix deposits saved as charges?'),
          content: Text(
              '${found.length} payment${found.length == 1 ? '' : 's'} created '
              'from bank deposits ${found.length == 1 ? 'is' : 'are'} stored as '
              'charges. They will be changed to received payments. Amounts and '
              'balances stay the same.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Cancel')),
            TextButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('Fix')),
          ],
        ),
      );
      if (yes != true) return;
      final n = await service.repairDepositsSavedAsCharges();
      messenger.showSnackBar(SnackBar(content: Text('Fixed $n payments.')));
      _loadDashboard(force: true);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not fix: $e')));
    }
  }

  bool get _canGoNext {
    final now = DateTime.now();
    return selectedMonth.isBefore(DateTime(now.year, now.month, 1));
  }

  /// Income - expenses - debt service for the month (null while loading).
  double? get _netPl {
    final s = summary;
    if (loadingSummary || s == null) return null;
    return s.totalIncome - s.totalExpenses - s.totalDebt;
  }

  void _changeMonth(int delta) {
    final next = DateTime(selectedMonth.year, selectedMonth.month + delta, 1);
    final now = DateTime.now();
    if (next.isAfter(DateTime(now.year, now.month, 1))) return;

    setState(() {
      selectedMonth = next;
      loadingSummary = true;
      loadError = null;
    });
    _loadDashboard();
  }

  /// Delete the bank transactions imported for the month being viewed.
  Future<void> _removeMonthData() async {
    final removed = await showRemoveMonthData(context, selectedMonth);
    if (!removed || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Bank data removed.')));
    setState(() {
      loadingSummary = true;
      loadError = null;
    });
    _loadDashboard(force: true);
  }

  /// The overview, with a "Link bank" card on top while no bank is linked.
  Widget _overviewTab() {
    final body = _overviewBody();
    if (!_banksLoaded || _bankItems.isNotEmpty) return body;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: LinkBankCard(onLink: () => _openBanking(link: true)),
            ),
          ),
        ),
        Expanded(child: body),
      ],
    );
  }

  Widget _overviewBody() {
    if (loadingSummary) {
      return const Center(child: CircularProgressIndicator());
    }

    if (loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(loadError!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () {
                  setState(() {
                    loadingSummary = true;
                    loadError = null;
                  });
                  _loadDashboard();
                },
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    final s = summary;
    if (s == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final tab = FinancialOverviewTab(
      summary: s,
      month: selectedMonth,
      categories: _categories,
      onExpenseReport: _openExpenseReport,
      onAllAccounts: _openAllAccounts,
      reload: _loadDashboard,
      onRefresh: () async {
        await _loadDashboard(force: true); // pull to refresh skips the cache
      },
    );

    return tab;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xfff5f7fa),
      floatingActionButton: (summary == null ||
              loadingSummary ||
              loadError != null ||
              (_banksLoaded && _bankItems.isEmpty))
          ? null
          : AiLearningButton(status: _status, onTrain: _retrain),
      body: Column(
          children: [
            _FinancialHeader(
              netPl: _netPl,
              selectedMonth: selectedMonth,
              isSearching: _isSearching,
              searchController: _searchController,
              canGoNext: _canGoNext,
              onSearchToggle: () {
                setState(() {
                  if (_isSearching) {
                    _searchController.clear();
                  }
                  _isSearching = !_isSearching;
                });
              },
              onPreviousMonth: () => _changeMonth(-1),
              onNextMonth: () => _changeMonth(1),
              onManageCategories: _openCategoryManager,
              onAddCash: _addCash,
              onExpenseReport: _openExpenseReport,
              onOffBank: _openOffBank,
              onRepairDeposits: _repairDeposits,
              onRelinkDeposits: () async {
                if (await runRelinkRepair(context)) _loadDashboard(force: true);
              },
              onRetrain: _retrain,
              onOpenBanking: _openBanking,
              onRemoveMonth: _removeMonthData,
              isCurrentMonth: _isCurrentMonth,
              onThisMonth: _goToThisMonth,
            ),
            Expanded(child: _overviewTab()),
          ],
      ),
    );
  }
}

class _FinancialHeader extends StatelessWidget {
  final double? netPl;
  final DateTime selectedMonth;
  final bool isSearching;
  final TextEditingController searchController;
  final bool canGoNext;

  final VoidCallback onSearchToggle;
  final VoidCallback onPreviousMonth;
  final VoidCallback onNextMonth;
  final VoidCallback onManageCategories;
  final VoidCallback onAddCash;
  final VoidCallback onExpenseReport;
  final VoidCallback onOffBank;
  final VoidCallback onRepairDeposits;
  final VoidCallback onRelinkDeposits;
  final VoidCallback onRetrain;
  final VoidCallback onOpenBanking;
  final VoidCallback onRemoveMonth;
  final bool isCurrentMonth;
  final VoidCallback onThisMonth;

  const _FinancialHeader({
    required this.netPl,
    required this.selectedMonth,
    required this.isSearching,
    required this.searchController,
    required this.canGoNext,
    required this.onSearchToggle,
    required this.onPreviousMonth,
    required this.onNextMonth,
    required this.onManageCategories,
    required this.onAddCash,
    required this.onExpenseReport,
    required this.onOffBank,
    required this.onRepairDeposits,
    required this.onRelinkDeposits,
    required this.onRetrain,
    required this.onOpenBanking,
    required this.onRemoveMonth,
    required this.isCurrentMonth,
    required this.onThisMonth,
  });

  @override
  Widget build(BuildContext context) {
    final monthName = DateFormat('MMMM yyyy').format(selectedMonth);

    return Column(
      children: [
        BrandHeader(
          title: 'Financials',
          maxWidth: 1000,
          searchField: isSearching
              ? BrandSearchField(
                  controller: searchController,
                  hint: 'Search financials...',
                )
              : null,
          actions: [
            IconButton(
              tooltip: isSearching ? 'Close search' : 'Search',
              icon: Icon(isSearching ? Icons.clear : Icons.search, size: 22),
              onPressed: onSearchToggle,
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert),
              onSelected: (value) {
                switch (value) {
                  case 'expenseReport':
                    onExpenseReport();
                    break;
                  case 'offBank':
                    onOffBank();
                    break;
                  case 'report1099':
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const ContractorPaymentsPage()),
                    );
                    break;
                  case 'banking':
                    onOpenBanking();
                    break;
                  case 'removeMonth':
                    onRemoveMonth();
                    break;
                  case 'manageCategories':
                    onManageCategories();
                    break;
                  case 'retrain':
                    onRetrain();
                    break;
                }
              },
              itemBuilder: (context) => const [
                PopupMenuItem(
                    value: 'banking',
                    child: MenuRow(Icons.account_balance_outlined, 'Bank accounts')),
                PopupMenuItem(
                    value: 'offBank',
                    child: MenuRow(Icons.payments_outlined, 'Cash & not on bank')),
                PopupMenuItem(
                    value: 'expenseReport',
                    child: MenuRow(Icons.bar_chart_outlined, 'Expense report')),
                PopupMenuItem(
                    value: 'report1099',
                    child: MenuRow(Icons.description_outlined, '1099 contractor report')),
                PopupMenuItem(
                    value: 'manageCategories',
                    child: MenuRow(Icons.category_outlined, 'Manage categories')),
                PopupMenuDivider(),
                PopupMenuItem(
                    value: 'retrain',
                    child: MenuRow(Icons.auto_awesome_outlined, 'Retrain categorizer')),
                PopupMenuItem(
                    value: 'removeMonth',
                    child: MenuRow(Icons.delete_outline, 'Remove bank data for this month',
                        danger: true)),
              ],
            ),
          ],
        ),
        Container(
      color: const Color(0xfff5f7fa),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        children: [
          // ------------------------------------------------
          // MONTH NAVIGATION
          // ------------------------------------------------
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'Previous month',
                  icon: const Icon(Icons.chevron_left),
                  onPressed: onPreviousMonth,
                ),
                Expanded(
                  child: Column(
                    children: [
                      Text(
                        monthName,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                      if (!isCurrentMonth)
                        GestureDetector(
                          onTap: onThisMonth,
                          child: const Padding(
                            padding: EdgeInsets.only(top: 2),
                            child: Text(
                              'Back to this month',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Next month',
                  icon: const Icon(Icons.chevron_right),
                  onPressed: canGoNext ? onNextMonth : null,
                ),
              ],
            ),
            const Divider(height: 1),
            // Net P&L  (income - expenses - debt service)
            _NetPlStrip(value: netPl),
              ],
            ),
          ),
        ],
      ),
        ),
      ],
    );
  }
}

/// One card per bucket. Every part is tappable:
///  - header      -> all bank transactions of the month for this bucket
///  - Categorized -> same list, filtered to categorized
///  - Uncategorized -> same list, filtered to uncategorized
class FinancialCategorySection extends StatelessWidget {
  final String title;
  final double total;
  final double categorizedAmount;
  final int categorizedCount;
  final double uncategorizedAmount;
  final int uncategorizedCount;
  final Color color;
  final VoidCallback onTap;
  final VoidCallback onCategorizedTap;
  final VoidCallback onUncategorizedTap;

  /// Uncategorized items that have a suggestion waiting for approval.
  final double reviewAmount;
  final int reviewCount;
  final VoidCallback? onReviewTap;

  /// Replaces "Review and categorize transactions" under the title.
  final String? subtitle;
  final bool showUncategorized;
  final bool showProgress;

  const FinancialCategorySection({
    super.key,
    required this.title,
    required this.total,
    required this.categorizedAmount,
    required this.categorizedCount,
    required this.uncategorizedAmount,
    required this.uncategorizedCount,
    required this.color,
    required this.onTap,
    required this.onCategorizedTap,
    required this.onUncategorizedTap,
    this.reviewAmount = 0,
    this.reviewCount = 0,
    this.onReviewTap,
    this.subtitle,
    this.showUncategorized = true,
    this.showProgress = true,
  });

  static final _money = NumberFormat.currency(symbol: '\$', decimalDigits: 0);

  @override
  Widget build(BuildContext context) {
    final percent =
        total == 0 ? 0.0 : (categorizedAmount / total).clamp(0.0, 1.0);

    return Material(
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: Colors.grey.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header (tap = all bank transactions for this bucket)
          InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle ?? 'Review and categorize transactions',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    _money.format(total),
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: color,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.chevron_right, color: Colors.grey.shade600),
                ],
              ),
            ),
          ),

          const Divider(height: 1),

          _tapRow(
            label: 'Categorized ($categorizedCount)',
            amount: categorizedAmount,
            labelColor: Colors.black87,
            amountColor: color,
            onTap: onCategorizedTap,
          ),

          if (reviewCount > 0 && onReviewTap != null)
            _tapRow(
              label: 'To review ($reviewCount)',
              amount: reviewAmount,
              labelColor: AppColors.primaryDark,
              onTap: onReviewTap!,
            ),

          if (showUncategorized)
            _tapRow(
              label: 'Uncategorized ($uncategorizedCount)',
              amount: uncategorizedAmount,
              labelColor: uncategorizedCount > 0
                  ? AppColors.primaryDark
                  : Colors.black54,
              onTap: onUncategorizedTap,
            ),

          if (!showProgress)
            const SizedBox(height: 4)
          else
            Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(
                  value: percent,
                  minHeight: 8,
                  backgroundColor: Colors.grey.shade200,
                  valueColor: AlwaysStoppedAnimation(color),
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 6),
                Text(
                  '${(percent * 100).toStringAsFixed(0)}% categorized',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tapRow({
    required String label,
    required double amount,
    required Color labelColor,
    required VoidCallback onTap,
    Color? amountColor,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: labelColor,
                ),
              ),
            ),
            Text(
              _money.format(amount),
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: amountColor,
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right, size: 18, color: Colors.grey.shade600),
          ],
        ),
      ),
    );
  }
}

class FinancialReportsTab extends StatelessWidget {
  const FinancialReportsTab({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: const [
        ReportCard(
          title: 'Expense Summary',
        ),
        ReportCard(
          title: 'Income Summary',
        ),
        ReportCard(
          title: 'Profit & Loss',
        ),
        ReportCard(
          title: 'Cash Flow',
        ),
      ],
    );
  }
}
class ReportCard extends StatelessWidget {
  final String title;

  const ReportCard({
    super.key,
    required this.title,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: const Icon(Icons.description_outlined),
        title: Text(title),
        trailing: const Icon(
          Icons.chevron_right,
        ),
      ),
    );
  }
}

/// "Net P&L" right under the month: income - expenses - debt service.
class _NetPlStrip extends StatelessWidget {
  final double? value;
  const _NetPlStrip({required this.value});

  @override
  Widget build(BuildContext context) {
    final v = value;
    final color = v == null
        ? AppColors.muted
        : v < 0
            ? AppColors.danger
            : AppColors.positive;
    final text = v == null
        ? '—'
        : '${v < 0 ? '−' : ''}${NumberFormat.currency(symbol: '\$').format(v.abs())}';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Net P&L',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
                Text(
                  'Income − expenses − debt service',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: AppColors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              text,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

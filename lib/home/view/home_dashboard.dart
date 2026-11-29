import 'package:flutter/material.dart';
import 'package:my_app/theme/org_badge.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import 'package:my_app/session/app_data.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/portfolio/view/add_portfolio_page.dart';
import 'package:my_app/profile/view/profile_settings_page.dart';
import 'package:my_app/theme/app_colors.dart';
import '../../portfolio/model/portfolio_repository.dart';
import '../../esign/view/signing_inbox_banner.dart';
import '../../legal/view/legal_cases_card.dart';
import '../../notifications/view/notification_bell.dart';
import '../../property/view/expense_outlier.dart';
import '../../route/route_constants.dart';
import 'package:my_app/theme/brand_header.dart';
import 'package:my_app/home/view/maintenance_card.dart';
import 'package:my_app/finance/model/transaction_repository.dart';
import 'package:my_app/payments/service/payment_service.dart';
import 'package:my_app/finance/controller/transaction_category_controller.dart';
import 'package:my_app/finance/model/transaction_category_repository.dart';
import 'package:my_app/finance/view/expense_report_page.dart';
import 'package:my_app/finance/view/off_bank_page.dart';
import 'package:my_app/home/controller/navbar_controller.dart';
import 'package:my_app/property/view/property_dashboard.dart';
import 'package:my_app/reminders/controller/reminders_controller.dart';
import 'package:my_app/reminders/domain/reminder_models.dart';
import 'package:my_app/reminders/view/reminders_page.dart';
import 'package:my_app/tasks/controller/tasks_controller.dart';
import 'package:my_app/tasks/view/tasks_page.dart';

class HomeDashboard extends StatefulWidget {
  const HomeDashboard({super.key});

  @override
  State<HomeDashboard> createState() => _HomeDashboardState();
}

class _HomeDashboardState extends State<HomeDashboard> {
  static final _money = NumberFormat.currency(symbol: '\$', decimalDigits: 0);

  /// The portfolio being switched to (shows a spinner on its pill).
  String? _switchingTo;

  // Collapsible lists: closed until the person taps the header.
  bool _owingOpen = false;

  final RemindersController _reminders = RemindersController();
  TasksController? _tasks;

  @override
  void dispose() {
    _tasks?.dispose();
    _reminders.dispose();
    super.dispose();
  }

  /// Switches the bottom-bar tab with this label (no-op if the role has none).
  void _goTab(String label) {
    final nav = context.read<NavBarController>();
    final tabs = nav.destinations(context.read<AppSession>());
    final i = tabs.indexWhere((t) => t.label == label);
    if (i >= 0) nav.onTap(i);
  }

  void _goVacant() {
    PropertyDashboard.vacantOnlyRequest.value = true;
    _goTab('Properties');
  }

  void _openExpenseYear() {
    final session = context.read<AppSession>();
    final cats = TransactionCategoryController(
      repository: TransactionCategoryRepository(),
      session: session,
    )..load();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ExpenseReportPage(
            categories: cats, month: DateTime.now(), yearView: true),
      ),
    );
  }

  void _openExpenseMonth() {
    final session = context.read<AppSession>();
    final cats = TransactionCategoryController(
      repository: TransactionCategoryRepository(),
      session: session,
    )..load();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            ExpenseReportPage(categories: cats, month: DateTime.now()),
      ),
    );
  }

  void _openReminderTarget(SystemReminder s) {
    switch (s.target) {
      case ReminderTarget.properties:
        _goTab('Properties');
      case ReminderTarget.propertiesVacant:
        _goVacant();
      case ReminderTarget.rents:
        _goTab('Rents');
      case ReminderTarget.finance:
        _goTab('Finance');
      case ReminderTarget.issues:
        _goTab('Maintenance');
    }
  }

  void _openReminders(List<SystemReminder> system) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RemindersPage(
          controller: _reminders,
          system: system,
          onOpen: (s) {
            Navigator.pop(context); // back to Home, then go to the page
            _openReminderTarget(s);
          },
        ),
      ),
    );
  }

  // Overview / Finance toggle. Finance numbers load the first time they are shown.
  bool _showFinance = false;
  bool _finLoading = false;
  bool _finError = false;
  String? _finOrg;
  double _ytdIncome = 0;
  double? _ytdExpense; // null = expenses could not be loaded

  // Rent collected card: read from the database like the Rents tab does, not from
  // the sign-in cache (which is not refreshed when payments change elsewhere).
  String? _rentOrg;
  bool _rentLoading = false;
  List<PaymentModel>? _rentPayments;
  Map<String, MonthlyLedgerModel>? _rentLedger;

  Future<void> _loadRent(String orgId) async {
    if (_rentLoading) return;
    _rentLoading = true;
    _rentOrg = orgId;
    try {
      final session = context.read<AppSession>();
      final now = DateTime.now();
      final payments =
          await context.read<PaymentService>().getPaymentsForMonth(orgId, now.year, now.month);
      final ledger =
          await session.getMonthlyLedger(orgId, DateTime(now.year, now.month - 1, 1));
      if (!mounted) return;
      setState(() {
        _rentPayments =
            payments.where((p) => !p.isDeleted && p.status != 'void').toList();
        _rentLedger = ledger;
      });
    } catch (_) {
      // keep showing the cached numbers
    } finally {
      _rentLoading = false;
    }
  }

  /// Year-to-date rent received (payments) and categorized expenses.
  Future<void> _loadFinance(String orgId) async {
    if (_finLoading) return;
    setState(() {
      _finLoading = true;
      _finError = false;
      _finOrg = orgId;
    });
    try {
      final payments = context.read<PaymentService>();
      final now = DateTime.now();
      final months = await Future.wait([
        for (var m = 1; m <= now.month; m++)
          payments.getPaymentsForMonth(orgId, now.year, m),
      ]);
      var income = 0.0;
      for (final list in months) {
        for (final p in list) {
          if (p.paymentType == 'Rent' && p.transactionType == 'credit') {
            income += p.amount;
          }
        }
      }
      double? expense = 0;
      try {
        // This year only (not every year on record).
        final txs = await TransactionRepository().getTransactionsInRange(
          orgId: orgId,
          from: DateTime(now.year, 1, 1),
          to: now,
        );
        for (final tx in txs) {
          if (tx.splits.length > 1) {
            for (final part in tx.splits) {
              if (part.bucket == 'expense') expense = expense! + part.amount;
            }
          } else if (tx.bucket == 'expense') {
            expense = expense! + tx.amount;
          }
        }
      } catch (_) {
        expense = null;
      }
      if (!mounted) return;
      setState(() {
        _ytdIncome = income;
        _ytdExpense = expense;
        _finLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _finLoading = false;
        _finError = true;
      });
    }
  }

  String _compact(double v) {
    final a = v.abs();
    if (a >= 1e6) return '\$${(v / 1e6).toStringAsFixed(a >= 1e7 ? 0 : 2)}M';
    if (a >= 1e4) return '\$${(v / 1e3).toStringAsFixed(0)}K';
    return _money.format(v);
  }

  List<_Kpi> _financeKpis(AppSession session, List properties) {
    var value = 0.0;
    var valued = 0;
    for (final p in properties) {
      final v = session.valuationCache[p.propertyId]?.currentValue;
      if (v != null) {
        value += v;
        valued++;
      }
    }
    String money(double? v) => _finLoading
        ? '…'
        : (_finError || v == null)
            ? '—'
            : _compact(v);
    final expense = _ytdExpense;
    final canRoi = !_finLoading && !_finError && expense != null && value > 0;
    final roi = canRoi ? (_ytdIncome - expense) / value * 100 : null;

    return [
      _Kpi(Icons.account_balance_outlined, 'Property value',
          valued == 0 ? '—' : _compact(value),
          onTap: () => _goTab('Properties')),
      _Kpi(Icons.trending_up, 'YTD income', money(_ytdIncome),
          onTap: () => _goTab('Finance')),
      _Kpi(Icons.trending_down, 'YTD expense', money(expense),
          iconColor: AppColors.danger,
          iconBg: AppColors.dangerSoft,
          onTap: _openExpenseYear),
      _Kpi(
        Icons.percent,
        'ROI',
        roi == null ? (_finLoading ? '…' : '—') : '${roi.toStringAsFixed(1)}%',
        tone: roi == null
            ? null
            : (roi >= 0 ? AppColors.positive : AppColors.danger),
        onTap: () => _goTab('Finance'),
      ),
    ];
  }

  /// Straight to the Expense report or the cash / not-on-bank page.
  Widget _financeShortcuts(AppSession session) {
    void open(Widget Function(TransactionCategoryController c) page) {
      final cats = TransactionCategoryController(
        repository: TransactionCategoryRepository(),
        session: session,
      )..load();
      Navigator.push(context, MaterialPageRoute(builder: (_) => page(cats)));
    }

    Widget btn(IconData icon, String text, VoidCallback onTap) => Expanded(
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.primary,
              backgroundColor: AppColors.surface,
              side: const BorderSide(color: AppColors.border),
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            icon: Icon(icon, size: 18),
            label: Text(text, overflow: TextOverflow.ellipsis),
            onPressed: onTap,
          ),
        );

    final now = DateTime.now();
    return Row(
      children: [
        btn(Icons.receipt_long_outlined, 'Expense report',
            () => open((c) => ExpenseReportPage(categories: c, month: now))),
        const SizedBox(width: 10),
        btn(Icons.payments_outlined, 'Cash & not on bank',
            () => open((c) => OffBankPage(categories: c, month: now))),
      ],
    );
  }

  Widget _overviewToggle() {
    return SegmentedButton<bool>(
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        foregroundColor: AppColors.muted,
        selectedForegroundColor: Colors.white,
        selectedBackgroundColor: AppColors.brand,
        side: const BorderSide(color: AppColors.border),
      ),
      segments: const [
        ButtonSegment(
          value: false,
          icon: Icon(Icons.dashboard_outlined, size: 18),
          tooltip: 'Overview',
        ),
        ButtonSegment(
          value: true,
          icon: Icon(Icons.payments_outlined, size: 18),
          tooltip: 'Finance',
        ),
      ],
      selected: {_showFinance},
      onSelectionChanged: (s) {
        final id = context.read<AppSession>().activeOrgId;
        setState(() => _showFinance = s.first);
        if (_showFinance && id != null && (_finOrg != id || _finError)) {
          _loadFinance(id);
        }
      },
    );
  }

  /// Makes [orgId] the active portfolio: stops the old portfolio's live
  /// listeners, looks up the user's role there (it can differ per portfolio),
  /// swaps the cached data and remembers the choice for the next sign-in.
  Future<void> _switchOrg(AppSession s, String orgId, String name) async {
    if (_switchingTo != null || s.activeOrgId == orgId) return;
    setState(() => _switchingTo = orgId);
    final messenger = ScaffoldMessenger.of(context);
    // Full-screen spinner above everything (tabs included) so nothing can
    // be tapped while the portfolio loads.
    final nav = Navigator.of(context, rootNavigator: true);
    var blocking = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      barrierColor: Colors.black38,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    );
    try {
      final userId = s.user!.userId.toString();
      await s.cacheSync.detachOrg();
      final role = await s.roleResolver.resolveRole(userId: userId, orgId: orgId);
      s.clearOrgScopedData();
      s.setActiveOrg(orgId);
      s.setActiveOrgName(name);
      s.setActiveRole(role);
      await s.loadOrgScopedData();
      await s.prefsRepo.setDefaultOrg(userId, orgId);
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not switch portfolio: $e')),
      );
    } finally {
      if (blocking) {
        blocking = false;
        if (nav.canPop()) nav.pop();
      }
      if (mounted) setState(() => _switchingTo = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<AppSession>();

    if (session.user == null || session.activeOrgId == null) {
      return const Center(child: CircularProgressIndicator());
    }

    if (!_rentLoading && _rentOrg != session.activeOrgId) {
      final id = session.activeOrgId!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadRent(id);
      });
    }

    if (_showFinance && !_finLoading && !_finError && _finOrg != session.activeOrgId) {
      final id = session.activeOrgId!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadFinance(id);
      });
    }

    // ------------------------------------------------------------
    // NUMBERS
    // ------------------------------------------------------------
    final units = session.unitCache.values.toList();
    final leases =
        session.currentLeaseCache.values
            .where((l) => !l.isDeleted && l.status != 'ended')
            .toList();
    final properties = session.propertyCache.values.toList();

    // The lease cache is keyed by lease id, so match on the unit id.
    final occupiedIds = {for (final l in leases) l.unitId};
    final vacantUnits =
        units.where((u) => !occupiedIds.contains(u.unitId)).toList();
    final totalUnits = units.length;
    final occupied = totalUnits - vacantUnits.length;
    final occupancy = totalUnits == 0 ? 0.0 : occupied / totalUnits;
    final monthlyRent =
        leases.fold<double>(0, (sum, l) => sum + l.rentAmount);

    final now = DateTime.now();
    final expiring = <({String unit, int days, String key})>[];
    for (final l in leases) {
      if (l.endDateEpoch <= 0) continue; // milliseconds since epoch
      final end = DateTime.fromMillisecondsSinceEpoch(l.endDateEpoch);
      final days = end.difference(now).inDays;
      if (days <= 30) {
        expiring.add((
          unit: session.unitCache[l.unitId]?.name ?? 'Unit',
          days: days,
          key: 'lease_${l.unitId}_${l.endDateEpoch}',
        ));
      }
    }
    expiring.sort((a, b) => a.days.compareTo(b.days));

    final rent = _rentStatus(session);
    final attention = <SystemReminder>[
      for (final e in expiring)
        SystemReminder(
          key: e.key,
          icon: Icons.event_busy,
          color: AppColors.danger,
          soft: AppColors.dangerSoft,
          title: e.unit,
          subtitle: e.days < 0
              ? 'Lease ended ${-e.days} day${e.days == -1 ? '' : 's'} ago'
              : e.days == 0
                  ? 'Lease ends today'
                  : 'Lease ends in ${e.days} day${e.days == 1 ? '' : 's'}',
          target: ReminderTarget.properties,
          actionLabel: 'Open',
        ),
      if (rent.owing.isNotEmpty)
        SystemReminder(
          key: 'rent_owing_${rent.month}',
          icon: Icons.pending_actions,
          color: AppColors.danger,
          soft: AppColors.dangerSoft,
          title:
              '${rent.owing.length} tenant${rent.owing.length == 1 ? '' : 's'} with a balance',
          subtitle:
              '${_money.format(rent.owing.fold<double>(0, (a, o) => a + o.due))} owing for ${rent.month}',
          target: ReminderTarget.rents,
          actionLabel: 'View rents',
        ),
      for (final u in vacantUnits)
        SystemReminder(
          key: 'vacant_${u.unitId}',
          icon: Icons.meeting_room_outlined,
          color: AppColors.warning,
          soft: AppColors.warningSoft,
          title: u.name,
          subtitle: [
            session.propertyCache[u.propertyId]?.name,
            'Vacant',
          ].whereType<String>().join(' · '),
          target: ReminderTarget.propertiesVacant,
          actionLabel: 'View vacant',
        ),
    ];

    final uid = session.user?.firebaseUid ?? '';
    _reminders.bind(session.activeOrgId, uid.isEmpty ? null : uid);
    final tasks = _tasks ??= TasksController(session: session);
    tasks.bind(session.activeOrgId);

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Column(
        children: [
          _header(context, session, attention),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1000),
                child: RefreshIndicator(
                  onRefresh: () async {
                    await _loadRent(session.activeOrgId!);
                    if (_showFinance) await _loadFinance(session.activeOrgId!);
                  },
                  child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
                  children: [
                const SigningInboxBanner(),
                _label('PORTFOLIOS'),
                const SizedBox(height: 10),
                _portfolios(context, session),
                const SizedBox(height: 24),
                Row(
                  children: [
                    _label(_showFinance ? 'FINANCE' : 'OVERVIEW'),
                    const Spacer(),
                    _overviewToggle(),
                  ],
                ),
                const SizedBox(height: 8),
                _kpis(_showFinance
                    ? _financeKpis(session, properties)
                    : [
                        _Kpi(Icons.home_work_outlined, 'Properties',
                            '${properties.length}',
                            onTap: () => _goTab('Properties')),
                        _Kpi(Icons.apartment, 'Units', '$totalUnits',
                            onTap: () => _goTab('Properties')),
                        _Kpi(Icons.payments_outlined, 'Monthly rent',
                            _money.format(monthlyRent),
                            onTap: () => _goTab('Rents')),
                        _Kpi(
                          Icons.meeting_room_outlined,
                          'Vacant units',
                          '${vacantUnits.length}',
                          tone: vacantUnits.isEmpty
                              ? AppColors.positive
                              : AppColors.warning,
                          onTap: _goVacant,
                        ),
                      ]),
                if (_showFinance &&
                    const {'landlord', 'manager', 'property_manager'}
                        .contains(session.activeRole)) ...[
                  const SizedBox(height: 12),
                  _financeShortcuts(session),
                ],
                const SizedBox(height: 12),
                _occupancyCard(occupancy, occupied, totalUnits),
                const SizedBox(height: 12),
                _rentCard(rent),
                if (const {'landlord', 'manager', 'property_manager'}
                    .contains(session.activeRole)) ...[
                  const SizedBox(height: 12),
                  MaintenanceCard(orgId: session.activeOrgId!),
                  LegalCasesCard(orgId: session.activeOrgId!),
                  const SizedBox(height: 12),
                  ExpenseOutliersCard(
                    orgId: session.activeOrgId!,
                    onSeeAll: _openExpenseMonth,
                  ),
                ],
                  ],
                ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------
  // HEADER
  // ------------------------------------------------------------
  Widget _header(
      BuildContext context, AppSession session, List<SystemReminder> attention) {
    final hour = DateTime.now().hour;
    final greeting = hour < 12
        ? 'Good morning'
        : hour < 17
            ? 'Good afternoon'
            : 'Good evening';

    return IconButtonTheme(
      // tighter icons in the header so Notifications, Tasks, Reminders and
      // Profile & settings sit closer together
      data: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(34, 40),
          padding: const EdgeInsets.symmetric(horizontal: 5),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
      child: BrandHeader(
      title: greeting,
      leading: const OrgBadge(),
      subtitle: session.activeOrgName ?? '',
      maxWidth: 1000,
      actions: [
        const NotificationBell(),
        if (_tasks != null)
          ListenableBuilder(
            listenable: _tasks!,
            builder: (context, _) {
              final n = _tasks!.overdueCount;
              return IconButton(
                tooltip: 'Tasks',
                icon: Badge(
                  isLabelVisible: n > 0,
                  label: Text('$n'),
                  child: const Icon(Icons.checklist_rtl_outlined),
                ),
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const TasksPage())),
              );
            },
          ),
        ListenableBuilder(
          listenable: _reminders,
          builder: (context, _) {
            final n = _reminders.badgeCount(attention);
            return IconButton(
              tooltip: 'Reminders',
              icon: Badge(
                isLabelVisible: n > 0,
                label: Text('$n'),
                child: const Icon(Icons.alarm_outlined),
              ),
              onPressed: () => _openReminders(attention),
            );
          },
        ),
        IconButton(
          tooltip: 'Profile & settings',
          icon: const Icon(Icons.settings_outlined),
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ProfileSettingsPage()),
          ),
        ),
      ],
    ));
  }

  Widget _label(String text) => Text(
        text,
        style: const TextStyle(
          fontSize: 11,
          letterSpacing: 0.8,
          fontWeight: FontWeight.w700,
          color: AppColors.muted,
        ),
      );

  // ------------------------------------------------------------
  // PORTFOLIOS
  // ------------------------------------------------------------
  Widget _portfolios(BuildContext context, AppSession session) {
    return SizedBox(
      height: 34,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          ...session.organizations.map((org) {
            final orgId = org['orgId'];
            final name = '${org['name']}';
            final selected = session.activeOrgId == orgId;

            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Material(
                color: selected ? AppColors.brand : Colors.white,
                shape: StadiumBorder(
                  side: BorderSide(
                    color: selected ? AppColors.brand : AppColors.border,
                  ),
                ),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: () => _switchOrg(session, '$orgId', name),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 12, right: 2),
                    child: Row(
                      children: [
                        _switchingTo == orgId
                            ? SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: selected
                                      ? Colors.white
                                      : AppColors.brand,
                                ),
                              )
                            : Icon(Icons.business,
                                size: 14,
                                color:
                                    selected ? Colors.white : AppColors.muted),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: selected ? Colors.white : AppColors.ink,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Portfolio settings',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                              width: 30, height: 30),
                          iconSize: 15,
                          color: selected ? Colors.white70 : AppColors.muted,
                          icon: const Icon(Icons.settings_outlined),
                          onPressed: () {
                            Navigator.pushNamed(
                              context,
                              portfolioDetailsRoute,
                              arguments: orgId,
                            ).then((_) async {
                              if (!mounted) return;
                              final repo = context.read<PortfolioRepository>();
                              await session.loadOrgScopedData();
                              final updated = await repo.getPortfolio(orgId);
                              if (updated != null) {
                                session.updateOrganizationName(
                                    orgId, updated.name);
                                session.setActiveOrgName(updated.name);
                              }
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }),
          // New portfolio
          Material(
            color: Colors.white,
            shape: const StadiumBorder(
              side: BorderSide(color: AppColors.brand),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AddPortfolioPage()),
              ),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Icon(Icons.add, size: 16, color: AppColors.brand),
                    SizedBox(width: 4),
                    Text('New portfolio',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.brand)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------
  // KPI CARDS
  // ------------------------------------------------------------
  Widget _kpis(List<_Kpi> items) {
    return LayoutBuilder(builder: (context, c) {
      const gap = 8.0;
      final cols = c.maxWidth >= 720 ? items.length : 2;
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final k in items) SizedBox(width: w, child: _kpiCard(k))],
      );
    });
  }

  Widget _kpiCard(_Kpi k) {
    return _card(
      padding: const EdgeInsets.all(12),
      onTap: k.onTap,
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: k.iconBg ?? AppColors.primarySoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(k.icon, size: 19, color: k.iconColor ?? AppColors.primary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    k.value,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: k.tone ?? AppColors.ink,
                    ),
                  ),
                ),
                Text(
                  k.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: AppColors.muted),
                ),
              ],
            ),
          ),
          if (k.onTap != null) _chevron,
        ],
      ),
    );
  }

  Widget _occupancyCard(double occupancy, int occupied, int total) {
    final pct = (occupancy * 100).round();
    return _card(
      onTap: () => _goTab('Properties'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Occupancy',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink)),
              ),
              Text('$pct%',
                  style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink)),
              const SizedBox(width: 4),
              _chevron,
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: occupancy,
              minHeight: 8,
              backgroundColor: AppColors.border,
              color: occupancy >= 0.9
                  ? AppColors.positive
                  : occupancy >= 0.7
                      ? AppColors.primary
                      : AppColors.warning,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            total == 0
                ? 'No units yet'
                : '$occupied of $total units occupied',
            style: const TextStyle(fontSize: 12, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------
  // RENT COLLECTION (this month)
  // ------------------------------------------------------------
  /// Same arithmetic as the Rents screen for the current month: what a
  /// tenant owes is last month's ending balance plus this month's rent
  /// charges ("debit" rows); what they paid is the "credit" rows.
  _Rent _rentStatus(AppSession session) {
    final now = DateTime.now();
    final prev = DateTime(now.year, now.month - 1, 1);
    final prevKey = '${prev.year}-${prev.month.toString().padLeft(2, '0')}';
    final ledger = _rentLedger ?? session.ledgerMonthCache[prevKey] ?? const {};

    var billed = 0, paidInFull = 0;
    var expectedTotal = 0.0, receivedTotal = 0.0;
    final owing = <({String who, double due})>[];

    for (final unit in session.unitCache.values) {
      final leaseId = unit.currentLeaseId;
      final lease = leaseId == null ? null : session.currentLeaseCache[leaseId];
      if (lease == null || lease.tenantIds.isEmpty) continue;
      final tenantId = lease.tenantIds.first;
      final tenant = session.tenantCache[tenantId];
      if (tenant == null) continue;

      var expected = ledger['${unit.unitId}_$tenantId']?.endingBalance ?? 0.0;
      var received = 0.0;
      for (final p in _rentPayments ?? session.paymentCache.values) {
        if (p.unitId != unit.unitId || p.paymentType != 'Rent') continue;
        if (p.isDeleted || p.status == 'void' || p.status == 'deleted') continue;
        final eff = DateTime.fromMillisecondsSinceEpoch(
          p.effectiveDateEpoch,
          isUtc: true,
        );
        if (eff.year != now.year || eff.month != now.month) continue;
        if (p.transactionType == 'debit') expected += p.amount;
        if (p.transactionType == 'credit') received += p.amount;
      }

      if (expected <= 0.004 && received <= 0.004) continue; // nothing billed, owed or paid
      billed++;
      expectedTotal += expected;
      receivedTotal += received; // all money received, as on the Rents tab
      if (received >= expected - 0.005) {
        paidInFull++;
      } else {
        owing.add((
          who: '${tenant.name} · ${unit.name}',
          due: expected - received,
        ));
      }
    }

    owing.sort((a, b) => b.due.compareTo(a.due));
    return _Rent(
      month: DateFormat('MMMM').format(now),
      billed: billed,
      paidInFull: paidInFull,
      expected: expectedTotal,
      received: receivedTotal,
      owing: owing,
    );
  }

  Widget _rentCard(_Rent r) {
    final share =
        r.expected > 0 ? (r.received / r.expected).clamp(0.0, 1.0).toDouble() : 0.0;
    const maxOwing = 3;
    return _card(
      onTap: () => _goTab('Rents'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Rent collected · ${r.month}',
                    style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink)),
              ),
              if (r.billed > 0)
                Text('${(share * 100 >= 99.5 && share < 1 ? 99 : (share * 100).round())}%',
                    style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink)),
              const SizedBox(width: 4),
              _chevron,
            ],
          ),
          const SizedBox(height: 10),
          if (r.billed == 0)
            Text('No rent has been billed for ${r.month} yet.',
                style: const TextStyle(color: AppColors.muted))
          else ...[
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: _money.format(r.received),
                    style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink),
                  ),
                  TextSpan(
                    text: ' of ${_money.format(r.expected)} collected',
                    style: const TextStyle(color: AppColors.body),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: share,
                minHeight: 8,
                backgroundColor: AppColors.border,
                color: share >= 1 ? AppColors.positive : AppColors.primary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${r.paidInFull} of ${r.billed} tenant${r.billed == 1 ? '' : 's'} paid in full',
              style: const TextStyle(fontSize: 12, color: AppColors.muted),
            ),
            if (r.owing.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Divider(height: 1, color: AppColors.border),
              InkWell(
                onTap: () => setState(() => _owingOpen = !_owingOpen),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      const Icon(Icons.pending_actions,
                          size: 18, color: AppColors.danger),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${r.owing.length} tenant${r.owing.length == 1 ? '' : 's'} with a balance',
                          style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppColors.ink),
                        ),
                      ),
                      AnimatedRotation(
                        turns: _owingOpen ? 0.5 : 0,
                        duration: const Duration(milliseconds: 180),
                        child: const Icon(Icons.keyboard_arrow_down,
                            color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              ),
              if (_owingOpen) ...[
              for (final o in r.owing.take(maxOwing))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(o.who,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: AppColors.body)),
                      ),
                      Text(_money.format(o.due),
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: AppColors.danger)),
                    ],
                  ),
                ),
              if (r.owing.length > maxOwing)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('+ ${r.owing.length - maxOwing} more with a balance',
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.muted)),
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }

  Widget _card({
    required Widget child,
    EdgeInsets padding = const EdgeInsets.all(16),
    VoidCallback? onTap,
  }) {
    final body = Padding(
      padding: padding,
      child: SizedBox(width: double.infinity, child: child),
    );
    return Material(
      color: AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: onTap == null ? body : InkWell(onTap: onTap, child: body),
    );
  }

  static const _chevron =
      Icon(Icons.chevron_right, size: 20, color: AppColors.muted);
}

class _Rent {
  final String month;
  final int billed;
  final int paidInFull;
  final double expected;
  final double received;
  final List<({String who, double due})> owing;
  const _Rent({
    required this.month,
    required this.billed,
    required this.paidInFull,
    required this.expected,
    required this.received,
    required this.owing,
  });
}

class _Kpi {
  final IconData icon;
  final String label;
  final String value;
  final Color? tone;
  final Color? iconColor;
  final Color? iconBg;
  final VoidCallback? onTap;
  const _Kpi(this.icon, this.label, this.value,
      {this.tone, this.iconColor, this.iconBg, this.onTap});
}

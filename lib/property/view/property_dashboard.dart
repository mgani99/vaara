import 'package:my_app/theme/app_colors.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:my_app/theme/menu_row.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import 'package:my_app/finance/model/transaction_repository.dart';
import 'package:my_app/payments/service/payment_service.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/property/domain/property_type.dart';
import 'package:my_app/property/model/property_archive_restore_service.dart';
import 'package:my_app/route/route_constants.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/session/user_role.dart';

import 'multi_family_units_page.dart';
import 'package:my_app/theme/brand_header.dart';

enum _Sort { name, vacancy, occupancy }

/// Everything the dashboard needs to know about one property, computed once
/// per build so the summary tiles and the cards always agree.
class _PropertyStats {
  final PropertyModel property;
  final List<UnitModel> units;
  final int occupied;
  final double monthlyRent;
  final String? tenantName; // first tenant found (used by single-family cards)

  const _PropertyStats({
    required this.property,
    required this.units,
    required this.occupied,
    required this.monthlyRent,
    required this.tenantName,
  });

  int get total => units.length;
  int get vacant => total - occupied;
  double get occupancy => total == 0 ? 0 : occupied / total;
  bool get isSfm => property.type == mapPropertyType(PropertyType.sfm);
}

/// Year-to-date numbers for one property.
class _Finance {
  final double rentReceived;
  final double? expenses; // null = expenses could not be loaded
  const _Finance(this.rentReceived, this.expenses);

  double? get net => expenses == null ? null : rentReceived - expenses!;
}

/// ===============================================================
/// PROPERTY DASHBOARD
/// ===============================================================
class PropertyDashboard extends StatefulWidget {
  const PropertyDashboard({super.key});

  /// Set to true (e.g. from Home's "Vacant units" card) to open this tab
  /// with the "only vacant" filter on. The dashboard clears it once used.
  static final ValueNotifier<bool> vacantOnlyRequest = ValueNotifier(false);

  @override
  State<PropertyDashboard> createState() => _PropertyDashboardState();
}

class _PropertyDashboardState extends State<PropertyDashboard> {
  final _money = NumberFormat.currency(symbol: '\$', decimalDigits: 0);

  // View state
  bool _showFinance = false;
  final _searchController = TextEditingController();
  bool _isSearching = false;
  Timer? _debounce;
  String _query = '';
  String? _typeFilter; // null = all types
  bool _onlyVacant = false;
  _Sort _sort = _Sort.name;

  // Finance state (loaded lazily the first time Financials is shown)
  bool _finLoading = false;
  bool _finError = false;
  bool _finLoadedOnce = false;
  Map<String, _Finance> _finance = {};

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
    PropertyDashboard.vacantOnlyRequest.addListener(_takeVacantRequest);
    _takeVacantRequest();
  }

  void _takeVacantRequest() {
    if (!PropertyDashboard.vacantOnlyRequest.value) return;
    PropertyDashboard.vacantOnlyRequest.value = false;
    if (mounted) setState(() => _onlyVacant = true);
  }

  @override
  void dispose() {
    PropertyDashboard.vacantOnlyRequest.removeListener(_takeVacantRequest);
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      setState(() => _query = _searchController.text.trim().toLowerCase());
    });
  }

  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _query = '';
      _typeFilter = null;
      _onlyVacant = false;
    });
  }

  // ------------------------------------------------------------
  // DATA
  // ------------------------------------------------------------
  List<_PropertyStats> _buildStats(AppSession session) {
    bool unitActive(UnitModel u) =>
        !u.isDeleted && u.status != 'archived' && u.status != 'deleted';

    final unitsByProperty = <String, List<UnitModel>>{};
    for (final u in session.unitCache.values) {
      if (!unitActive(u)) continue;
      unitsByProperty.putIfAbsent(u.propertyId, () => []).add(u);
    }

    final result = <_PropertyStats>[];
    for (final p in session.propertyCache.values) {
      if (p.isDeleted || p.status == 'archived' || p.status == 'deleted') {
        continue;
      }

      final units = unitsByProperty[p.propertyId] ?? <UnitModel>[];
      var occupied = 0;
      var rent = 0.0;
      String? tenantName;

      for (final u in units) {
        final leaseId = u.currentLeaseId;
        final lease = leaseId == null ? null : session.currentLeaseCache[leaseId];
        if (lease == null) continue;

        occupied++;
        rent += lease.rentAmount;
        if (tenantName == null && lease.tenantIds.isNotEmpty) {
          tenantName = session.tenantCache[lease.tenantIds.first]?.name;
        }
      }

      result.add(_PropertyStats(
        property: p,
        units: units,
        occupied: occupied,
        monthlyRent: rent,
        tenantName: tenantName,
      ));
    }
    return result;
  }

  List<_PropertyStats> _applyFilters(List<_PropertyStats> all) {
    final list = all.where((s) {
      final p = s.property;
      if (_typeFilter != null && p.type != _typeFilter) return false;
      if (_onlyVacant && s.vacant == 0) return false;
      if (_query.isNotEmpty) {
        final haystack =
        '${p.name} ${p.address} ${p.city ?? ''} ${p.state ?? ''}'
            .toLowerCase();
        if (!haystack.contains(_query)) return false;
      }
      return true;
    }).toList();

    int byName(_PropertyStats a, _PropertyStats b) => a.property.name
        .toLowerCase()
        .compareTo(b.property.name.toLowerCase());

    list.sort((a, b) {
      switch (_sort) {
        case _Sort.name:
          return byName(a, b);
        case _Sort.vacancy:
          final c = b.vacant.compareTo(a.vacant);
          return c != 0 ? c : byName(a, b);
        case _Sort.occupancy:
          final c = a.occupancy.compareTo(b.occupancy);
          return c != 0 ? c : byName(a, b);
      }
    });
    return list;
  }

  void _ensureFinance() {
    if (_finLoading) return;
    if (_finLoadedOnce && !_finError) return;
    _loadFinance();
  }

  /// Year-to-date rent received (from payments) and expenses (categorized
  /// transactions tagged with a property), per property.
  Future<void> _loadFinance() async {
    final session = context.read<AppSession>();
    final paymentService = context.read<PaymentService>();
    final orgId = session.activeOrgId;
    if (orgId == null) return;

    setState(() {
      _finLoading = true;
      _finError = false;
    });

    try {
      final now = DateTime.now();

      final months = await Future.wait([
        for (var m = 1; m <= now.month; m++)
          paymentService.getPaymentsForMonth(orgId, now.year, m),
      ]);

      final rent = <String, double>{};
      for (final payments in months) {
        for (final p in payments) {
          if (p.paymentType != 'Rent' || p.transactionType != 'credit') {
            continue;
          }
          final propertyId =
              p.propertyId ?? session.unitCache[p.unitId]?.propertyId;
          if (propertyId == null || propertyId.isEmpty) continue;
          rent[propertyId] = (rent[propertyId] ?? 0) + p.amount;
        }
      }

      final expenses = <String, double>{};
      var expensesOk = true;
      try {
        final txs =
        await TransactionRepository().getAllTransactions(orgId: orgId);
        for (final tx in txs) {
          if (tx.transactionDate.year != now.year) continue;
          if (tx.category.toLowerCase() != 'expense') continue;
          final propertyId = tx.propertyId;
          if (propertyId == null || propertyId.isEmpty) continue;
          expenses[propertyId] = (expenses[propertyId] ?? 0) + tx.amount;
        }
      } catch (_) {
        expensesOk = false;
      }

      if (!mounted) return;

      final ids = {
        ...rent.keys,
        ...expenses.keys,
        ...session.propertyCache.keys,
      };
      setState(() {
        _finance = {
          for (final id in ids)
            id: _Finance(rent[id] ?? 0, expensesOk ? (expenses[id] ?? 0) : null),
        };
        _finLoading = false;
        _finLoadedOnce = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _finLoading = false;
        _finError = true;
      });
    }
  }

  // ------------------------------------------------------------
  // ACTIONS
  // ------------------------------------------------------------
  void _openDetails(PropertyModel p) {
    Navigator.pushNamed(
      context,
      propertyDetailsRoute,
      arguments: {"propertyId": p.propertyId, "readOnly": true},
    );
  }

  void _openUnits(_PropertyStats s) {
    if (s.units.isEmpty) {
      // Nothing to open yet (also avoids the old units.first crash).
      _openDetails(s.property);
      return;
    }
    if (s.isSfm) {
      Navigator.pushNamed(
        context,
        unitDetailsRoute,
        arguments: s.units.first.unitId,
      );
    } else {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => MultiFamilyUnitsPage(propertyId: s.property.propertyId),
        ),
      );
    }
  }

  void _openRentRoll(PropertyModel p) {
    Navigator.pushNamed(context, paymentDashboardRoute, arguments: p.propertyId);
  }

  Future<void> _archiveProperty(PropertyModel p) async {
    final session = context.read<AppSession>();
    final archiveService = context.read<PropertyArchiveService>();
    final messenger = ScaffoldMessenger.of(context);
    final orgId = session.activeOrgId;
    if (orgId == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Archive property?'),
        content: Text(
          '“${p.name}” and its units, leases and tenants will be archived '
              'and hidden from your dashboard.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Archive'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await archiveService.archivePropertyCascade(orgId, p.propertyId);
      session.propertyCache.remove(p.propertyId);
      session.unitCache.removeWhere((_, u) => u.propertyId == p.propertyId);
      session.noifyListeners();
      messenger.showSnackBar(
        SnackBar(content: Text('Archived “${p.name}”')),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not archive property: $e')),
      );
    }
  }

  // ------------------------------------------------------------
  // FORMATTING
  // ------------------------------------------------------------
  String _compactMoney(double v) {
    if (v >= 1000000) return '\$${(v / 1000000).toStringAsFixed(2)}M';
    if (v >= 1000) return '\$${(v / 1000).toStringAsFixed(1)}K';
    return _money.format(v);
  }

  String _sortLabel(_Sort s) => switch (s) {
    _Sort.name => 'Name',
    _Sort.vacancy => 'Most vacancies',
    _Sort.occupancy => 'Lowest occupancy',
  };

  // ------------------------------------------------------------
  // BUILD
  // ------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    // Neutral slate and blue instead of the default lavender surfaces.
    return ProfessionalTheme(child: Builder(builder: _content));
  }

  Widget _content(BuildContext context) {
    final session = context.watch<AppSession>();
    final theme = Theme.of(context);

    if (session.activeRole != UserRole.landlord.name) {
      return const Scaffold(
        body: Center(child: Text('Only landlords can view properties.')),
      );
    }

    final all = _buildStats(session);
    if (_typeFilter != null && !all.any((s) => s.property.type == _typeFilter)) {
      _typeFilter = null; // that type no longer exists
    }
    final visible = _applyFilters(all);

    return Scaffold(
      backgroundColor: theme.colorScheme.surfaceContainerLow,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.pushNamed(context, propertyCreationRoute),
        icon: const Icon(Icons.add_home_work_outlined),
        label: const Text('Add property'),
      ),
      body: Column(
        children: [
          BrandHeader(
            title: 'Property Dashboard',
            maxWidth: 1200,
            searchField: _isSearching
                ? BrandSearchField(
                    controller: _searchController,
                    hint: 'Search by name, address or city',
                  )
                : null,
            actions: [
              IconButton(
                tooltip: 'Add property',
                icon: const Icon(Icons.add_home_work_outlined),
                onPressed: () =>
                    Navigator.pushNamed(context, propertyCreationRoute),
              ),
              IconButton(
                tooltip: _isSearching ? 'Close search' : 'Search',
                icon: Icon(_isSearching ? Icons.close : Icons.search),
                onPressed: () => setState(() {
                  if (_isSearching) _searchController.clear();
                  _isSearching = !_isSearching;
                }),
              ),
            ],
          ),
          Expanded(
            child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1200),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                _viewToggle(theme),
                const SizedBox(height: 12),
                if (all.isNotEmpty) ...[
                  _filterBar(all),
                  const SizedBox(height: 4),
                  _resultsRow(visible.length, all.length, theme),
                  const SizedBox(height: 8),
                ],
                _body(session, all, visible),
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
  // SECTIONS
  // ------------------------------------------------------------
  Widget _viewToggle(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(
              value: false,
              icon: Icon(Icons.home_work_outlined),
              label: Text('Overview'),
            ),
            ButtonSegment(
              value: true,
              icon: Icon(Icons.attach_money),
              label: Text('Financials'),
            ),
          ],
          selected: {_showFinance},
          onSelectionChanged: (s) {
            setState(() => _showFinance = s.first);
            if (_showFinance) _ensureFinance();
          },
        ),
        if (_showFinance)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Rent received and categorized expenses, ${DateTime.now().year} year to date',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  /// Only offers filters that can change the list: a type chip for each type
  /// the portfolio actually has (and only when there is more than one), and
  /// "Has vacancy" only while some property has a vacant unit.
  Widget _filterBar(List<_PropertyStats> all) {
    final typeLabels = <String, String>{
      mapPropertyType(PropertyType.sfm): 'Single-family',
      mapPropertyType(PropertyType.multifamily): 'Multi-family',
      mapPropertyType(PropertyType.commercial): 'Commercial',
    };
    final present = <String>[];
    for (final entry in typeLabels.entries) {
      if (all.any((s) => s.property.type == entry.key)) present.add(entry.key);
    }
    final showTypes = present.length > 1;
    final anyVacant = all.any((s) => s.vacant > 0);
    final showVacancy = anyVacant || _onlyVacant;

    if (!showTypes && !showVacancy) return const SizedBox.shrink();

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          if (showTypes) ...[
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: const Text('All'),
                selected: _typeFilter == null,
                onSelected: (_) => setState(() => _typeFilter = null),
              ),
            ),
            for (final t in present)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(typeLabels[t]!),
                  selected: _typeFilter == t,
                  onSelected: (_) => setState(() => _typeFilter = t),
                ),
              ),
          ],
          if (showVacancy)
            FilterChip(
              avatar: const Icon(Icons.warning_amber_rounded, size: 18),
              label: const Text('Has vacancy'),
              selected: _onlyVacant,
              onSelected: (v) => setState(() => _onlyVacant = v),
            ),
        ],
      ),
    );
  }

  Widget _resultsRow(int shown, int total, ThemeData theme) {
    return Row(
      children: [
        Expanded(
          child: Text(
            'Showing $shown of $total ${total == 1 ? 'property' : 'properties'}',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        PopupMenuButton<_Sort>(
          tooltip: 'Sort properties',
          initialValue: _sort,
          onSelected: (v) => setState(() => _sort = v),
          itemBuilder: (_) => [
            for (final s in _Sort.values)
              PopupMenuItem(value: s, child: Text(_sortLabel(s))),
          ],
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.sort, size: 18),
                const SizedBox(width: 6),
                Text('Sort: ${_sortLabel(_sort)}'),
                const SizedBox(width: 4),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _body(
      AppSession session,
      List<_PropertyStats> all,
      List<_PropertyStats> visible,
      ) {
    if (all.isEmpty) {
      // The active org is set once the session has bootstrapped.
      if (session.activeOrgId == null) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 48),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      return _EmptyState(
        icon: Icons.add_home_work_outlined,
        title: 'No properties yet',
        message:
        'Add your first property to start tracking units, tenants and rent.',
        actionLabel: 'Add property',
        onAction: () => Navigator.pushNamed(context, propertyCreationRoute),
      );
    }

    if (visible.isEmpty) {
      return _EmptyState(
        icon: Icons.search_off,
        title: 'No matching properties',
        message: 'Try a different search, or clear the filters.',
        actionLabel: 'Clear filters',
        onAction: _clearFilters,
      );
    }

    return LayoutBuilder(
      builder: (context, c) {
        const gap = 12.0;
        const minCard = 360.0;
        var cols = ((c.maxWidth + gap) / (minCard + gap)).floor();
        if (cols < 1) cols = 1;
        if (cols > 3) cols = 3;
        final width = (c.maxWidth - gap * (cols - 1)) / cols;

        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final s in visible)
              SizedBox(
                width: width,
                child: _PropertyCard(
                  stats: s,
                  showFinance: _showFinance,
                  finance: _finance[s.property.propertyId],
                  financeLoading: _finLoading,
                  financeError: _finError,
                  money: _money,
                  onOpen: () => _openUnits(s),
                  onDetails: () => _openDetails(s.property),
                  onArchive: () => _archiveProperty(s.property),
                  onRentRoll: () => _openRentRoll(s.property),
                  onRetryFinance: _loadFinance,
                ),
              ),
          ],
        );
      },
    );
  }
}

/// ===============================================================
/// EMPTY STATE
/// ===============================================================
class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 16),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: onAction, child: Text(actionLabel)),
          ],
        ),
      ),
    );
  }
}

/// ===============================================================
/// PROPERTY CARD
/// One tap target (open units); secondary actions live in the menu.
/// Overview / Financials switches with a fade, driven by the page toggle.
/// ===============================================================
class _PropertyCard extends StatelessWidget {
  final _PropertyStats stats;
  final bool showFinance;
  final _Finance? finance;
  final bool financeLoading;
  final bool financeError;
  final NumberFormat money;
  final VoidCallback onOpen;
  final VoidCallback onDetails;
  final VoidCallback onArchive;
  final VoidCallback onRentRoll;
  final VoidCallback onRetryFinance;

  const _PropertyCard({
    required this.stats,
    required this.showFinance,
    required this.finance,
    required this.financeLoading,
    required this.financeError,
    required this.money,
    required this.onOpen,
    required this.onDetails,
    required this.onArchive,
    required this.onRentRoll,
    required this.onRetryFinance,
  });

  Color get _accent => switch (stats.property.type) {
    'single_family' => Colors.green.shade500,
    'multi_family' => Colors.teal.shade600,
    'commercial' => Colors.amber.shade700,
    _ => Colors.blue.shade400,
  };

  String get _typeLabel => switch (stats.property.type) {
    'single_family' => 'Single-family',
    'multi_family' => 'Multi-family',
    'commercial' => 'Commercial',
    _ => 'Property',
  };

  IconData get _typeIcon => switch (stats.property.type) {
    'single_family' => Icons.house_outlined,
    'multi_family' => Icons.apartment,
    'commercial' => Icons.storefront_outlined,
    _ => Icons.home_work_outlined,
  };

  /// `address` already contains city/state in most records, so only append
  /// them when the address doesn't mention the city.
  String get _addressLine {
    final p = stats.property;
    final address = p.address.trim();
    final city = (p.city ?? '').trim();
    final state = (p.state ?? '').trim();

    final parts = <String>[if (address.isNotEmpty) address];
    final alreadyHasCity =
        city.isNotEmpty && address.toLowerCase().contains(city.toLowerCase());
    if (!alreadyHasCity) {
      final cityState = [city, state].where((s) => s.isNotEmpty).join(', ');
      if (cityState.isNotEmpty) parts.add(cityState);
    }
    return parts.join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final address = _addressLine;

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: scheme.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: InkWell(
        onTap: onOpen,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: _accent, width: 4)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 4, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _typeChip(theme),
                    const Spacer(),
                    PopupMenuButton<String>(
                      tooltip: 'More actions',
                      onSelected: (v) {
                        if (v == 'details') onDetails();
                        if (v == 'archive') onArchive();
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'details',
                          child: MenuRow(Icons.info_outline, 'View property details'),
                        ),
                        PopupMenuItem(
                          value: 'archive',
                          child: MenuRow(Icons.archive_outlined, 'Archive property'),
                        ),
                      ],
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        stats.property.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (address.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.location_on_outlined,
                                size: 16, color: scheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                address,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 200),
                        alignment: Alignment.topCenter,
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          layoutBuilder: (current, previous) => Stack(
                            alignment: Alignment.topLeft,
                            children: [...previous, if (current != null) current],
                          ),
                          child: KeyedSubtree(
                            key: ValueKey(showFinance),
                            child: showFinance
                                ? _financeView(context)
                                : _overview(context),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _typeChip(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: _accent.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_typeIcon, size: 14, color: _accent),
          const SizedBox(width: 4),
          Text(
            _typeLabel,
            style: theme.textTheme.labelSmall
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  /// Icon + text badge so status never relies on color alone.
  Widget _badge(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------
  // OVERVIEW
  // ------------------------------------------------------------
  Widget _overview(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final s = stats;

    if (s.total == 0) {
      return _badge(Icons.info_outline, 'No units added yet', scheme.outline);
    }

    final good = Colors.green.shade600;

    if (s.isSfm) {
      final occupied = s.occupied > 0;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          occupied
              ? _badge(Icons.check_circle_outline, 'Occupied', good)
              : _badge(Icons.warning_amber_rounded, 'Vacant', scheme.error),
          const SizedBox(height: 10),
          if (occupied)
            Row(
              children: [
                Icon(Icons.person_outline,
                    size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    s.tenantName ?? 'Tenant',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  '${money.format(s.monthlyRent)}/mo',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
            )
          else
            Text(
              'No active lease',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${s.occupied} of ${s.total} units occupied',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            Text('${(s.occupancy * 100).round()}%'),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: s.occupancy,
            minHeight: 8,
            backgroundColor: scheme.surfaceContainerHighest,
            color: s.vacant == 0 ? good : scheme.primary,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            s.vacant > 0
                ? _badge(Icons.warning_amber_rounded, '${s.vacant} vacant',
                scheme.error)
                : _badge(Icons.check_circle_outline, 'Fully occupied', good),
            const Spacer(),
            Text(
              '${money.format(s.monthlyRent)}/mo',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------
  // FINANCIALS (real year-to-date data)
  // ------------------------------------------------------------
  Widget _financeView(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final f = finance;

    if (f == null && financeError) {
      return Row(
        children: [
          Icon(Icons.error_outline, size: 18, color: scheme.error),
          const SizedBox(width: 6),
          const Expanded(child: Text('Couldn’t load financials')),
          TextButton(onPressed: onRetryFinance, child: const Text('Retry')),
        ],
      );
    }

    if (f == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const LinearProgressIndicator(minHeight: 3),
          const SizedBox(height: 8),
          Text(
            financeLoading ? 'Loading year-to-date figures…' : '—',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }

    final net = f.net;
    final netColor = net == null
        ? null
        : (net >= 0 ? Colors.green.shade600 : scheme.error);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _financeRow('Rent received', money.format(f.rentReceived)),
        _financeRow(
          'Expenses',
          f.expenses == null ? '—' : money.format(f.expenses),
        ),
        const Divider(height: 12),
        _financeRow(
          'Net',
          net == null ? '—' : money.format(net),
          bold: true,
          color: netColor,
        ),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          onPressed: onRentRoll,
          icon: const Icon(Icons.receipt_long_outlined, size: 18),
          label: const Text('Open rent roll'),
        ),
      ],
    );
  }

  Widget _financeRow(String label, String value,
      {bool bold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text('$label (YTD)')),
          Text(
            value,
            style: TextStyle(
              fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
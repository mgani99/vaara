import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/property/service/unit_service.dart';
import 'package:my_app/route/route_constants.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';

/// All units of a multi-family or commercial property: how full it is, what
/// it earns, and one card per unit.
class MultiFamilyUnitsPage extends StatefulWidget {
  final String propertyId;

  const MultiFamilyUnitsPage({super.key, required this.propertyId});

  @override
  State<MultiFamilyUnitsPage> createState() => _MultiFamilyUnitsPageState();
}

enum _Occ { all, occupied, vacant }

class _MultiFamilyUnitsPageState extends State<MultiFamilyUnitsPage> {
  @override
  void initState() {
    super.initState();
    // Units whose lease was set to end on a day that has now passed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final s = context.read<AppSession>();
      context
          .read<UnitService>()
          .settleEndedLeases(s.unitCache.values.where((u) => u.propertyId == widget.propertyId).toList());
    });
  }

  final _search = TextEditingController();
  final Set<String> _beds = {}; // Studio | 1 bed | 2 bed | 3+ bed | Other
  _Occ _occ = _Occ.all;
  bool _busy = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------
  // helpers
  // ---------------------------------------------------------------
  static bool _isOther(UnitModel u) {
    final t = u.type.toLowerCase();
    return t == 'garage' || t == 'parking' || t == 'parking lot' || t == 'storage';
  }

  static bool _isDraft(LeaseDetailsModel l) =>
      l.startDateEpoch == 0 && l.endDateEpoch == 0;

  /// The lease that makes a unit occupied (a rent-only draft does not).
  LeaseDetailsModel? _activeLease(AppSession s, UnitModel u) {
    final id = u.currentLeaseId;
    final l = id == null ? null : s.currentLeaseCache[id];
    return (l == null || _isDraft(l)) ? null : l;
  }

  String _bedLabel(UnitModel u) {
    final b = u.bedrooms ?? 0;
    if (b == 0) return 'Studio';
    if (b == 1) return '1 bed';
    if (b == 2) return '2 bed';
    return '3+ bed';
  }

  /// "Unit 2" before "Unit 10".
  static int _natural(String a, String b) {
    final re = RegExp(r'(\d+)|(\D+)');
    final pa = re.allMatches(a.toLowerCase()).map((m) => m.group(0)!).toList();
    final pb = re.allMatches(b.toLowerCase()).map((m) => m.group(0)!).toList();
    for (var i = 0; i < pa.length && i < pb.length; i++) {
      final na = int.tryParse(pa[i]);
      final nb = int.tryParse(pb[i]);
      final c = (na != null && nb != null)
          ? na.compareTo(nb)
          : pa[i].compareTo(pb[i]);
      if (c != 0) return c;
    }
    return pa.length.compareTo(pb.length);
  }

  // ---------------------------------------------------------------
  // build
  // ---------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final session = context.watch<AppSession>();
    final property = session.propertyCache[widget.propertyId];
    if (property == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Units')),
        body: const Center(child: Text('This property is no longer available.')),
      );
    }

    final all = session.unitCache.values
        .where((u) => u.propertyId == widget.propertyId && u.isDeleted != true)
        .toList()
      ..sort((a, b) => _natural(a.name, b.name));

    final occupiedCount = all.where((u) => _activeLease(session, u) != null).length;
    final rent = all.fold<double>(
        0, (sum, u) => sum + (_activeLease(session, u)?.rentAmount ?? 0));
    final shown = _filtered(session, all);
    final expected = property.numUnits ?? all.length;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: Text(property.name, overflow: TextOverflow.ellipsis),
        elevation: 0,
        scrolledUnderElevation: 0,
        actions: [
          IconButton(
            tooltip: 'Add a unit',
            icon: const Icon(Icons.add_circle_outline),
            onPressed: _busy ? null : () => _addUnit(session, property, all.length),
          ),
          IconButton(
            tooltip: 'Remove a unit',
            icon: const Icon(Icons.remove_circle_outline),
            onPressed: _busy || all.isEmpty
                ? null
                : () => _removeSheet(session, property, all),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                  children: [
                    _summary(property, all.length, occupiedCount, rent),
                    if (all.length != expected) ...[
                      const SizedBox(height: 10),
                      _countBanner(session, property, all.length, expected),
                    ],
                    const SizedBox(height: 12),
                    _searchBox(),
                    const SizedBox(height: 8),
                    _filters(session, all),
                    const SizedBox(height: 8),
                    if (shown.isEmpty)
                      _empty(all.isEmpty)
                    else
                      for (final u in shown) _unitCard(session, u),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<UnitModel> _filtered(AppSession s, List<UnitModel> all) {
    final q = _search.text.trim().toLowerCase();
    return all.where((u) {
      if (_beds.isNotEmpty) {
        final label = _isOther(u) ? 'Other' : _bedLabel(u);
        if (!_beds.contains(label)) return false;
      }
      final lease = _activeLease(s, u);
      if (_occ == _Occ.occupied && lease == null) return false;
      if (_occ == _Occ.vacant && lease != null) return false;
      if (q.isNotEmpty) {
        final tenant = lease == null || lease.tenantIds.isEmpty
            ? ''
            : (s.tenantCache[lease.tenantIds.first]?.name ?? '');
        if (!u.name.toLowerCase().contains(q) &&
            !tenant.toLowerCase().contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  // ---------------------------------------------------------------
  // summary
  // ---------------------------------------------------------------
  Widget _summary(PropertyModel p, int units, int occupied, double rent) {
    final share = units == 0 ? 0.0 : occupied / units;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (p.address.isNotEmpty)
            Row(
              children: [
                const Icon(Icons.location_on_outlined,
                    size: 16, color: AppColors.muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    [p.address, if ((p.city ?? '').isNotEmpty) p.city!, if ((p.state ?? '').isNotEmpty) p.state!].join(', '),
                    style: const TextStyle(fontSize: 13, color: AppColors.body),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              _tile('Units', '$units'),
              _tile('Occupied', '$occupied of $units'),
              _tile('Monthly rent', '\$${rent.toStringAsFixed(0)}',
                  color: AppColors.positive),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: share,
              minHeight: 6,
              backgroundColor: AppColors.border,
              valueColor: const AlwaysStoppedAnimation(AppColors.primary),
            ),
          ),
          const SizedBox(height: 4),
          Text('${(share * 100).round()}% occupied',
              style: const TextStyle(fontSize: 12, color: AppColors.muted)),
        ],
      ),
    );
  }

  Widget _tile(String label, String value, {Color? color}) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value,
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: color ?? AppColors.ink)),
            ),
            Text(label,
                style: const TextStyle(fontSize: 12, color: AppColors.muted)),
          ],
        ),
      );

  Widget _countBanner(AppSession s, PropertyModel p, int actual, int expected) {
    final missing = expected - actual;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.warningSoft,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline, color: AppColors.warning),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              missing > 0
                  ? 'This property is set up for $expected units, but $missing ${missing == 1 ? 'is' : 'are'} missing.'
                  : 'This property says $expected units but has $actual.',
              style: const TextStyle(fontSize: 13, color: AppColors.body),
            ),
          ),
          TextButton(
            onPressed: _busy
                ? null
                : () => missing > 0
                    ? _addMissing(s, p, actual, missing)
                    : _setCount(s, p, actual),
            child: Text(missing > 0 ? 'Add $missing' : 'Fix count'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------
  // search + filters
  // ---------------------------------------------------------------
  Widget _searchBox() {
    return TextField(
      controller: _search,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        hintText: 'Search unit or tenant',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.clear),
                onPressed: () => setState(_search.clear),
              ),
        filled: true,
        fillColor: AppColors.surface,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppColors.border),
        ),
      ),
    );
  }

  Widget _filters(AppSession s, List<UnitModel> all) {
    final counts = <String, int>{};
    for (final u in all) {
      final k = _isOther(u) ? 'Other' : _bedLabel(u);
      counts[k] = (counts[k] ?? 0) + 1;
    }
    const order = ['Studio', '1 bed', '2 bed', '3+ bed', 'Other'];
    final occupied = all.where((u) => _activeLease(s, u) != null).length;

    Widget occ(String label, _Occ v, int n) => ChoiceChip(
          label: Text('$label ($n)'),
          selected: _occ == v,
          onSelected: (_) => setState(() => _occ = v),
        );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          occ('All', _Occ.all, all.length),
          const SizedBox(width: 8),
          occ('Occupied', _Occ.occupied, occupied),
          const SizedBox(width: 8),
          occ('Vacant', _Occ.vacant, all.length - occupied),
          if (counts.isNotEmpty)
            Container(
              width: 1,
              height: 22,
              margin: const EdgeInsets.symmetric(horizontal: 10),
              color: AppColors.border,
            ),
          for (final k in order)
            if (counts.containsKey(k)) ...[
              FilterChip(
                label: Text('$k (${counts[k]})'),
                selected: _beds.contains(k),
                onSelected: (on) =>
                    setState(() => on ? _beds.add(k) : _beds.remove(k)),
              ),
              const SizedBox(width: 8),
            ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------
  // unit card
  // ---------------------------------------------------------------
  Widget _unitCard(AppSession s, UnitModel u) {
    final lease = _activeLease(s, u);
    final tenant = (lease != null && lease.tenantIds.isNotEmpty)
        ? s.tenantCache[lease.tenantIds.first]
        : null;
    final phone = (tenant?.phone ?? '').trim();
    final occupied = lease != null;

    final facts = <String>[
      if (!_isOther(u)) ...[
        if (u.bedrooms != null) '${u.bedrooms} bd',
        if (u.bathrooms != null) '${u.bathrooms!.toStringAsFixed(1)} ba',
      ] else
        u.type,
      if (u.sqft != null && u.sqft! > 0) '${u.sqft!.toStringAsFixed(0)} sqft',
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: AppColors.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => Navigator.pushNamed(context, unitDetailsRoute,
              arguments: u.unitId),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: occupied ? AppColors.primarySoft : AppColors.warningSoft,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(_icon(u.type),
                      size: 20,
                      color: occupied ? AppColors.primary : AppColors.warning),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(u.name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppColors.ink)),
                      if (facts.isNotEmpty)
                        Text(facts.join(' · '),
                            style: const TextStyle(
                                fontSize: 12, color: AppColors.muted)),
                      const SizedBox(height: 4),
                      Text(
                        occupied
                            ? (tenant?.name ?? 'No tenant name')
                            : 'Vacant',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: occupied ? AppColors.body : AppColors.warning,
                        ),
                      ),
                    ],
                  ),
                ),
                if (phone.isNotEmpty) ...[
                  _action(Icons.phone_outlined, 'Call', 'tel:${phone.replaceAll(RegExp(r'[^\d+]'), '')}'),
                  _action(Icons.sms_outlined, 'Text', 'sms:${phone.replaceAll(RegExp(r'[^\d+]'), '')}'),
                ],
                const SizedBox(width: 4),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      occupied ? '\$${lease.rentAmount.toStringAsFixed(0)}' : '—',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: occupied ? AppColors.positive : AppColors.muted,
                      ),
                    ),
                    if (occupied)
                      const Text('per month',
                          style: TextStyle(fontSize: 10.5, color: AppColors.muted)),
                  ],
                ),
                const Icon(Icons.chevron_right, color: AppColors.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _action(IconData icon, String tip, String uri) => IconButton(
        tooltip: tip,
        visualDensity: VisualDensity.compact,
        icon: Icon(icon, size: 20, color: AppColors.primary),
        onPressed: () async {
          try {
            await launchUrl(Uri.parse(uri), mode: LaunchMode.externalApplication);
          } catch (_) {}
        },
      );

  IconData _icon(String type) {
    switch (type.toLowerCase()) {
      case 'garage':
        return Icons.garage_outlined;
      case 'parking':
      case 'parking lot':
        return Icons.local_parking;
      case 'storage':
        return Icons.inventory_2_outlined;
      case 'commercial':
      case 'store front':
        return Icons.storefront_outlined;
      default:
        return Icons.apartment_outlined;
    }
  }

  Widget _empty(bool noUnits) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Column(
          children: [
            const Icon(Icons.search_off, size: 36, color: AppColors.muted),
            const SizedBox(height: 8),
            Text(noUnits ? 'No units yet' : 'No units match',
                style: const TextStyle(
                    fontWeight: FontWeight.w700, color: AppColors.ink)),
            const SizedBox(height: 4),
            Text(
                noUnits
                    ? 'Tap Add unit to create the first one.'
                    : 'Try clearing the search or filters.',
                style: const TextStyle(color: AppColors.muted)),
            if (!noUnits)
              TextButton(
                onPressed: () => setState(() {
                  _search.clear();
                  _beds.clear();
                  _occ = _Occ.all;
                }),
                child: const Text('Clear filters'),
              ),
          ],
        ),
      );

  // ---------------------------------------------------------------
  // adding / removing
  // ---------------------------------------------------------------
  Future<void> _setCount(AppSession s, PropertyModel p, int n) async {
    try {
      final updated = p.copyWith(numUnits: n);
      await s.propertyRepo.updateProperty(updated);
      s.propertyCache[p.propertyId] = updated;
      s.notifyListeners();
    } catch (_) {}
  }

  Future<UnitModel> _create(AppSession s, PropertyModel p, String name,
      {String type = 'Apartment'}) {
    final unit = UnitModel(
      unitId: '',
      orgId: s.activeOrgId!,
      propertyId: p.propertyId,
      type: type,
      name: name,
      sqft: 0,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    return context
        .read<UnitService>()
        .createUnit(s.activeOrgId!, unit)
        .then((u) {
      s.unitCache[u.unitId] = u;
      return u;
    });
  }

  /// Creates the units the property says it should have.
  Future<void> _addMissing(AppSession s, PropertyModel p, int actual, int n) async {
    setState(() => _busy = true);
    try {
      await Future.wait([
        for (var i = 1; i <= n; i++) _create(s, p, '${p.name} - Unit ${actual + i}'),
      ]);
      s.notifyListeners();
    } catch (e) {
      _snack('Could not add units: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addUnit(AppSession s, PropertyModel p, int actual) async {
    final ctrl = TextEditingController(text: 'Unit ${actual + 1}');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add a unit'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Unit name'),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('Add')),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      await _create(s, p, name);
      await _setCount(s, p, actual + 1);
      s.notifyListeners();
    } catch (e) {
      _snack('Could not add the unit: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _removeSheet(AppSession s, PropertyModel p, List<UnitModel> units) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text('Remove a unit',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('Units with an active lease cannot be removed.',
                    style: TextStyle(fontSize: 13, color: AppColors.muted)),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final u in units)
                      Builder(builder: (_) {
                        final leased = _activeLease(s, u) != null;
                        return ListTile(
                          enabled: !leased,
                          leading: Icon(_icon(u.type)),
                          title: Text(u.name),
                          subtitle: Text(leased ? 'Active lease' : 'Vacant',
                              style: TextStyle(
                                  color: leased
                                      ? AppColors.danger
                                      : AppColors.muted)),
                          trailing: Icon(
                              leased ? Icons.block : Icons.delete_outline,
                              color: leased ? AppColors.muted : AppColors.danger),
                          onTap: leased
                              ? null
                              : () async {
                                  Navigator.pop(ctx);
                                  await _confirmRemove(s, p, u, units.length);
                                },
                        );
                      }),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmRemove(
      AppSession s, PropertyModel p, UnitModel u, int actual) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove unit?'),
        content: Text('${u.name} will be removed from this property.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await context.read<UnitService>().deleteUnit(u);
      s.unitCache.remove(u.unitId);
      await _setCount(s, p, actual - 1);
      s.notifyListeners();
    } catch (e) {
      _snack('Could not remove the unit: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Widget _card({required Widget child}) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
        ),
        child: child,
      );
}

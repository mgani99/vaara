import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:my_app/onboarding/service/address_lookup_service.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';

import '../controller/property_creation_controller.dart';
import '../domain/property_type.dart';

/// Add Property, in four short steps: Type, Address, Details, Review.
/// Pops with the new property id.
class PropertyCreationScreen extends StatefulWidget {
  const PropertyCreationScreen({super.key});

  @override
  State<PropertyCreationScreen> createState() => _PropertyCreationScreenState();
}

class _PropertyCreationScreenState extends State<PropertyCreationScreen> {
  static const _stepNames = ['Type', 'Address', 'Details', 'Review'];
  static const _buildingTypes = ['Retail', 'Office', 'Industrial', 'Mixed use', 'Other'];

  int _step = 0;
  PropertyType _type = PropertyType.sfm;

  // ---- address
  final _search = TextEditingController();
  final _name = TextEditingController();
  final _street = TextEditingController();
  final _city = TextEditingController();
  final _state = TextEditingController();
  List<AddressResult> _suggestions = [];
  bool _searching = false;
  bool _searched = false; // a search finished (so "no matches" is meaningful)
  bool _addressConfirmed = false;
  Timer? _debounce;

  // ---- single family
  int _beds = 2;
  double _baths = 1;
  final _sqft = TextEditingController();
  final _rent = TextEditingController();
  final _tenantName = TextEditingController();
  final _tenantEmail = TextEditingController();

  // ---- multi family / commercial
  final _unitCount = TextEditingController(text: '2');
  final _prefix = TextEditingController(text: 'Unit');
  int _defBeds = 1;
  double _defBaths = 1;
  final _defSqft = TextEditingController();
  String _buildingType = _buildingTypes.first;
  final _totalSqft = TextEditingController();
  List<UnitDraft> _units = [];
  final Set<int> _customised = {};

  bool get _isSfm => _type == PropertyType.sfm;
  bool get _isCommercial => _type == PropertyType.commercial;

  @override
  void initState() {
    super.initState();
    _rebuildUnits();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    for (final c in [
      _search, _name, _street, _city, _state, _sqft, _rent, _tenantName,
      _tenantEmail, _unitCount, _prefix, _defSqft, _totalSqft,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  // ===========================================================
  // ADDRESS
  // ===========================================================
  void _onSearchChanged(String value) {
    _debounce?.cancel();
    if (value.trim().length < 3) {
      setState(() {
        _suggestions = [];
        _searched = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      if (!mounted) return;
      setState(() => _searching = true);
      try {
        final results = await context.read<AddressLookupService>().search(value);
        if (!mounted) return;
        setState(() {
          _suggestions = results;
          _searched = true;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _suggestions = [];
          _searched = true;
        });
      } finally {
        if (mounted) setState(() => _searching = false);
      }
    });
  }

  void _pick(AddressResult r) {
    _street.text = r.street;
    _city.text = r.city;
    _state.text = abbreviateState(r.state);
    if (_name.text.trim().isEmpty) {
      _name.text = extractStreetName(r.street);
    }
    setState(() => _suggestions = []);
    _confirmAddress();
  }

  /// Lets the person check or type the address parts.
  void _confirmAddress() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 0, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Confirm address',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 14),
            TextField(
                controller: _street,
                textCapitalization: TextCapitalization.words,
                decoration: _dec('Street address')),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                      controller: _city,
                      textCapitalization: TextCapitalization.words,
                      decoration: _dec('City')),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: TextField(
                      controller: _state,
                      textCapitalization: TextCapitalization.characters,
                      decoration: _dec('State')),
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () {
                  if (_street.text.trim().isEmpty ||
                      _city.text.trim().isEmpty ||
                      _state.text.trim().isEmpty) {
                    return;
                  }
                  setState(() {
                    _addressConfirmed = true;
                    if (_name.text.trim().isEmpty) {
                      _name.text = extractStreetName(_street.text.trim());
                    }
                  });
                  Navigator.pop(ctx);
                },
                child: const Text('Use this address'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String get _fullAddress =>
      '${_street.text.trim()}, ${_city.text.trim()}, ${_state.text.trim()}';

  // ===========================================================
  // UNITS (multi family / commercial)
  // ===========================================================
  int get _count => (int.tryParse(_unitCount.text.trim()) ?? 0).clamp(0, 200).toInt();

  void _setCount(int n) {
    _unitCount.text = '${n.clamp(1, 200)}';
    setState(_rebuildUnits);
  }

  /// Regenerates the list from the defaults. Units the person edited by
  /// hand keep their values.
  void _rebuildUnits({bool resetAll = false}) {
    if (resetAll) _customised.clear();
    final word = _prefix.text.trim().isEmpty
        ? (_isCommercial ? 'Suite' : 'Unit')
        : _prefix.text.trim();
    final sq = double.tryParse(_defSqft.text.trim());
    _units = [
      for (var i = 0; i < _count; i++)
        if (_customised.contains(i) && i < _units.length)
          _units[i]
        else
          UnitDraft(
            name: '$word ${i + 1}',
            type: _isCommercial ? 'Commercial' : 'Apartment',
            bedrooms: _isCommercial ? null : _defBeds,
            bathrooms: _isCommercial ? null : _defBaths,
            sqft: sq,
          ),
    ];
  }

  Future<void> _editUnit(int i) async {
    final d = _units[i];
    final name = TextEditingController(text: d.name);
    final sqft = TextEditingController(
        text: d.sqft == null ? '' : d.sqft!.toStringAsFixed(0));
    var beds = d.bedrooms ?? 0;
    var baths = d.bathrooms ?? 0;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Edit unit'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: name, decoration: _dec('Name')),
                const SizedBox(height: 12),
                if (!_isCommercial) ...[
                  _stepper(
                    'Bedrooms',
                    '$beds',
                    () => setLocal(() => beds = beds > 0 ? beds - 1 : 0),
                    () => setLocal(() => beds++),
                  ),
                  const SizedBox(height: 10),
                  _stepper(
                    'Bathrooms',
                    baths.toStringAsFixed(1),
                    () => setLocal(() => baths = baths > 0 ? baths - 0.5 : 0),
                    () => setLocal(() => baths += 0.5),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: sqft,
                  keyboardType: TextInputType.number,
                  decoration: _dec('Square feet', suffix: 'sqft'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Save')),
          ],
        ),
      ),
    );

    if (saved == true && mounted && name.text.trim().isNotEmpty) {
      setState(() {
        _units[i] = UnitDraft(
          name: name.text.trim(),
          type: d.type,
          bedrooms: _isCommercial ? null : beds,
          bathrooms: _isCommercial ? null : baths,
          sqft: double.tryParse(sqft.text.trim()),
        );
        _customised.add(i);
      });
    }
    name.dispose();
    sqft.dispose();
  }

  // ===========================================================
  // VALIDATION + NAVIGATION
  // ===========================================================
  static final _email = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  /// Why "Next" is disabled (null = ready).
  String? get _blocker {
    switch (_step) {
      case 1:
        if (!_addressConfirmed) return 'Search for the address, or enter it manually.';
        if (_name.text.trim().isEmpty) return 'Give the property a name.';
        return null;
      case 2:
        if (_isSfm) {
          final rent = _rent.text.trim();
          if (rent.isNotEmpty) {
            final v = double.tryParse(rent);
            if (v == null || v <= 0) return 'Enter a valid rent amount.';
            if (_tenantName.text.trim().isEmpty) return 'Add the tenant name.';
            if (!_email.hasMatch(_tenantEmail.text.trim())) {
              return 'Add a valid tenant email.';
            }
          }
          return null;
        }
        if (_count < 1) return 'Add at least one unit.';
        final names = _units.map((u) => u.name.trim().toLowerCase()).toList();
        if (names.any((n) => n.isEmpty)) return 'Every unit needs a name.';
        if (names.toSet().length != names.length) return 'Unit names must be different.';
        return null;
      default:
        return null;
    }
  }

  void _go(int to) => setState(() => _step = to);

  Future<void> _create() async {
    final ctrl = context.read<PropertyCreationController>();
    final session = context.read<AppSession>();
    final rent = double.tryParse(_rent.text.trim());
    final sqft = double.tryParse(_isCommercial ? _totalSqft.text.trim() : _sqft.text.trim());

    try {
      final id = await ctrl.createProperty(
        session: session,
        name: _name.text.trim(),
        address: _street.text.trim(),
        city: _city.text.trim(),
        state: _state.text.trim(),
        type: mapPropertyType(_type),
        sqft: sqft,
        buildingType: _isCommercial ? _buildingType : null,
        rent: _isSfm ? rent : null,
        tenantName: _isSfm && rent != null ? _tenantName.text.trim() : null,
        tenantEmail: _isSfm && rent != null ? _tenantEmail.text.trim() : null,
        bedrooms: _isSfm ? _beds : null,
        bathrooms: _isSfm ? _baths : null,
        units: _isSfm ? null : _units,
      );
      if (!mounted) return;
      Navigator.pop(context, id);
    } catch (e) {
      if (!mounted) return;
      final msg = e is TimeoutException
          ? (e.message ?? 'Timed out.')
          : 'Could not create the property: $e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 8)),
      );
    }
  }

  // ===========================================================
  // BUILD
  // ===========================================================
  @override
  Widget build(BuildContext context) {
    final creator = context.watch<PropertyCreationController>();
    final saving = creator.saving;
    final blocker = _blocker;
    final last = _step == _stepNames.length - 1;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Add property'),
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: Stack(
        children: [
          Column(
            children: [
              _StepHeader(names: _stepNames, current: _step),
              Expanded(
                child: SingleChildScrollView(
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        child: KeyedSubtree(
                          key: ValueKey(_step),
                          child: switch (_step) {
                            0 => _typeStep(),
                            1 => _addressStep(),
                            2 => _detailsStep(),
                            _ => _reviewStep(),
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              _bottomBar(last, blocker, saving),
            ],
          ),
          if (saving)
            ColoredBox(
              color: const Color(0x66000000),
              child: Center(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 14),
                        Text(creator.progress.isEmpty
                            ? 'Saving…'
                            : creator.progress),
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

  Widget _bottomBar(bool last, String? blocker, bool saving) {
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (blocker != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(blocker,
                          style: const TextStyle(
                              fontSize: 12.5, color: AppColors.warning)),
                    ),
                  Row(
                    children: [
                      if (_step > 0) ...[
                        OutlinedButton(
                          // The app theme makes outlined buttons full width,
                          // which cannot sit in a Row.
                          style: OutlinedButton.styleFrom(
                              minimumSize: const Size(96, 48)),
                          onPressed: saving ? null : () => _go(_step - 1),
                          child: const Text('Back'),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: FilledButton(
                          onPressed: saving || blocker != null
                              ? null
                              : () => last ? _create() : _go(_step + 1),
                          child: Text(last ? 'Create property' : 'Continue'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ===========================================================
  // STEP 1 - TYPE
  // ===========================================================
  Widget _typeStep() {
    Widget card(PropertyType t, IconData icon, String title, String sub) {
      final on = _type == t;
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() {
            _type = t;
            _prefix.text = t == PropertyType.commercial ? 'Suite' : 'Unit';
            _rebuildUnits(resetAll: true);
          }),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: on ? AppColors.primarySoft : AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: on ? AppColors.primary : AppColors.border,
                  width: on ? 1.6 : 1),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: on ? AppColors.primary : AppColors.bg,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon,
                      color: on ? Colors.white : AppColors.muted, size: 22),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppColors.ink)),
                      const SizedBox(height: 2),
                      Text(sub,
                          style: const TextStyle(
                              fontSize: 12.5, color: AppColors.muted)),
                    ],
                  ),
                ),
                Icon(on ? Icons.check_circle : Icons.circle_outlined,
                    color: on ? AppColors.primary : AppColors.border),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title('What are you adding?', 'You can change units and rent later.'),
        card(PropertyType.sfm, Icons.home_outlined, 'Single-family home',
            'One home, one unit'),
        card(PropertyType.multifamily, Icons.apartment_outlined,
            'Multi-family building', 'Several apartments under one address'),
        card(PropertyType.commercial, Icons.storefront_outlined,
            'Commercial building', 'Retail, office or industrial suites'),
      ],
    );
  }

  // ===========================================================
  // STEP 2 - ADDRESS
  // ===========================================================
  Widget _addressStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title('Where is it?', 'Search the address and we will fill in the rest.'),
        if (_addressConfirmed)
          _card(
            child: Row(
              children: [
                const Icon(Icons.location_on_outlined, color: AppColors.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_street.text.trim(),
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, color: AppColors.ink)),
                      Text('${_city.text.trim()}, ${_state.text.trim()}',
                          style: const TextStyle(
                              fontSize: 12.5, color: AppColors.muted)),
                    ],
                  ),
                ),
                TextButton(onPressed: _confirmAddress, child: const Text('Edit')),
              ],
            ),
          )
        else ...[
          TextField(
            controller: _search,
            onChanged: _onSearchChanged,
            textInputAction: TextInputAction.search,
            decoration: _dec('Search address',
                hint: '123 Main St, Springfield',
                prefix: const Icon(Icons.search),
                suffixWidget: _searching
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : null),
          ),
          if (_suggestions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Material(
              color: AppColors.surface,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: AppColors.border),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < _suggestions.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.place_outlined, size: 20),
                      title: Text(_suggestions[i].formatted,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () => _pick(_suggestions[i]),
                    ),
                  ],
                ],
              ),
              ),
            )
          else if (_searched && !_searching)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('No matches. Try fewer words, or enter it manually.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _confirmAddress,
              icon: const Icon(Icons.edit_location_alt_outlined, size: 18),
              label: const Text('Enter address manually'),
            ),
          ),
        ],
        const SizedBox(height: 16),
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          onChanged: (_) => setState(() {}),
          decoration: _dec('Property name', hint: 'Oak Street Duplex'),
        ),
      ],
    );
  }

  // ===========================================================
  // STEP 3 - DETAILS
  // ===========================================================
  Widget _detailsStep() => _isSfm ? _sfmDetails() : _unitsDetails();

  Widget _sfmDetails() {
    final hasRent = _rent.text.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title('About the home', 'All optional. Fill what you know.'),
        _card(
          child: Column(
            children: [
              _stepper('Bedrooms', '$_beds',
                  () => setState(() => _beds = _beds > 0 ? _beds - 1 : 0),
                  () => setState(() => _beds++)),
              const SizedBox(height: 10),
              _stepper('Bathrooms', _baths.toStringAsFixed(1),
                  () => setState(() => _baths = _baths > 0 ? _baths - 0.5 : 0),
                  () => setState(() => _baths += 0.5)),
              const SizedBox(height: 12),
              TextField(
                controller: _sqft,
                keyboardType: TextInputType.number,
                decoration: _dec('Square feet', suffix: 'sqft'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _title('Is it rented?', 'Add the rent to set up a lease and tenant now.'),
        _card(
          child: Column(
            children: [
              TextField(
                controller: _rent,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: _dec('Monthly rent', prefixText: '\$ '),
              ),
              if (hasRent) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _tenantName,
                  textCapitalization: TextCapitalization.words,
                  onChanged: (_) => setState(() {}),
                  decoration: _dec('Tenant name'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _tenantEmail,
                  keyboardType: TextInputType.emailAddress,
                  onChanged: (_) => setState(() {}),
                  decoration: _dec('Tenant email'),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _unitsDetails() {
    final word = _isCommercial ? 'suites' : 'units';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_isCommercial) ...[
          _title('About the building', 'Optional.'),
          _card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Building type',
                    style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in _buildingTypes)
                      ChoiceChip(
                        label: Text(t),
                        selected: _buildingType == t,
                        onSelected: (_) => setState(() => _buildingType = t),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _totalSqft,
                  keyboardType: TextInputType.number,
                  decoration: _dec('Total square feet', suffix: 'sqft'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        _title('How many $word?', 'We create them now. Rent and tenants come later.'),
        _card(
          child: Column(
            children: [
              Row(
                children: [
                  IconButton.outlined(
                    onPressed: _count > 1 ? () => _setCount(_count - 1) : null,
                    icon: const Icon(Icons.remove),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _unitCount,
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w700),
                      decoration: _dec('Number of $word'),
                      onChanged: (_) => setState(_rebuildUnits),
                    ),
                  ),
                  IconButton.outlined(
                    onPressed: _count < 200 ? () => _setCount(_count + 1) : null,
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _prefix,
                decoration: _dec('Name prefix',
                    hint: _isCommercial ? 'Suite' : 'Unit',
                    helper: 'Names become ${_prefix.text.trim().isEmpty ? (_isCommercial ? 'Suite' : 'Unit') : _prefix.text.trim()} 1, 2, 3...'),
                onChanged: (_) => setState(_rebuildUnits),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _title('Typical $word', 'Applied to every one. Edit any below.'),
        _card(
          child: Column(
            children: [
              if (!_isCommercial) ...[
                _stepper('Bedrooms', '$_defBeds', () {
                  setState(() {
                    _defBeds = _defBeds > 0 ? _defBeds - 1 : 0;
                    _rebuildUnits();
                  });
                }, () {
                  setState(() {
                    _defBeds++;
                    _rebuildUnits();
                  });
                }),
                const SizedBox(height: 10),
                _stepper('Bathrooms', _defBaths.toStringAsFixed(1), () {
                  setState(() {
                    _defBaths = _defBaths > 0 ? _defBaths - 0.5 : 0;
                    _rebuildUnits();
                  });
                }, () {
                  setState(() {
                    _defBaths += 0.5;
                    _rebuildUnits();
                  });
                }),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _defSqft,
                keyboardType: TextInputType.number,
                decoration: _dec('Square feet each', suffix: 'sqft'),
                onChanged: (_) => setState(_rebuildUnits),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _title('Your $word (${_units.length})', 'Tap one to change its name or size.'),
        _card(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < _units.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                ListTile(
                  dense: true,
                  title: Text(_units[i].name,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(_unitSummary(_units[i])),
                  trailing: const Icon(Icons.edit_outlined, size: 18),
                  onTap: () => _editUnit(i),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  String _unitSummary(UnitDraft u) {
    final parts = <String>[
      if (u.bedrooms != null) '${u.bedrooms} bd',
      if (u.bathrooms != null) '${u.bathrooms!.toStringAsFixed(1)} ba',
      if (u.sqft != null) '${u.sqft!.toStringAsFixed(0)} sqft',
    ];
    return parts.isEmpty ? 'No size set' : parts.join(' · ');
  }

  // ===========================================================
  // STEP 4 - REVIEW
  // ===========================================================
  Widget _reviewStep() {
    final rent = double.tryParse(_rent.text.trim());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title('Review', 'Check the details, then create the property.'),
        _reviewCard(
          'Property',
          0,
          [
            _kv('Name', _name.text.trim()),
            _kv('Type', switch (_type) {
              PropertyType.sfm => 'Single-family home',
              PropertyType.multifamily => 'Multi-family building',
              PropertyType.commercial => 'Commercial building',
            }),
          ],
        ),
        const SizedBox(height: 12),
        _reviewCard('Address', 1, [_kv('Address', _fullAddress)]),
        const SizedBox(height: 12),
        if (_isSfm)
          _reviewCard('Home', 2, [
            _kv('Bedrooms', '$_beds'),
            _kv('Bathrooms', _baths.toStringAsFixed(1)),
            if (_sqft.text.trim().isNotEmpty) _kv('Size', '${_sqft.text.trim()} sqft'),
            _kv('Rent', rent == null ? 'Not rented yet' : '\$${rent.toStringAsFixed(0)} / month'),
            if (rent != null) _kv('Tenant', '${_tenantName.text.trim()} · ${_tenantEmail.text.trim()}'),
          ])
        else
          _reviewCard(_isCommercial ? 'Suites' : 'Units', 2, [
            if (_isCommercial) _kv('Building', _buildingType),
            _kv('Count', '${_units.length}'),
            _kv('Names', _units.length <= 3
                ? _units.map((u) => u.name).join(', ')
                : '${_units.first.name} ... ${_units.last.name}'),
          ]),
      ],
    );
  }

  Widget _reviewCard(String title, int editStep, List<Widget> rows) {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title,
                    style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink)),
              ),
              TextButton(
                onPressed: () => _go(editStep),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                child: const Text('Edit'),
              ),
            ],
          ),
          ...rows,
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 86,
              child: Text(k,
                  style: const TextStyle(fontSize: 13, color: AppColors.muted)),
            ),
            Expanded(
              child: Text(v,
                  style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink)),
            ),
          ],
        ),
      );

  // ===========================================================
  // SMALL PIECES
  // ===========================================================
  Widget _title(String t, String sub) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t,
                style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: AppColors.ink)),
            const SizedBox(height: 2),
            Text(sub,
                style: const TextStyle(fontSize: 13, color: AppColors.muted)),
          ],
        ),
      );

  Widget _card({required Widget child, EdgeInsets? padding}) => SizedBox(
        width: double.infinity,
        child: Material(
          color: AppColors.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: AppColors.border),
          ),
          child: Padding(
            padding: padding ?? const EdgeInsets.all(14),
            child: child,
          ),
        ),
      );

  Widget _stepper(String label, String value, VoidCallback minus, VoidCallback plus) {
    return Row(
      children: [
        Expanded(
          child: Text(label,
              style: const TextStyle(fontSize: 14, color: AppColors.body)),
        ),
        IconButton.outlined(
            visualDensity: VisualDensity.compact,
            onPressed: minus,
            icon: const Icon(Icons.remove, size: 18)),
        SizedBox(
          width: 52,
          child: Text(value,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        ),
        IconButton.outlined(
            visualDensity: VisualDensity.compact,
            onPressed: plus,
            icon: const Icon(Icons.add, size: 18)),
      ],
    );
  }

  InputDecoration _dec(
    String label, {
    String? hint,
    String? helper,
    String? suffix,
    String? prefixText,
    Widget? prefix,
    Widget? suffixWidget,
  }) {
    OutlineInputBorder b(Color c, [double w = 1]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c, width: w),
        );
    return InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: helper,
      suffixText: suffix,
      prefixText: prefixText,
      prefixIcon: prefix,
      suffixIcon: suffixWidget,
      filled: true,
      fillColor: AppColors.surface,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      enabledBorder: b(AppColors.border),
      focusedBorder: b(AppColors.primary, 1.6),
      border: b(AppColors.border),
    );
  }
}

/// Numbered progress along the top.
class _StepHeader extends StatelessWidget {
  final List<String> names;
  final int current;
  const _StepHeader({required this.names, required this.current});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Row(
            children: [
              for (var i = 0; i < names.length; i++) ...[
                if (i > 0)
                  Expanded(
                    child: Container(
                      height: 2,
                      margin: const EdgeInsets.only(bottom: 18),
                      color: i <= current ? AppColors.primary : AppColors.border,
                    ),
                  ),
                Column(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i <= current ? AppColors.primary : AppColors.surface,
                        border: Border.all(
                            color: i <= current ? AppColors.primary : AppColors.border,
                            width: 1.6),
                      ),
                      child: i < current
                          ? const Icon(Icons.check, size: 16, color: Colors.white)
                          : Text('${i + 1}',
                              style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: i == current
                                      ? Colors.white
                                      : AppColors.muted)),
                    ),
                    const SizedBox(height: 4),
                    Text(names[i],
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight:
                                i == current ? FontWeight.w700 : FontWeight.w500,
                            color: i == current ? AppColors.ink : AppColors.muted)),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

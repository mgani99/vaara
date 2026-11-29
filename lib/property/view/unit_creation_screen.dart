import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/property/service/unit_service.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';

/// Edit a unit's name, type, address note, description and appliances.
/// (Size and rooms are edited from the unit page's stats row.)
class UnitCreationScreen extends StatefulWidget {
  final String unitId;

  const UnitCreationScreen({super.key, required this.unitId});

  @override
  State<UnitCreationScreen> createState() => _UnitCreationScreenState();
}

class _UnitCreationScreenState extends State<UnitCreationScreen> {
  static const _baseTypes = [
    'Apartment',
    'Residential',
    'Commercial',
    'Store Front',
    'Parking',
    'Garage',
    'Storage',
  ];

  late UnitModel _unit;
  late final TextEditingController _name;
  late final TextEditingController _street;
  late final TextEditingController _description;
  late String _type;
  late bool _fridge, _stove, _dishwasher, _microwave;
  bool _saving = false;
  String _city = '';
  String _state = '';
  String _propertyName = '';

  @override
  void initState() {
    super.initState();
    final session = context.read<AppSession>();
    _unit = session.unitCache[widget.unitId]!;
    final property = session.propertyCache[_unit.propertyId];

    _name = TextEditingController(text: _unit.name);
    _street = TextEditingController(
      text: _unit.address.trim().isNotEmpty
          ? _unit.address
          : '${property?.address ?? ''}, ${_unit.name}',
    );
    _description = TextEditingController(text: _unit.description);
    _type = _unit.type;
    _fridge = _unit.hasRefrigerator;
    _stove = _unit.hasStove;
    _dishwasher = _unit.hasDishwasher;
    _microwave = _unit.hasMicrowave;
    _city = _unit.city.trim().isNotEmpty ? _unit.city : (property?.city ?? '');
    _state = _unit.state.trim().isNotEmpty ? _unit.state : (property?.state ?? '');
    _propertyName = property?.name ?? '';
  }

  @override
  void dispose() {
    _name.dispose();
    _street.dispose();
    _description.dispose();
    super.dispose();
  }

  bool get _valid => _name.text.trim().isNotEmpty && _street.text.trim().isNotEmpty;

  Future<void> _save() async {
    if (!_valid) return;
    final session = context.read<AppSession>();
    final unitService = context.read<UnitService>();
    setState(() => _saving = true);
    try {
      final updated = _unit.copyWith(
        name: _name.text.trim(),
        type: _type,
        address: _street.text.trim(),
        description: _description.text.trim(),
        hasRefrigerator: _fridge,
        hasStove: _stove,
        hasDishwasher: _dishwasher,
        hasMicrowave: _microwave,
      );
      await unitService.repo.updateUnit(updated);
      session.unitCache[widget.unitId] = updated;
      session.notifyListeners();
      if (!mounted) return;
      Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not save: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep a type from older data selectable.
    final types = _baseTypes.contains(_type) ? _baseTypes : [_type, ..._baseTypes];

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: Text(
          _propertyName.isEmpty ? 'Edit unit' : 'Edit unit · $_propertyName',
          overflow: TextOverflow.ellipsis,
        ),
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _card('Unit', [
                          TextField(
                            controller: _name,
                            textCapitalization: TextCapitalization.words,
                            onChanged: (_) => setState(() {}),
                            decoration: _dec('Unit name'),
                          ),
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String>(
                            value: _type,
                            decoration: _dec('Unit type'),
                            items: [
                              for (final t in types)
                                DropdownMenuItem(value: t, child: Text(t)),
                            ],
                            onChanged: (v) => setState(() => _type = v ?? _type),
                          ),
                        ]),
                        const SizedBox(height: 12),
                        _card('Location', [
                          TextField(
                            controller: _street,
                            onChanged: (_) => setState(() {}),
                            decoration: _dec('Street address'),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(child: _readOnly('City', _city)),
                              const SizedBox(width: 12),
                              Expanded(child: _readOnly('State', _state)),
                            ],
                          ),
                        ]),
                        const SizedBox(height: 12),
                        _card('Description', [
                          TextField(
                            controller: _description,
                            minLines: 3,
                            maxLines: 8,
                            keyboardType: TextInputType.multiline,
                            decoration: _dec('Description (optional)'),
                          ),
                        ]),
                        const SizedBox(height: 12),
                        _card('Appliances included', [
                          _switch('Refrigerator', _fridge,
                              (v) => setState(() => _fridge = v)),
                          _switch('Stove', _stove, (v) => setState(() => _stove = v)),
                          _switch('Dishwasher', _dishwasher,
                              (v) => setState(() => _dishwasher = v)),
                          _switch('Microwave', _microwave,
                              (v) => setState(() => _microwave = v)),
                        ]),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(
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
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _valid && !_saving ? _save : null,
                        child: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2))
                            : const Text('Save'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(String title, List<Widget> children) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.ink)),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      );

  Widget _switch(String label, bool value, ValueChanged<bool> onChanged) =>
      SwitchListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        value: value,
        onChanged: onChanged,
      );

  Widget _readOnly(String label, String value) => InputDecorator(
        decoration: _dec(label).copyWith(fillColor: AppColors.bg),
        child: Text(value.isEmpty ? '—' : value,
            style: const TextStyle(color: AppColors.body)),
      );

  InputDecoration _dec(String label) {
    OutlineInputBorder b(Color c, [double w = 1]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c, width: w),
        );
    return InputDecoration(
      labelText: label,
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

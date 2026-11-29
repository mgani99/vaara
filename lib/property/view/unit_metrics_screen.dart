import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/property/service/unit_service.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';

/// Size and rooms of a unit. Opens from the stats row on the unit page.
class UnitMetricsScreen extends StatefulWidget {
  final String unitId;

  const UnitMetricsScreen({super.key, required this.unitId});

  @override
  State<UnitMetricsScreen> createState() => _UnitMetricsScreenState();
}

class _UnitMetricsScreenState extends State<UnitMetricsScreen> {
  late UnitModel _unit;
  late final TextEditingController _sqft;
  late int _bedrooms;
  late double _bathrooms;
  bool _saving = false;

  bool get _residential {
    final t = _unit.type.toLowerCase();
    return t == 'apartment' || t == 'residential' || t == 'house' || t.isEmpty;
  }

  @override
  void initState() {
    super.initState();
    _unit = context.read<AppSession>().unitCache[widget.unitId]!;
    _bedrooms = _unit.bedrooms ?? 0;
    _bathrooms = _unit.bathrooms ?? 0.0;
    _sqft = TextEditingController(
      text: _unit.sqft != null && _unit.sqft! > 0
          ? _unit.sqft!.toStringAsFixed(0)
          : '',
    );
  }

  @override
  void dispose() {
    _sqft.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final session = context.read<AppSession>();
    final unitService = context.read<UnitService>();
    setState(() => _saving = true);
    try {
      final updated = _unit.copyWith(
        sqft: double.tryParse(_sqft.text.trim()),
        bedrooms: _residential ? _bedrooms : null,
        bathrooms: _residential ? _bathrooms : null,
      );
      await unitService.repo.updateUnit(updated);
      session.unitCache[_unit.unitId] = updated;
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
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: Text('Size & rooms · ${_unit.name}', overflow: TextOverflow.ellipsis),
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: _sqft,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: 'Square feet',
                              suffixText: 'sqft',
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                          if (_residential) ...[
                            const SizedBox(height: 16),
                            _stepper(
                              'Bedrooms',
                              '$_bedrooms',
                              () => setState(
                                  () => _bedrooms = _bedrooms > 0 ? _bedrooms - 1 : 0),
                              () => setState(() => _bedrooms++),
                            ),
                            const SizedBox(height: 12),
                            _stepper(
                              'Bathrooms',
                              _bathrooms.toStringAsFixed(1),
                              () => setState(() =>
                                  _bathrooms = _bathrooms > 0 ? _bathrooms - 0.5 : 0),
                              () => setState(() => _bathrooms += 0.5),
                            ),
                          ],
                        ],
                      ),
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
                        onPressed: _saving ? null : _save,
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

  Widget _stepper(String label, String value, VoidCallback minus, VoidCallback plus) {
    return Row(
      children: [
        Expanded(
          child: Text(label,
              style: const TextStyle(fontSize: 14, color: AppColors.body)),
        ),
        IconButton.outlined(
            onPressed: minus, icon: const Icon(Icons.remove, size: 18)),
        SizedBox(
          width: 56,
          child: Text(value,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        ),
        IconButton.outlined(
            onPressed: plus, icon: const Icon(Icons.add, size: 18)),
      ],
    );
  }
}

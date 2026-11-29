import 'package:my_app/payments/view/rent_charge_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import 'package:my_app/documents/domain/org_document.dart';
import 'package:my_app/documents/model/document_repository.dart';
import 'package:my_app/documents/service/document_service.dart';
import 'package:my_app/esign/domain/lease_extraction.dart';
import 'package:my_app/esign/service/esign_api.dart';
import 'package:my_app/esign/view/send_for_signature_page.dart';
import 'package:my_app/property/view/tenant_creation_page.dart';
import 'package:my_app/route/route_constants.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/property/service/unit_service.dart';
import 'package:my_app/session/app_data.dart';
import 'package:my_app/theme/app_colors.dart';

enum LeasePageMode { newMode, editMode, readMode }

/// New, edit and read-only view of a lease: term, rent, late fees, utilities.
class LeaseCreationScreen extends StatefulWidget {
  final String propertyId;
  final String unitId;
  final String? leaseId;
  final LeasePageMode mode;

  const LeaseCreationScreen({
    super.key,
    required this.propertyId,
    required this.unitId,
    this.leaseId,
    this.mode = LeasePageMode.newMode,
  });

  @override
  State<LeaseCreationScreen> createState() => _LeaseCreationScreenState();
}

class _LeaseCreationScreenState extends State<LeaseCreationScreen> {
  static final _date = DateFormat('MMM d, yyyy');
  static final _money = NumberFormat.currency(symbol: '\$', decimalDigits: 2);

  static const _utilities = <(String, String)>[
    ('electricity', 'Electricity'),
    ('gas', 'Gas'),
    ('heat', 'Heating'),
    ('water', 'Water'),
    ('sewer', 'Sewer'),
    ('trash', 'Waste'),
  ];

  late bool _readOnly;
  bool _saving = false;

  // The unit's current real lease, if this form is replacing it.
  LeaseDetailsModel? _replacing;
  // The lease being edited (edit / read modes).
  LeaseDetailsModel? _existing;

  String _leaseType = 'Yearly'; // Yearly | M2M
  late DateTime _start;
  late DateTime _end;
  int _dueDay = 1;
  bool _dueTouched = false;
  String _firstMonth = 'prorate'; // prorate | full | skip
  bool _carryTenants = true;

  String _lateType = 'fixed'; // fixed | calculated
  final _rent = TextEditingController();
  final _deposit = TextEditingController();
  final _lateAmount = TextEditingController();
  final _grace = TextEditingController(text: '0');
  final Map<String, String> _util = {
    'electricity': 'tenant',
    'gas': 'tenant',
    'heat': 'owner',
    'water': 'owner',
    'trash': 'owner',
    'sewer': 'owner',
  };

  bool get _isNew => widget.mode == LeasePageMode.newMode;

  // Lease read from an existing document (onboarding).
  PickedDoc? _doc;
  LeaseExtraction? _ex;
  bool _reading = false;
  final Map<String, bool> _appliances = {};
  static const _applianceLabels = {
    'hasRefrigerator': 'Refrigerator',
    'hasStove': 'Stove',
    'hasDishwasher': 'Dishwasher',
    'hasMicrowave': 'Microwave',
  };

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  @override
  void initState() {
    super.initState();
    _readOnly = widget.mode == LeasePageMode.readMode;
    final today = _day(DateTime.now());
    _start = today;
    _end = DateTime(today.year + 1, today.month, today.day);

    final s = context.read<AppSession>();
    final unit = s.unitCache[widget.unitId];
    final currentId = unit?.currentLeaseId;
    final current = currentId == null ? null : s.currentLeaseCache[currentId];
    final currentIsReal = current != null &&
        !(current.startDateEpoch == 0 && current.endDateEpoch == 0);

    if (_isNew) {
      _dueDay = _start.day;
      if (currentIsReal) {
        _replacing = current;
        _copyTermsFrom(current);
        // The new lease normally starts when the old one runs out.
        if (current.endDateEpoch > 0) {
          final oldEnd =
              _day(DateTime.fromMillisecondsSinceEpoch(current.endDateEpoch));
          if (oldEnd.isAfter(today)) _start = oldEnd.add(const Duration(days: 1));
        }
        _end = DateTime(_start.year + 1, _start.month, _start.day);
        _dueDay = _start.day;
        _dueTouched = false;
      }
    } else {
      final l = widget.leaseId == null ? null : s.currentLeaseCache[widget.leaseId];
      _existing = l;
      if (l != null) _loadLease(l);
    }
    if (_isNew) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _offerImport());
    }
  }

  // ---------------------------------------------------------------
  // start from an existing lease document
  // ---------------------------------------------------------------
  Future<void> _offerImport() async {
    if (!mounted) return;
    final pick = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('How do you want to start?',
                  style: TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.ink)),
              const SizedBox(height: 4),
              const Text(
                  'Already have a signed lease? Upload it and the rent, deposit, '
                  'dates, utilities, appliances and late fees are filled in for you '
                  'to check.',
                  style: TextStyle(fontSize: 13, color: AppColors.muted)),
              const SizedBox(height: 14),
              FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.upload_file),
                label: const Text('Start from a lease document'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Enter the lease by hand'),
              ),
            ],
          ),
        ),
      ),
    );
    if (pick == true) await _importDocument();
  }

  Future<void> _importDocument() async {
    final orgId = context.read<AppSession>().activeOrgId ?? '';
    try {
      final f = await DocumentService().pick();
      if (f == null) return;
      if (f.contentType != 'application/pdf') {
        _snack('Please choose a PDF. Photos of a lease cannot be read.');
        return;
      }
      setState(() => _reading = true);
      final ex = await EsignApi.instance.extractLease(orgId, f.bytes);
      if (!mounted) return;
      _apply(f, ex);
    } on EsignException catch (e) {
      _snack('Could not read the lease: ${e.message}');
    } catch (e) {
      _snack('Could not read the lease: $e');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  void _apply(PickedDoc f, LeaseExtraction ex) {
    setState(() {
      _doc = f;
      _ex = ex;
      final rent = ex.number('rentAmount');
      if (rent != null && rent > 0) _rent.text = _plain(rent);
      final dep = ex.number('securityDeposit');
      if (dep != null && dep > 0) _deposit.text = _plain(dep);
      final lt = ex.text('leaseType');
      if (lt == 'M2M' || lt == 'Yearly') _leaseType = lt!;
      final st = ex.date('startDate');
      if (st != null) {
        _start = _day(st);
        _end = DateTime(_start.year + 1, _start.month, _start.day);
      }
      final en = ex.date('endDate');
      if (en != null && en.isAfter(_start)) _end = _day(en);
      final due = ex.integer('rentDueDate');
      if (due != null && due >= 1 && due <= 31) {
        _dueDay = due;
        _dueTouched = true;
      } else if (!_dueTouched) {
        _dueDay = _start.day;
      }
      final lft = ex.text('lateFeeType');
      if (lft == 'fixed' || lft == 'calculated') _lateType = lft!;
      final lfa = ex.number('lateFeeAmount');
      if (lfa != null && lfa > 0) _lateAmount.text = _plain(lfa);
      final gp = ex.integer('gracePeriodDays');
      if (gp != null && gp >= 0) _grace.text = '$gp';
      for (final u in _utilities) {
        final v = ex.text(u.$1);
        if (v == 'tenant' || v == 'owner') _util[u.$1] = v!;
      }
      _appliances.clear();
      for (final k in _applianceLabels.keys) {
        final v = ex.flag(k);
        if (v != null) _appliances[k] = v;
      }
    });
  }

  Widget _importBanner() {
    final ex = _ex;
    if (_reading) {
      return const Padding(
        padding: EdgeInsets.only(bottom: 12),
        child: LinearProgressIndicator(),
      );
    }
    if (ex == null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _importDocument,
            icon: const Icon(Icons.upload_file, size: 18),
            label: const Text('Fill in from an existing lease document'),
          ),
        ),
      );
    }
    final low = [
      for (final e in ex.fields.entries)
        if (e.value.lowConfidence && !_applianceLabels.containsKey(e.key)) e.key
    ];
    const names = {
      'rentAmount': 'rent',
      'securityDeposit': 'security deposit',
      'startDate': 'start date',
      'endDate': 'end date',
      'rentDueDate': 'rent due day',
      'lateFeeAmount': 'late fee',
      'gracePeriodDays': 'grace days',
      'lateFeeType': 'late fee type',
      'leaseType': 'lease type',
    };
    final missing = [
      for (final k in const [
        'rentAmount',
        'securityDeposit',
        'startDate',
        'endDate',
        'lateFeeAmount'
      ])
        if (!ex.fields.containsKey(k) && !(k == 'endDate' && _leaseType == 'M2M'))
          names[k]!
    ];
    final found = [
      for (final e in _appliances.entries)
        if (e.value) _applianceLabels[e.key]!
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: AppColors.border),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                const Icon(Icons.fact_check_outlined, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Read from ${_doc?.fileName ?? 'your lease'}',
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, color: AppColors.ink)),
                ),
              ]),
              const SizedBox(height: 6),
              Text(
                  'Check every value below before you save. Anything you correct '
                  'or fill in helps the app read your next lease better.',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.body)),
              if (ex.templateName != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Matched your template "${ex.templateName}".',
                      style: const TextStyle(fontSize: 12.5, color: AppColors.body)),
                ),
              if (missing.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Not found, please enter: ${missing.join(', ')}.',
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.warning)),
                ),
              if (low.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                      'Please double-check: ${low.map((k) => names[k] ?? k).join(', ')}.',
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.warning)),
                ),
              if (found.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Appliances included: ${found.join(', ')} '
                      '(added to the unit when you save).',
                      style: const TextStyle(fontSize: 12.5, color: AppColors.body)),
                ),
              for (final n in ex.notes)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('• $n',
                      style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Values to teach the reader: what the manager ended up with.
  Map<String, Object> _finalValues() {
    final m2m = _leaseType == 'M2M';
    String iso(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final out = <String, Object>{};
    final rent = _rentValue;
    final dep = double.tryParse(_deposit.text.trim()) ?? 0;
    final lf = double.tryParse(_lateAmount.text.trim()) ?? 0;
    final gp = int.tryParse(_grace.text.trim());
    if (rent > 0) out['rentAmount'] = rent;
    if (dep > 0) out['securityDeposit'] = dep;
    if (lf > 0) out['lateFeeAmount'] = lf;
    if (gp != null && gp > 0) out['gracePeriodDays'] = gp;
    out['startDate'] = iso(_start);
    if (!m2m) out['endDate'] = iso(_end);
    if (_dueTouched) out['rentDueDate'] = _dueDay;
    return out;
  }

  /// After the lease is saved: keep the document, teach the reader, apply the
  /// appliances, then walk the manager through template -> tenant -> signing.
  Future<void> _afterImport(AppSession session, UnitModel unit,
      LeaseDetailsModel saved) async {
    final doc = _doc;
    if (doc == null) return;
    final orgId = session.activeOrgId!;
    final repo = DocumentRepository();
    try {
      final id = repo.newId(orgId);
      final path = await DocumentService().upload(orgId: orgId, docId: id, file: doc);
      await repo.save(OrgDocument(
        docId: id,
        orgId: orgId,
        type: DocType.lease,
        title: 'Lease - ${unit.name}',
        ownerKind: DocOwner.unit,
        ownerId: unit.unitId,
        ownerLabel: unit.name,
        fileName: doc.fileName,
        contentType: doc.contentType,
        size: doc.bytes.length,
        storagePath: path,
        uploadedById: session.user?.userId.toString() ?? '',
        uploadedByName: session.user?.fullName ?? '',
        uploadedAt: DateTime.now().millisecondsSinceEpoch,
      ));
    } catch (e) {
      _snack('The lease was saved, but the document could not be stored: $e');
    }
    try {
      await EsignApi.instance.learnExtraction(orgId, doc.bytes, _finalValues());
    } catch (_) {}
    for (final e in _appliances.entries) {
      if (e.value) {
        try {
          await session.unitRepo.updateUnitField(
              orgId: orgId, unitId: unit.unitId, field: e.key, value: true);
        } catch (_) {}
      }
    }
    if (!mounted) return;

    if (!mounted) return;

    var tenants = saved.tenantIds.length;
    if (tenants == 0) {
      final add = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Add the tenant now?'),
          content: const Text(
              'Adding the tenant is part of setting up this lease. Rent charges '
              'start once a tenant is on it.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false), child: const Text('Later')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Add tenant')),
          ],
        ),
      );
      if (add == true && mounted) {
        await Navigator.pushNamed(context, tenantCreationRoute, arguments: {
          'tenantId': '',
          'leaseId': saved.leaseId,
          'mode': TenantPageMode.create,
        });
        if (!mounted) return;
        final fresh = session.currentLeaseCache[saved.leaseId];
        tenants = fresh?.tenantIds.length ?? 0;
      }
    }
    if (tenants == 0 || !mounted) return;

    final sign = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Send for signing?'),
        content: const Text(
            'Choose any of your templates and send it to the tenant to sign.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Choose a template')),
        ],
      ),
    );
    if (sign == true && mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) =>
              SendForSignaturePage(leaseId: saved.leaseId, title: unit.name),
        ),
      );
    }
  }

  void _copyTermsFrom(LeaseDetailsModel l) {
    _rent.text = _plain(l.rentAmount);
    _lateType = l.lateFeeType == 'calculated' ? 'calculated' : 'fixed';
    _lateAmount.text = l.lateFeeAmount > 0 ? _plain(l.lateFeeAmount) : '';
    _grace.text = '${l.gracePeriodDays}';
    _util['electricity'] = l.electricity;
    _util['gas'] = l.gas;
    _util['heat'] = l.heat;
    _util['water'] = l.water;
    _util['sewer'] = l.sewer;
    _util['trash'] = l.trash;
    final t = (l.leaseType ?? 'Yearly').toUpperCase();
    _leaseType = (t == 'M2M' || t == 'MONTHLY') ? 'M2M' : 'Yearly';
  }

  void _loadLease(LeaseDetailsModel l) {
    final draft = l.startDateEpoch == 0 && l.endDateEpoch == 0;
    _copyTermsFrom(l);
    _deposit.text = l.securityDeposit > 0 ? _plain(l.securityDeposit) : '';
    _firstMonth = l.firstMonthRent;
    if (draft) {
      // Created with the property: only the rent is known.
      _dueTouched = l.rentDueDate != null;
      _dueDay = l.rentDueDate ?? _start.day;
      return;
    }
    _start = _day(DateTime.fromMillisecondsSinceEpoch(l.startDateEpoch));
    _end = l.endDateEpoch > 0
        ? _day(DateTime.fromMillisecondsSinceEpoch(l.endDateEpoch))
        : DateTime(_start.year + 1, _start.month, _start.day);
    _dueDay = l.rentDueDate ?? _start.day;
    _dueTouched = true;
  }

  String _plain(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  @override
  void dispose() {
    _rent.dispose();
    _deposit.dispose();
    _lateAmount.dispose();
    _grace.dispose();
    super.dispose();
  }

  double get _rentValue => double.tryParse(_rent.text.trim()) ?? 0;

  // ---------------------------------------------------------------
  // build
  // ---------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final session = context.watch<AppSession>();
    final unit = session.unitCache[widget.unitId];
    final title = _isNew ? 'New lease' : (_readOnly ? 'Lease' : 'Edit lease');

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            if (unit != null)
              Text(unit.name,
                  style: const TextStyle(fontSize: 12, color: Colors.white70)),
          ],
        ),
        actions: [
          if (_readOnly)
            IconButton(
              tooltip: 'Edit lease',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => setState(() => _readOnly = false),
            ),
        ],
      ),
      body: unit == null
          ? const Center(child: Text('This unit is no longer available.'))
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    if (_replacing != null) _replacingBanner(),
                    if (_isNew) _importBanner(),
                    _termCard(),
                    const SizedBox(height: 12),
                    _rentCard(),
                    const SizedBox(height: 12),
                    _lateFeeCard(),
                    const SizedBox(height: 8),
                    _utilitiesCard(),
                    const SizedBox(height: 20),
                    if (!_readOnly)
                      FilledButton(
                        style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(48)),
                        onPressed: _saving ? null : () => _save(unit),
                        child: _saving
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2))
                            : Text(_isNew ? 'Create lease' : 'Save changes'),
                      ),
                  ],
                ),
              ),
            ),
    );
  }

  // ---------------------------------------------------------------
  // sections
  // ---------------------------------------------------------------
  Widget _replacingBanner() {
    final n = _replacing!.tenantIds.length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: AppColors.warningSoft,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, color: AppColors.warning, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'This unit already has a lease. Creating a new one ends the '
                  'current lease the day before the new one starts. Its rent '
                  'history is kept.',
                  style: TextStyle(fontSize: 13, color: AppColors.body),
                ),
              ),
            ],
          ),
          if (n > 0)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                  'Keep the current ${n == 1 ? 'tenant' : '$n tenants'} on the new lease',
                  style: const TextStyle(fontSize: 13.5)),
              value: _carryTenants,
              onChanged: (v) => setState(() => _carryTenants = v),
            ),
        ],
      ),
        ),
      ),
    );
  }

  Widget _termCard() {
    final m2m = _leaseType == 'M2M';
    return _card(
      title: 'Lease term',
      children: [
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'Yearly', label: Text('Fixed term')),
            ButtonSegment(value: 'M2M', label: Text('Month to month')),
          ],
          selected: {_leaseType},
          onSelectionChanged:
              _readOnly ? null : (v) => setState(() => _leaseType = v.first),
        ),
        const SizedBox(height: 12),
        _dateRow('Start date', _start, _pickStart),
        if (!m2m) ...[
          const Divider(height: 1),
          _dateRow('End date', _end, _pickEnd),
          if (!_end.isAfter(_start))
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('The end date must be after the start date.',
                  style: TextStyle(fontSize: 12, color: AppColors.danger)),
            ),
        ] else
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Continues each month until you end it.',
                style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
          ),
      ],
    );
  }

  Widget _rentCard() {
    final preview = _firstMonthPreview();
    return _card(
      title: 'Rent',
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
                child: _moneyField('Monthly rent', _rent,
                    onChanged: (_) => setState(() {}))),
            const SizedBox(width: 12),
            Expanded(child: _moneyField('Security deposit', _deposit)),
          ],
        ),
        const SizedBox(height: 14),
        DropdownButtonFormField<int>(
          value: _dueDay,
          isExpanded: true,
          decoration: _dec('Rent is due on'),
          items: [
            for (var d = 1; d <= 31; d++)
              DropdownMenuItem(
                value: d,
                child: Text(d == _start.day && !_dueTouched
                    ? '${_ordinal(d)} of the month (start date)'
                    : '${_ordinal(d)} of the month'),
              ),
          ],
          onChanged: _readOnly
              ? null
              : (v) => setState(() {
                    _dueDay = v ?? _dueDay;
                    _dueTouched = true;
                  }),
        ),
        const SizedBox(height: 6),
        const Text(
          'A charge is added to the tenant\'s ledger on this day each month. '
          'It can differ from the lease start date, e.g. a lease that starts on '
          'the 15th with rent due on the 1st.',
          style: TextStyle(fontSize: 12, color: AppColors.muted, height: 1.3),
        ),
        if (preview != null) ...[
          const SizedBox(height: 14),
          const Text('First month',
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.ink)),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'prorate', label: Text('Prorate')),
              ButtonSegment(value: 'full', label: Text('Full month')),
              ButtonSegment(value: 'skip', label: Text('None')),
            ],
            selected: {_firstMonth},
            onSelectionChanged:
                _readOnly ? null : (v) => setState(() => _firstMonth = v.first),
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.primarySoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(preview,
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.body, height: 1.35)),
          ),
        ],
      ],
    );
  }

  Widget _lateFeeCard() {
    final amt = double.tryParse(_lateAmount.text.trim()) ?? 0;
    final grace = int.tryParse(_grace.text.trim()) ?? 0;
    final fee = _lateType == 'fixed' ? _money.format(amt) : '${_plain(amt)}% of rent';
    final summary = amt <= 0
        ? 'No late fee'
        : '$fee after $grace day${grace == 1 ? '' : 's'}';

    return _collapsible(
      title: 'Late fee',
      summary: summary,
      children: [
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'fixed', label: Text('Flat amount')),
            ButtonSegment(value: 'calculated', label: Text('% of rent')),
          ],
          selected: {_lateType},
          onSelectionChanged:
              _readOnly ? null : (v) => setState(() => _lateType = v.first),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _lateType == 'fixed'
                  ? _moneyField('Late fee', _lateAmount,
                      onChanged: (_) => setState(() {}))
                  : _numField('Late fee', _lateAmount,
                      suffix: '%', onChanged: (_) => setState(() {})),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _numField('Grace (days)', _grace,
                  digitsOnly: true, onChanged: (_) => setState(() {})),
            ),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'Applies when rent is still unpaid after the grace period. '
          'Leave the amount empty for no late fee.',
          style: TextStyle(fontSize: 12, color: AppColors.muted),
        ),
      ],
    );
  }

  Widget _utilitiesCard() {
    final tenantPays = [
      for (final u in _utilities)
        if (_util[u.$1] == 'tenant') u.$2
    ];
    final summary = tenantPays.isEmpty
        ? 'Owner pays all'
        : 'Tenant pays ${tenantPays.join(', ').toLowerCase()}';

    return _collapsible(
      title: 'Utilities',
      summary: summary,
      children: [
        const Text('Who pays the bill for each utility.',
            style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
        const SizedBox(height: 8),
        for (final u in _utilities)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(u.$2,
                      style: const TextStyle(fontSize: 14, color: AppColors.ink)),
                ),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: 'owner', label: Text('Owner')),
                    ButtonSegment(value: 'tenant', label: Text('Tenant')),
                  ],
                  selected: {_util[u.$1] == 'tenant' ? 'tenant' : 'owner'},
                  onSelectionChanged: _readOnly
                      ? null
                      : (v) => setState(() => _util[u.$1] = v.first),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // ---------------------------------------------------------------
  // first-month preview (mirrors the rent job)
  // ---------------------------------------------------------------
  String? _firstMonthPreview() {
    final rent = _rentValue;
    if (rent <= 0 || _dueDay == _start.day) return null;
    // Only meaningful while the lease's first month is current or ahead.
    final now = DateTime.now();
    if (DateTime(_start.year, _start.month)
        .isBefore(DateTime(now.year, now.month))) {
      return null;
    }

    int dimOf(int y, int m) => DateTime(y, m + 1, 0).day;
    final dim = dimOf(_start.year, _start.month);
    final due =
        DateTime.utc(_start.year, _start.month, _dueDay.clamp(1, dim).toInt());
    final s = DateTime.utc(_start.year, _start.month, _start.day);

    late final int stubDays;
    late final DateTime nextDue;
    if (_start.day < _dueDay) {
      stubDays = due.difference(s).inDays;
      nextDue = due;
    } else {
      final ny = _start.month == 12 ? _start.year + 1 : _start.year;
      final nm = _start.month == 12 ? 1 : _start.month + 1;
      nextDue =
          DateTime.utc(ny, nm, _dueDay.clamp(1, dimOf(ny, nm)).toInt());
      stubDays = nextDue.difference(s).inDays;
    }

    final then =
        'Then ${_money.format(rent)} on ${_date.format(nextDue)}, and on the ${_ordinal(_dueDay)} every month.';
    switch (_firstMonth) {
      case 'full':
        return 'A full ${_money.format(rent)} is charged on ${_date.format(_start)}. $then';
      case 'skip':
        return 'No rent is charged from ${_date.format(_start)} to '
            '${_date.format(nextDue.subtract(const Duration(days: 1)))}. $then';
      default:
        final part = rent * (stubDays / dim).clamp(0.0, 1.0);
        return '${_money.format(double.parse(part.toStringAsFixed(2)))} for the '
            '$stubDays day${stubDays == 1 ? '' : 's'} from ${_date.format(_start)}, '
            'charged on the start date. $then';
    }
  }

  // ---------------------------------------------------------------
  // pickers
  // ---------------------------------------------------------------
  Future<void> _pickStart() async {
    if (_readOnly) return;
    final picked = await showDatePicker(
      context: context,
      initialDate: _start,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      final length = _end.difference(_start);
      _start = _day(picked);
      if (!_dueTouched) _dueDay = _start.day;
      // keep the same term length
      _end = (length.inDays > 0)
          ? _start.add(length)
          : DateTime(_start.year + 1, _start.month, _start.day);
    });
  }

  Future<void> _pickEnd() async {
    if (_readOnly) return;
    final first = _start.add(const Duration(days: 1));
    final picked = await showDatePicker(
      context: context,
      initialDate: _end.isBefore(first) ? first : _end,
      firstDate: first,
      lastDate: DateTime(2100),
    );
    if (picked != null) setState(() => _end = _day(picked));
  }

  // ---------------------------------------------------------------
  // save
  // ---------------------------------------------------------------
  /// Noon UTC keeps the calendar day the same in every time zone.
  static int _epoch(DateTime d) =>
      DateTime.utc(d.year, d.month, d.day, 12).millisecondsSinceEpoch;

  void _snack(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _save(UnitModel unit) async {
    final rent = _rentValue;
    final deposit = double.tryParse(_deposit.text.trim()) ?? 0;
    final lateAmt = double.tryParse(_lateAmount.text.trim()) ?? 0;
    final grace = int.tryParse(_grace.text.trim()) ?? 0;
    final m2m = _leaseType == 'M2M';

    if (rent <= 0) return _snack('Enter the monthly rent.');
    if (!m2m && !_end.isAfter(_start)) {
      return _snack('The end date must be after the start date.');
    }
    if (_lateType == 'calculated' && lateAmt > 100) {
      return _snack('A percentage late fee cannot be more than 100.');
    }

    final session = context.read<AppSession>();
    final unitService = context.read<UnitService>();
    final now = DateTime.now().millisecondsSinceEpoch;
    setState(() => _saving = true);

    try {
      if (_isNew) {
        final lease = LeaseDetailsModel(
          leaseId: '',
          orgId: session.activeOrgId!,
          propertyId: widget.propertyId,
          unitId: widget.unitId,
          tenantIds: const [],
          tenantRoles: const {},
          startDateEpoch: _epoch(_start),
          endDateEpoch: m2m ? 0 : _epoch(_end),
          rentAmount: rent,
          rentDueDate: _dueDay,
          firstMonthRent: _firstMonth,
          securityDeposit: deposit,
          lateFeeType: _lateType,
          lateFeeAmount: lateAmt,
          gracePeriodDays: grace,
          createdAt: now,
          updatedAt: now,
          status: 'active',
          electricity: _util['electricity']!,
          gas: _util['gas']!,
          heat: _util['heat']!,
          water: _util['water']!,
          trash: _util['trash']!,
          sewer: _util['sewer']!,
          leaseType: _leaseType,
        );
        final saved = await unitService.startLease(unit, lease,
            replacing: _replacing, carryTenants: _carryTenants);
        // With tenants carried over, add this month's rent charge now. A lease
        // without tenants gets it when the first tenant is added.
        if (saved.tenantIds.isNotEmpty && mounted) {
          await setUpRentCharges(context, saved);
        }
        if (_doc != null && mounted) {
          await _afterImport(session, unit, saved);
        }
        if (mounted) Navigator.pop(context, 'lease_created');
        return;
      }

      final existing = _existing;
      if (existing == null) {
        _snack('This lease could not be found.');
        return;
      }
      final updated = existing.copyWith(
        leaseType: _leaseType,
        startDateEpoch: _epoch(_start),
        endDateEpoch: m2m ? 0 : _epoch(_end),
        rentAmount: rent,
        rentDueDate: _dueDay,
        firstMonthRent: _firstMonth,
        securityDeposit: deposit,
        lateFeeType: _lateType,
        lateFeeAmount: lateAmt,
        gracePeriodDays: grace,
        electricity: _util['electricity'],
        gas: _util['gas'],
        heat: _util['heat'],
        water: _util['water'],
        trash: _util['trash'],
        sewer: _util['sewer'],
        status: 'active',
        updatedAt: now,
      );
      await session.leaseRepo.updateLease(updated);
      session.updateLeaseInCache(updated);
      if (mounted) Navigator.pop(context, 'lease_updated');
    } catch (e) {
      _snack('Could not save the lease: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ---------------------------------------------------------------
  // small pieces
  // ---------------------------------------------------------------
  String _ordinal(int n) {
    if (n % 100 >= 11 && n % 100 <= 13) return '${n}th';
    switch (n % 10) {
      case 1:
        return '${n}st';
      case 2:
        return '${n}nd';
      case 3:
        return '${n}rd';
      default:
        return '${n}th';
    }
  }

  InputDecoration _dec(String label, {String? prefix, String? suffix}) =>
      InputDecoration(
        labelText: label,
        prefixText: prefix,
        suffixText: suffix,
        isDense: true,
        filled: _readOnly,
        fillColor: AppColors.bg,
        border: const OutlineInputBorder(),
      );

  Widget _moneyField(String label, TextEditingController c,
      {ValueChanged<String>? onChanged}) {
    return _numField(label, c, prefix: '\$', onChanged: onChanged);
  }

  Widget _numField(String label, TextEditingController c,
      {String? prefix,
      String? suffix,
      bool digitsOnly = false,
      ValueChanged<String>? onChanged}) {
    return TextField(
      controller: c,
      readOnly: _readOnly,
      onChanged: onChanged,
      keyboardType: TextInputType.numberWithOptions(decimal: !digitsOnly),
      inputFormatters: [
        FilteringTextInputFormatter.allow(
            digitsOnly ? RegExp(r'\d') : RegExp(r'[\d.]')),
      ],
      decoration: _dec(label, prefix: prefix, suffix: suffix),
    );
  }

  Widget _dateRow(String label, DateTime value, VoidCallback onTap) {
    return InkWell(
      onTap: _readOnly ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(label,
                  style: const TextStyle(fontSize: 14, color: AppColors.muted)),
            ),
            Text(_date.format(value),
                style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink)),
            if (!_readOnly) ...[
              const SizedBox(width: 6),
              const Icon(Icons.calendar_today_outlined,
                  size: 16, color: AppColors.muted),
            ],
          ],
        ),
      ),
    );
  }

  Widget _card({required String title, required List<Widget> children}) {
    return Material(
      color: AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.ink)),
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
    );
  }

  /// A card that stays closed until opened, with a one-line summary.
  Widget _collapsible({
    required String title,
    required String summary,
    required List<Widget> children,
  }) {
    return Material(
      color: AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          maintainState: true,
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          title: Text(title,
              style: const TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.ink)),
          subtitle: Text(summary,
              style: const TextStyle(fontSize: 12.5, color: AppColors.muted)),
          children: children,
        ),
      ),
    );
  }
}

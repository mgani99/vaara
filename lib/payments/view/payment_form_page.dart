import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../finance/model/transaction_repository.dart';
import '../../finance/service/transaction_categorization_service.dart';
import '../../property/domain/property_model.dart';
import '../../session/app_data.dart';
import '../service/payment_service.dart';
import '../domain/rent_credit.dart';
import '../service/ledger_sync.dart';
import '../../finance/service/rent_credit_finance.dart';
import '../../finance/service/repair_ledger.dart';

class PaymentFormPage extends StatefulWidget {
  final PaymentModel? payment;
  final String? unitId;
  final String? tenantId;

  const PaymentFormPage({
    super.key,
    this.payment,
    this.unitId,
    this.tenantId,
  });

  @override
  State<PaymentFormPage> createState() => _PaymentFormPageState();
}

class _PaymentFormPageState extends State<PaymentFormPage> {
  final _formKey = GlobalKey<FormState>();

  late TextEditingController _amountCtrl;
  late TextEditingController _noteCtrl;

  String _paymentType = "Rent";
  String _transactionType = "debit";
  DateTime _selectedDate = DateTime.now();

  late PaymentService _service;

  // One-time rent credit ("adjust"): not cash, reduces the balance.
  String _creditReason = kWorkReason;
  String? _jobId;
  bool _postFinance = false;
  List<RepairJob> _jobs = [];

  final List<String> _paymentTypes = [
    "Rent",
    "Security Deposit",
    "Late Fee",
    "Utility",
    "Damage Fee",
    "Other",
  ];

  // Stored values stay "debit" (a charge) and "credit" (money received);
  // the drop-down shows "Add Charge" and "Tenant Pays".
  final List<String> _transactionTypes = [
    "debit",
    "credit",
    "adjust",
  ];

  @override
  void initState() {
    super.initState();
    _service = context.read<PaymentService>();

    final p = widget.payment;

    _amountCtrl = TextEditingController(text: p?.amount.toString() ?? "");
    _noteCtrl = TextEditingController(text: p?.note ?? "");

    _paymentType = p?.paymentType ?? "Rent";
    _transactionType = p?.transactionType ?? "debit";
    if (p != null && isRentCredit(p)) {
      _transactionType = "adjust";
      _creditReason = p.creditReason ?? kWorkReason;
      _jobId = (p.issueId ?? '').isEmpty ? null : p.issueId;
      _postFinance = p.postedToFinance;
      _paymentType = "Rent";
    }
    _loadJobs();

    _selectedDate = p != null
        ? _fromEpoch(p.effectiveDateEpoch)
        : _dateOnly(DateTime.now());
  }

  bool get _hasJob =>
      _creditReason == kWorkReason && (_jobId ?? '').isNotEmpty;

  Future<void> _loadJobs() async {
    final session = context.read<AppSession>();
    final orgId = session.activeOrgId;
    final unitId = widget.payment?.unitId ?? widget.unitId;
    if (orgId == null || unitId == null) return;
    try {
      final me = session.user?.userId.toString() ?? '';
      final jobs = await RepairLedger(orgId, me).jobsForUnit(unitId);
      if (mounted) setState(() => _jobs = jobs);
    } catch (_) {}
  }

  // Dates are stored as UTC midnight of the calendar day, so every screen
  // (form, history, dashboard) reads the same Y/M/D regardless of timezone.
  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);
  static DateTime _fromEpoch(int e) {
    final u = DateTime.fromMillisecondsSinceEpoch(e, isUtc: true);
    return DateTime(u.year, u.month, u.day);
  }
  int get _selectedEpoch => DateTime.utc(
      _selectedDate.year, _selectedDate.month, _selectedDate.day)
      .millisecondsSinceEpoch;

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );

    if (picked != null) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _savePayment() async {
    if (!_formKey.currentState!.validate()) return;

    final session = context.read<AppSession>();
    final orgId = session.activeOrgId!;

    final amount = double.tryParse(_amountCtrl.text.trim());
    if (amount == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Enter a valid amount")),
      );
      return;
    }

    final isEditing = widget.payment != null;
    final isCredit = _transactionType == "adjust";
    final saveTxType = isCredit ? "credit" : _transactionType;
    final savePayType = isCredit ? kRentCreditType : _paymentType;
    final reason = isCredit ? _creditReason : null;
    final job = isCredit && _creditReason == kWorkReason ? _jobId : null;
    final post = isCredit && (_postFinance || job != null);

    // -----------------------------
    // CREATE OR UPDATE PAYMENT MODEL
    // -----------------------------
    final payment = isEditing
        ? widget.payment!.copyWith(
      amount: amount,
      paymentType: savePayType,
      transactionType: saveTxType,
      creditReason: reason,
      issueId: job,
      postedToFinance: post,
      effectiveDateEpoch: _selectedEpoch,
      note: _noteCtrl.text.trim(),
      recordedAtEpoch: DateTime.now().millisecondsSinceEpoch,
    )
        : PaymentModel(
      paymentId: DateTime.now().millisecondsSinceEpoch.toString(),
      orgId: orgId,
      propertyId: session.unitCache[widget.unitId]!.propertyId,
      unitId: widget.unitId!,
      tenantId: widget.tenantId!,
      transactionType: saveTxType,
      paymentType: savePayType,
      creditReason: reason,
      issueId: job,
      postedToFinance: post,
      amount: amount,
      effectiveDateEpoch: _selectedEpoch,
      note: _noteCtrl.text.trim(),
      status: "active",
      recordedAtEpoch: DateTime.now().toUtc().millisecondsSinceEpoch,

      isDeleted:false,
      deletedAt: null, actualDateEpoch:0, isSystemGenerated: false, validFromEpoch: DateTime.now().toUtc().millisecondsSinceEpoch,
    );

    // -----------------------------
    // SAVE TO FIREBASE
    // -----------------------------
    if (isEditing) {
      await _service.updatePayment(payment, oldAmount: 0);
    } else {
      await _service.addPayment(payment);
    }

    // -----------------------------
    // UPDATE CACHE
    // -----------------------------
    session.updatePaymentInCache(payment);

    // Optional Finance entries (no cash): rent income + repair expense.
    try {
      final fin = RentCreditFinance(
          orgId, session.user?.userId.toString() ?? '');
      if (isEditing) await fin.remove(widget.payment!);
      if (post) await fin.post(payment);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Credit saved, but Finance not updated: $e')));
      }
    }

    // Backdated change: ask the ledger service to rebuild that unit's balances.
    await LedgerSync.afterPaymentChange(session,
        unitId: payment.unitId ?? '',
        epochs: [payment.effectiveDateEpoch, if (isEditing) widget.payment!.effectiveDateEpoch]);

    if (mounted) Navigator.pop(context);
  }

  Future<void> _deletePayment() async {
    final payment = widget.payment;
    if (payment == null) return;

    final session = context.read<AppSession>();
    final finance = TransactionCategorizationService(
      session: session,
      payments: _service,
      transactions: TransactionRepository(),
    );

    final PaymentLinkInfo info;
    try {
      info = await finance.linkInfoForPayment(payment);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not check Finance: $e')));
      return;
    }
    if (!mounted) return;

    if (info.partOfSplit) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Part of a split deposit'),
          content: const Text(
              'This payment is one part of a bank deposit split over several '
              'payments. Undo the categorization in Finance to remove it.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
          ],
        ),
      );
      return;
    }

    final money = NumberFormat.currency(symbol: '\$');
    final String detail;
    if (info.isBank) {
      final r = info.record!;
      detail = 'It is linked to the bank transaction of '
          '${money.format(r.amount)} on '
          '${DateFormat('MMM d, yyyy').format(r.transactionDate)}. That '
          'transaction goes back to Finance as uncategorized; it is not '
          'deleted.';
    } else if (info.isCash) {
      detail = 'It came from a cash entry in Finance, which is deleted too.';
    } else if (info.hasRecord) {
      detail = 'Its entry in Finance is deleted too.';
    } else {
      detail = 'It is not linked to anything in Finance.';
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this payment?'),
        content: Text('$detail\n\nThe amount is also taken out of the '
            'unit\'s balance.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    try {
      await finance.deletePaymentEverywhere(payment);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not delete: $e')));
      return;
    }

    session.paymentCache.remove(payment.paymentId!);
    session.noifyListeners();
    await LedgerSync.afterPaymentChange(session,
        unitId: payment.unitId ?? '', epochs: [payment.effectiveDateEpoch]);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final isEditing = widget.payment != null;

    return Scaffold(
      appBar: AppBar(
        title: Text(isEditing ? "Edit Payment" : "Add Payment"),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _formKey,
          child: ListView(
            children: [
              TextFormField(
                controller: _amountCtrl,
                decoration: const InputDecoration(
                  labelText: "Amount",
                  border: OutlineInputBorder(),
                ),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                validator: (v) =>
                v == null || v.trim().isEmpty ? "Required" : null,
              ),
              const SizedBox(height: 12),

              if (_transactionType != "adjust")
              DropdownButtonFormField<String>(
                value: _paymentType,
                decoration: const InputDecoration(
                  labelText: "Payment Type",
                  border: OutlineInputBorder(),
                ),
                items: _paymentTypes
                    .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                    .toList(),
                onChanged: (v) => setState(() => _paymentType = v!),
              ),
              if (_transactionType != "adjust") const SizedBox(height: 12),

              DropdownButtonFormField<String>(
                value: _transactionType,
                decoration: const InputDecoration(
                  labelText: "Transaction Type",
                  border: OutlineInputBorder(),
                ),
                items: _transactionTypes
                    .map((e) => DropdownMenuItem(
                        value: e,
                        child: Text(e == "credit"
                            ? "Tenant Pays"
                            : e == "adjust"
                                ? "Apply Credit (not cash)"
                                : "Add Charge")))
                    .toList(),
                onChanged: (v) => setState(() => _transactionType = v!),
              ),
              const SizedBox(height: 12),

              if (_transactionType == "adjust") ...[
                DropdownButtonFormField<String>(
                  value: _creditReason,
                  decoration: const InputDecoration(
                    labelText: "Reason for credit",
                    border: OutlineInputBorder(),
                  ),
                  items: kCreditReasons
                      .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                      .toList(),
                  onChanged: (v) => setState(() => _creditReason = v!),
                ),
                const SizedBox(height: 12),
                if (_creditReason == kWorkReason && _jobs.isEmpty) ...[
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text("No repair jobs on this unit to link."),
                  ),
                ],
                if (_creditReason == kWorkReason && _jobs.isNotEmpty) ...[
                  DropdownButtonFormField<String?>(
                    value: _jobs.any((j) => j.id == _jobId) ? _jobId : null,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: "Paid by this credit: repair job (optional)",
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                          value: null, child: Text("None")),
                      ..._jobs.map((j) => DropdownMenuItem<String?>(
                          value: j.id,
                          child: Text(j.title.isEmpty ? 'Job' : j.title,
                              overflow: TextOverflow.ellipsis))),
                    ],
                    onChanged: (v) => setState(() => _jobId = v),
                  ),
                  const SizedBox(height: 12),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_hasJob
                      ? "Recorded in Finance (needed for the job)"
                      : "Also record in Finance"),
                  subtitle: Text(_hasJob
                      ? "Marks the job paid by rent credit and adds rent income plus a repair expense. No cash moves."
                      : "Adds rent income and a repair expense. No cash moves."),
                  value: _postFinance || _hasJob,
                  onChanged: _hasJob ? null : (v) => setState(() => _postFinance = v),
                ),
                const SizedBox(height: 12),
              ],

              TextFormField(
                controller: _noteCtrl,
                decoration: const InputDecoration(
                  labelText: "Note",
                  border: OutlineInputBorder(),
                ),
                maxLines: 3,
              ),
              const SizedBox(height: 12),

              ListTile(
                title: Text(
                  "Payment Date: ${DateFormat('MMM dd, yyyy').format(_selectedDate)}",
                ),
                trailing: const Icon(Icons.calendar_today),
                onTap: _pickDate,
              ),

              const SizedBox(height: 20),

              ElevatedButton(
                onPressed: _savePayment,
                child: Text(isEditing ? "Update Payment" : "Add Payment"),
              ),

              const SizedBox(height: 12),

              if (isEditing)
                ElevatedButton(
                  onPressed: _deletePayment,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red.shade50,
                  ),
                  child: const Text(
                    "Delete Payment",
                    style: TextStyle(color: Colors.redAccent),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

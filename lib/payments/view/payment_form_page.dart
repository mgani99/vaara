import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../finance/model/transaction_repository.dart';
import '../../finance/service/transaction_categorization_service.dart';
import '../../property/domain/property_model.dart';
import '../../session/app_data.dart';
import '../service/payment_service.dart';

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

    _selectedDate = p != null
        ? _fromEpoch(p.effectiveDateEpoch)
        : _dateOnly(DateTime.now());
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

    // -----------------------------
    // CREATE OR UPDATE PAYMENT MODEL
    // -----------------------------
    final payment = isEditing
        ? widget.payment!.copyWith(
      amount: amount,
      paymentType: _paymentType,
      transactionType: _transactionType,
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
      transactionType: _transactionType,
      paymentType: _paymentType,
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

    Navigator.pop(context);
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
              const SizedBox(height: 12),

              DropdownButtonFormField<String>(
                value: _transactionType,
                decoration: const InputDecoration(
                  labelText: "Transaction Type",
                  border: OutlineInputBorder(),
                ),
                items: _transactionTypes
                    .map((e) => DropdownMenuItem(
                        value: e,
                        child: Text(e == "credit" ? "Tenant Pays" : "Add Charge")))
                    .toList(),
                onChanged: (v) => setState(() => _transactionType = v!),
              ),
              const SizedBox(height: 12),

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

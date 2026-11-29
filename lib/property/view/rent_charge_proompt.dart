import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:my_app/property/service/rent_chage_service.dart';
import 'package:provider/provider.dart';

import 'package:my_app/payments/service/payment_service.dart';

import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/session/app_data.dart';

/// Run after a lease gets its first tenant (or is created with tenants):
/// adds this month's rent charge straight away, and, when the lease started
/// in an earlier month and nothing has been charged yet, asks once whether to
/// create those months too. Never throws: the nightly job still covers it.
Future<void> setUpRentCharges(BuildContext context, LeaseDetailsModel lease) async {
  try {
    final svc = RentChargeService(
      session: context.read<AppSession>(),
      payments: context.read<PaymentService>(),
    );
    final plan = await svc.plan(lease);

    if (plan.currentDue != null) {
      await svc.create(lease, [plan.currentDue!]);
    }

    if (!context.mounted) return;
    if (plan.noChargesYet && plan.earlierMissing.isNotEmpty) {
      final n = plan.earlierMissing.length;
      final from = DateFormat('MMM yyyy').format(plan.earlierMissing.first);
      final money = NumberFormat.currency(symbol: '\$');
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Earlier months'),
          content: Text(
            'This lease started before this month. Create rent charges of '
                '${money.format(lease.rentAmount)} for the $n earlier '
                '${n == 1 ? 'month' : 'months'} (from $from)?\n\n'
                'They will show as unpaid until you record the payments. Choose '
                '"No" if the tenant is already paid up through this month.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('No, this month only')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Create them')),
          ],
        ),
      );
      if (yes == true) await svc.create(lease, plan.earlierMissing);
    }
  } catch (_) {
    // Best effort; the nightly job creates the charge later.
  }
}
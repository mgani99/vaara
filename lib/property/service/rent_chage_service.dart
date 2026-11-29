import 'package:my_app/payments/service/payment_service.dart';
import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/session/app_data.dart';

/// What is missing from a lease's rent charges.
class RentChargePlan {
  /// This month's due date when it has passed and no charge exists yet.
  final DateTime? currentDue;

  /// Due dates of earlier months (since the lease started) with no charge.
  final List<DateTime> earlierMissing;

  /// True when the unit has no rent charge at all for this lease yet.
  final bool noChargesYet;

  const RentChargePlan({
    this.currentDue,
    this.earlierMissing = const [],
    this.noChargesYet = false,
  });
}

/// Creates the rent charge for a lease right away, instead of waiting for the
/// nightly job. A charge is a "debit" Rent payment marked system generated.
/// It skips any month that already has a rent charge, so running it twice (or
/// next to the nightly job) does not duplicate anything.
class RentChargeService {
  final AppSession session;
  final PaymentService payments;

  RentChargeService({required this.session, required this.payments});

  static const int _maxEarlierMonths = 24;

  static DateTime _due(int year, int month, int dueDay) {
    final last = DateTime.utc(year, month + 1, 0).day;
    return DateTime.utc(year, month, dueDay > last ? last : dueDay, 12);
  }

  Future<RentChargePlan> plan(LeaseDetailsModel lease) async {
    final dueDay = lease.rentDueDate ?? 0;
    // A charge needs a tenant (the ledger lists payments per tenant), a rent
    // amount and a due day.
    if (lease.tenantIds.isEmpty ||
        lease.rentAmount <= 0 ||
        dueDay < 1 ||
        dueDay > 31 ||
        lease.status != 'active') {
      return const RentChargePlan();
    }

    final existing = await payments.paymentRepo
        .fetchPaymentsForUnit(lease.orgId, lease.unitId);
    final chargedMonths = <String>{};
    var anyCharge = false;
    for (final p in existing) {
      if (p.transactionType != 'debit' ||
          p.paymentType != 'Rent' ||
          p.status == 'void') {
        continue;
      }
      final d = DateTime.fromMillisecondsSinceEpoch(p.effectiveDateEpoch,
          isUtc: true);
      chargedMonths.add('${d.year}-${d.month}');
      anyCharge = true;
    }

    final start = lease.startDateEpoch > 0
        ? DateTime.fromMillisecondsSinceEpoch(lease.startDateEpoch, isUtc: true)
        : null;
    final end = lease.endDateEpoch > 0
        ? DateTime.fromMillisecondsSinceEpoch(lease.endDateEpoch, isUtc: true)
        : null;

    bool inLease(DateTime due) {
      final day = DateTime.utc(due.year, due.month, due.day);
      if (start != null &&
          day.isBefore(DateTime.utc(start.year, start.month, start.day))) {
        return false;
      }
      if (end != null &&
          day.isAfter(DateTime.utc(end.year, end.month, end.day))) {
        return false;
      }
      return true;
    }

    final now = DateTime.now();
    final today = DateTime.utc(now.year, now.month, now.day);

    DateTime? currentDue;
    final due = _due(now.year, now.month, dueDay);
    if (!DateTime.utc(due.year, due.month, due.day).isAfter(today) &&
        inLease(due) &&
        !chargedMonths.contains('${now.year}-${now.month}')) {
      currentDue = due;
    }

    final earlier = <DateTime>[];
    if (start != null) {
      var y = start.year;
      var m = start.month;
      while (y < now.year || (y == now.year && m < now.month)) {
        final d = _due(y, m, dueDay);
        if (inLease(d) && !chargedMonths.contains('$y-$m')) earlier.add(d);
        m++;
        if (m > 12) {
          m = 1;
          y++;
        }
      }
    }
    final recent = earlier.length > _maxEarlierMonths
        ? earlier.sublist(earlier.length - _maxEarlierMonths)
        : earlier;

    return RentChargePlan(
      currentDue: currentDue,
      earlierMissing: recent,
      noChargesYet: !anyCharge,
    );
  }

  /// Creates one rent charge per due date. Returns how many were created.
  Future<int> create(LeaseDetailsModel lease, Iterable<DateTime> dueDates) async {
    final tenantId = lease.tenantIds.isEmpty ? null : lease.tenantIds.first;
    if (tenantId == null) return 0;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final today = DateTime.now();
    var count = 0;
    for (final due in dueDates) {
      final effective = due.millisecondsSinceEpoch;
      final payment = PaymentModel(
        paymentId: now.toString(),
        orgId: lease.orgId,
        propertyId: lease.propertyId,
        unitId: lease.unitId,
        tenantId: tenantId,
        transactionType: 'debit',
        paymentType: 'Rent',
        amount: lease.rentAmount,
        effectiveDateEpoch: effective,
        actualDateEpoch: now,
        recordedAtEpoch: now,
        isSystemGenerated: true,
        note: 'Rent charge (added when the lease was set up)',
        status: 'active',
        validFromEpoch: now,
      );
      final id = await payments.paymentRepo.createPayment(payment);
      if (due.year == today.year && due.month == today.month) {
        session.updatePaymentInCache(payment.copyWith(paymentId: id));
      }
      count++;
    }
    return count;
  }
}
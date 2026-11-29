import 'package:my_app/property/model/unit_repository.dart';
import 'package:my_app/session/app_data.dart';

import '../domain/property_model.dart';




class UnitService {
  final UnitRepository repo;
  final AppSession session;

  UnitService({
    required this.repo,
    required this.session,
  });


  Future<List<UnitModel>> getUnits(String orgId) {
    return repo.fetchUnits(orgId);
  }

  Future<List<UnitModel>> getUnitsForProperty(String orgId, String propertyId) async {
    final all = await repo.fetchUnits(orgId);
    return all.where((u) => u.propertyId == propertyId).toList();
  }

  Future<UnitModel> createUnit(String orgId, UnitModel unit) async {
    final id = await repo.createUnit(unit);

    final newUnit = unit.copyWith(unitId: id);

    await repo.updateUnitId(id, orgId);
    return newUnit;
  }


  /// Ends [lease] and frees the unit.
  ///
  /// The lease is kept (status "ended", with its tenants) so rent history and
  /// balances still make sense; only the unit's pointer to it is removed, which
  /// is what stops the rent job from charging it.
  Future<void> vacateUnit(
    UnitModel unit,
    LeaseDetailsModel lease, {
    DateTime? endDate,

    /// True when the scheduled end date arrived by itself.
    bool auto = false,
  }) async {
    final orgId = session.activeOrgId!;
    final when = endDate ?? DateTime.now();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (DateTime(when.year, when.month, when.day).isAfter(today)) {
      // Ending on a future day: the unit stays occupied until then.
      final ending = lease.copyWith(
        status: "ending",
        endDateEpoch: when.millisecondsSinceEpoch,
        updatedAt: now.millisecondsSinceEpoch,
      );
      await session.leaseRepo.updateLease(ending);
      session.updateLeaseInCache(ending);
      return;
    }
    final ended = await _endLease(lease, when,
        pointerUnitId: unit.unitId,
        pointerBefore: unit.currentLeaseId ?? '',
        action: auto ? 'Ended on schedule' : null,
        undoable: !auto);

    await repo.updateUnitField(
      orgId: orgId,
      unitId: unit.unitId,
      field: "currentLeaseId",
      value: null,
    );

    session.updateLeaseInCache(ended);
    final latest = session.unitCache[unit.unitId] ?? unit;

    // Units that were migrated or created before leaseHistory existed may not
    // list this lease yet: make sure the ended lease stays in the history.
    var history = latest.leaseHistory;
    if (lease.leaseId.isNotEmpty && !history.contains(lease.leaseId)) {
      history = [...history, lease.leaseId];
      await repo.updateUnitField(
        orgId: orgId,
        unitId: unit.unitId,
        field: "leaseHistory",
        value: history,
      );
    }
    session.updateUnitInCache(
        latest.copyWith(clearCurrentLease: true, leaseHistory: history));
  }

  /// Finishes leases that were set to end on a future day once that day has
  /// come: the unit becomes vacant. Safe to call often.
  Future<void> settleEndedLeases(Iterable<UnitModel> units) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (final u in units) {
      final id = u.currentLeaseId;
      final l = (id == null || id.isEmpty) ? null : session.currentLeaseCache[id];
      if (l == null || l.status != "ending") continue;
      final end = DateTime.fromMillisecondsSinceEpoch(l.endDateEpoch);
      if (DateTime(end.year, end.month, end.day).isAfter(today)) continue;
      try {
        await vacateUnit(u, l, endDate: end, auto: true);
      } catch (_) {}
    }
  }

  Future<LeaseDetailsModel> _endLease(
    LeaseDetailsModel lease,
    DateTime when, {
    String? action,
    bool undoable = true,
    String? pointerUnitId,
    String pointerBefore = '',
  }) async {
    final ended = lease.copyWith(
      status: "ended",
      endDateEpoch: when.millisecondsSinceEpoch,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await session.leaseRepo.updateLease(ended,
        action: action,
        undoable: undoable,
        pointerUnitId: pointerUnitId,
        pointerBefore: pointerBefore);
    return ended;
  }

  /// Saves [lease] as the unit's current lease. If the unit already has one
  /// ([replacing]) it is ended the day before the new one starts, and its
  /// tenants move across when [carryTenants] is true (a renewal).
  Future<LeaseDetailsModel> startLease(
    UnitModel unit,
    LeaseDetailsModel lease, {
    LeaseDetailsModel? replacing,
    bool carryTenants = false,
  }) async {
    final orgId = session.activeOrgId!;
    var toSave = lease;

    if (replacing != null) {
      final start = DateTime.fromMillisecondsSinceEpoch(lease.startDateEpoch);
      final oldStart = DateTime.fromMillisecondsSinceEpoch(replacing.startDateEpoch);
      var oldEnd = start.subtract(const Duration(days: 1));
      if (replacing.startDateEpoch > 0 && oldEnd.isBefore(oldStart)) {
        oldEnd = DateTime.now();
      }
      final ended = await _endLease(replacing, oldEnd,
          action: 'Replaced by a new lease', undoable: false);
      session.updateLeaseInCache(ended);
      if (carryTenants) {
        toSave = lease.copyWith(
          tenantIds: List<String>.from(replacing.tenantIds),
          tenantRoles: Map<String, String>.from(replacing.tenantRoles),
        );
      }
    }

    final id = await session.leaseRepo.createLease(toSave);
    await session.leaseRepo.updateLeaseId(id, orgId);
    final saved = toSave.copyWith(leaseId: id);

    await repo.updateUnitField(
      orgId: orgId,
      unitId: unit.unitId,
      field: "currentLeaseId",
      value: id,
    );

    // Keep the unit's lease history (ids, oldest first): the lease that was
    // replaced (in case it predates leaseHistory) and the new one.
    final latest = session.unitCache[unit.unitId] ?? unit;
    final history = [...latest.leaseHistory];
    for (final leaseId in [replacing?.leaseId, id]) {
      if (leaseId != null && leaseId.isNotEmpty && !history.contains(leaseId)) {
        history.add(leaseId);
      }
    }
    await repo.updateUnitField(
      orgId: orgId,
      unitId: unit.unitId,
      field: "leaseHistory",
      value: history,
    );

    session.updateLeaseInCache(saved);
    session.updateUnitInCache(
        latest.copyWith(currentLeaseId: id, leaseHistory: history));
    return saved;
  }

  Future<void> updateUnit(String orgId, String unitId, {required int bedrooms, required double bathrooms, required String name, required String type}) async {}

  Future<void> deleteUnit(UnitModel unit) async {
    final orgId = session.activeOrgId!;
    await repo.updateUnitField(
      orgId: orgId,
      unitId: unit.unitId,
      field: "isDeleted",
      value: "true",
    );
    await repo.updateUnitField(
      orgId: orgId,
      unitId: unit.unitId,
      field: "status",
      value: "deleted",
    );

    session.unitCache.remove(unit.unitId);
    // Update cache
    //final updatedUnit = unit.copyWith(status: "deleted", isDeleted: true);
    //session.updateUnitInCache(updatedUnit);
    //session.updatePropertyInCache(session.propertyCache[unit.propertyId]!); // Update property cache if needed
    session.noifyListeners();
  }
}

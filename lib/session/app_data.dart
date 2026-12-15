import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_database/firebase_database.dart';

import 'package:my_app/login/domain/re_user.dart';
import 'package:my_app/login/model/user_repository.dart';
import 'package:my_app/login/service/role_resolver.dart';
import 'package:my_app/login/model/org_user_repository.dart';
import 'package:my_app/payments/repository/payment_repository.dart';

import 'package:my_app/property/domain/property_model.dart';
import 'package:my_app/property/model/property_cache_sync_repository.dart';

import 'package:my_app/property/model/property_repository.dart';
import 'package:my_app/property/model/unit_repository.dart';
import 'package:my_app/property/model/lease_details_repository.dart';
import 'package:my_app/property/model/tenant_repository.dart';

import '../login/domain/orgUser.dart';



class AppSession extends ChangeNotifier {
  // ============================================================
  // USER + ORG + ROLE
  // ============================================================
  ReUser? _user;
  String? _activeOrgId;
  String? _activeOrgName;
  String _activeOrgLogoUrl = '';
  StreamSubscription<DatabaseEvent>? _logoSub;
  String? _activeRole;

  List<Map<String, dynamic>> _organizations = [];

  // ============================================================
  // ORG-SCOPED CACHES
  // ============================================================
  final Map<String, PropertyModel> _propertyCache = {};
  final Map<String, UnitModel> _unitCache = {};
  final Map<String, LeaseDetailsModel> _currentLeaseCache = {};
  final Map<String, TenantModel> _tenantCache = {};
  final Map<String, PropertyValuationModel> _valuationCache = {};
  Map<String, PropertyValuationModel> get valuationCache => _valuationCache;

  final Map<String, Map<String, MonthlyLedgerModel>> _ledgerMonthCache = {};
  Map<String, Map<String, MonthlyLedgerModel>> get ledgerMonthCache => _ledgerMonthCache;


  // ============================================================
  // PAYMENT CACHE
  // ============================================================
  final Map<String, PaymentModel> _paymentCache = {};
  Map<String, PaymentModel> get paymentCache => _paymentCache;

  // ============================================================
  // ORG USERS CACHE
  // ============================================================
  final Map<String, OrgUser> _orgUsersCache = {};
  Map<String, OrgUser> get orgUsersCache => _orgUsersCache;

  // ============================================================
  // USER PROFILE CACHE (ReUser)
  // ============================================================
  final Map<String, ReUser> _userCache = {};
  Map<String, ReUser> get userCache => _userCache;

  // ============================================================
  // REPOSITORIES
  // ============================================================
  final RoleResolver roleResolver;
  final OrgUserRepository orgUserRepo;
  final UserPreferencesRepository prefsRepo;

  final PropertyRepository propertyRepo;
  final UnitRepository unitRepo;
  final LeaseDetailsRepository leaseRepo;
  final TenantRepository tenantRepo;
  final PaymentRepository paymentRepo;

  // ============================================================
  // REALTIME SYNC SERVICE
  // ============================================================
  late final CacheSyncService cacheSync;

  /// True while the org-wide listeners were stopped because of a contractor role.
  bool _syncStoppedForContractor = false;

  /// Tenant ids already looked up for a contractor (found or not), so a missing
  /// tenant is not requested again on every rebuild.
  final Set<String> _tenantLookups = {};

  AppSession({
    required this.roleResolver,
    required this.orgUserRepo,
    required this.prefsRepo,
    required this.propertyRepo,
    required this.unitRepo,
    required this.leaseRepo,
    required this.tenantRepo,
    required this.paymentRepo,
  }) {
    cacheSync = CacheSyncService(
      db: FirebaseDatabase.instance,
      session: this,
    );
  }

  // ============================================================
  // GETTERS
  // ============================================================
  ReUser? get user => _user;
  String? get activeOrgId => _activeOrgId;
  String? get activeOrgName => _activeOrgName;
  /// The organization's logo (orgs/{id}/logoUrl), '' when it has none.
  String get activeOrgLogoUrl => _activeOrgLogoUrl;
  String? get activeRole => _activeRole;

  /// A contractor works from their own jobs only. For this role the session
  /// does not load leases, rents, payments, valuations or the ledger, and the
  /// org-wide live listeners are stopped.
  bool get isContractor => _activeRole == 'contractor';

  /// A tenant's session holds only their own lease, unit, building and tenant
  /// record. Org-wide listeners are stopped for them, like for a contractor.
  bool get isTenantRole => _activeRole == 'tenant';
  /// Portfolios in the order this user chose (new ones go last).
  List<Map<String, dynamic>> get organizations {
    if (_orgOrder.isEmpty) return _organizations;
    int rank(Map<String, dynamic> o) {
      final i = _orgOrder.indexOf('${o['orgId']}');
      return i < 0 ? 1 << 20 : i;
    }
    final out = List<Map<String, dynamic>>.of(_organizations);
    // List.sort is not stable, so tie-break on the original position.
    final pos = {for (var i = 0; i < out.length; i++) out[i]: i};
    out.sort((a, b) {
      final c = rank(a).compareTo(rank(b));
      return c != 0 ? c : pos[a]!.compareTo(pos[b]!);
    });
    return out;
  }

  List<String> _orgOrder = [];
  String? _orgOrderFor;

  String get _orgOrderKey => 'portfolioOrder_${_user?.userId}';

  Future<void> _loadOrgOrder() async {
    final u = _user?.userId.toString();
    if (u == null || _orgOrderFor == u) return;
    _orgOrderFor = u;
    try {
      final prefs = await SharedPreferences.getInstance();
      _orgOrder = prefs.getStringList(_orgOrderKey) ?? [];
      notifyListeners();
    } catch (_) {}
  }

  /// Save the order of portfolio chips on the dashboard (this device).
  Future<void> setOrgOrder(List<String> ids) async {
    _orgOrder = List.of(ids);
    _orgOrderFor = _user?.userId.toString();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_orgOrderKey, _orgOrder);
    } catch (_) {}
  }

  Map<String, PropertyModel> get propertyCache => _propertyCache;
  Map<String, UnitModel> get unitCache => _unitCache;
  Map<String, LeaseDetailsModel> get currentLeaseCache => _currentLeaseCache;
  Map<String, TenantModel> get tenantCache => _tenantCache;

  List<PaymentModel> get recentPayments => _recentPayments;
  final List<PaymentModel> _recentPayments = [];

  // ============================================================
  // CACHE UPDATERS
  // ============================================================
  /// Makes sure the organization's staff (owners, managers, contractors) are in
  /// the cache, for pick-lists like the issue's Property manager. Re-reads them
  /// when none is there, e.g. after the cache was trimmed or never filled.
  Future<void> ensureStaffLoaded() async {
    final orgId = activeOrgId;
    if (orgId == null || isTenantRole) return;
    final hasManager = _orgUsersCache.values
        .any((u) => _managerRoles.any((r) => u.roles[r] == true));
    if (hasManager && _orgUsersCache.length > 1) return;
    try {
      final users = await orgUserRepo.getUsersForOrg(orgId);
      if (users.isEmpty) return;
      for (final u in users) {
        _orgUsersCache[u.userId] = u;
        if (!_userCache.containsKey(u.userId)) {
          final p = await orgUserRepo.getUserProfile(u.userId);
          if (p != null) _userCache[u.userId] = p;
        }
      }
      notifyListeners();
    } catch (_) {}
  }

  void updateOrgUserInCache(OrgUser orgUser) {
    _orgUsersCache[orgUser.userId] = orgUser;
    notifyListeners();
  }

  void updateOrganizationName(String orgId, String newName) {
    for (var org in _organizations) {
      if (org["orgId"] == orgId) {
        org["name"] = newName;
        break;
      }
    }
    notifyListeners();
  }

  void setUser(ReUser user) {
    _user = user;
    notifyListeners();
  }

  void updateValuationInCache(PropertyValuationModel valuation) {
    _valuationCache[valuation.propertyId] = valuation;
    notifyListeners();
  }

  void setOrganizations(List<Map<String, dynamic>> orgs) {
    _organizations = orgs;
    _loadOrgOrder();
    notifyListeners();
  }

  void updateTenantInCache(TenantModel tenant) {
    _tenantCache[tenant.tenantId] = tenant;
    notifyListeners();
  }

  void updateLeaseInCache(LeaseDetailsModel lease) {
    _currentLeaseCache[lease.leaseId] = lease;
    notifyListeners();
  }

  void updateUnitInCache(UnitModel unit) {
    _unitCache[unit.unitId] = unit;
    notifyListeners();
  }

  void updatePaymentInCache(PaymentModel payment) {
    _paymentCache[payment.paymentId] = payment;
    notifyListeners();
  }

  /// Forget the loaded monthly balances so the next screen reads fresh ones.
  void clearLedgerCache() {
    _ledgerMonthCache.clear();
    notifyListeners();
  }

  void updateLedgerMonthInCache(String period, Map<String, MonthlyLedgerModel> monthData) {
    _ledgerMonthCache[period] = monthData;

    // Evict older months if > 3 cached
    if (_ledgerMonthCache.length > 24) {
      final sortedKeys = _ledgerMonthCache.keys.toList()..sort();
      final oldest = sortedKeys.first;
      _ledgerMonthCache.remove(oldest);
    }

    notifyListeners();
  }



  // ============================================================
  // ACTIVE ORG SETTERS
  // ============================================================
  void setActiveOrg(String? orgId) {
    final changed = _activeOrgId != orgId;
    _activeOrgId = orgId;
    _syncStoppedForContractor = false;
    if (changed) _watchLogo(orgId);

    if (orgId != null) {
      cacheSync.attachOrg(orgId);
    } else {
      cacheSync.detachOrg();
    }

    notifyListeners();
  }

  void _watchLogo(String? orgId) {
    _logoSub?.cancel();
    _logoSub = null;
    if (_activeOrgLogoUrl.isNotEmpty) _activeOrgLogoUrl = '';
    if (orgId == null) return;
    try {
      _logoSub = FirebaseDatabase.instance.ref('orgs/$orgId/logoUrl').onValue.listen((e) {
        final v = e.snapshot.value;
        final url = v is String ? v : '';
        if (url != _activeOrgLogoUrl) {
          _activeOrgLogoUrl = url;
          notifyListeners();
        }
      }, onError: (_) {});
    } catch (_) {}
  }

  void setActiveOrgName(String? name) {
    _activeOrgName = name;
    notifyListeners();
  }

  void setActiveRole(String? role) {
    final wasStopped = _syncStoppedForContractor;
    _activeRole = role;

    if (isContractor || isTenantRole) {
      // Stop the live org-wide listeners (payments, leases ...) and drop anything
      // financial that may already have arrived.
      cacheSync.detachOrg();
      _syncStoppedForContractor = true;
      if (isContractor) _currentLeaseCache.clear();
      _paymentCache.clear();
      _valuationCache.clear();
      _ledgerMonthCache.clear();
      _recentPayments.clear();
    } else if (wasStopped && _activeOrgId != null) {
      // Same portfolio, different role (role switcher): start the listeners again.
      cacheSync.attachOrg(_activeOrgId!);
      _syncStoppedForContractor = false;
    }
    notifyListeners();
  }

  // ============================================================
  // CLEAR ORG-SCOPED CACHE
  // ============================================================
  void clearOrgScopedData() {
    _propertyCache.clear();
    _unitCache.clear();
    _currentLeaseCache.clear();
    _tenantCache.clear();
    _valuationCache.clear();
    _orgUsersCache.clear();
    _paymentCache.clear();
    _userCache.clear();
    _ledgerMonthCache.clear();   // ⭐ NEW
    _tenantLookups.clear();
    notifyListeners();
  }

  // ============================================================
  // LOAD ORG-SCOPED DATA (initial load only)
  // ============================================================
  Future<void> loadOrgScopedData() async {
    final orgId = activeOrgId;
    if (orgId == null) return;

    // 1. PROPERTIES
    final properties = await propertyRepo.getPropertiesForOrg(orgId);
    _propertyCache
      ..clear()
      ..addEntries(properties.map((p) => MapEntry(p.propertyId, p)));

    // 2. UNITS
    final units = await unitRepo.getUnitsForOrg(orgId);
    _unitCache
      ..clear()
      ..addEntries(units.map((u) => MapEntry(u.unitId, u)));

    // A contractor gets names only (properties and units above), the managers'
    // profiles, and the tenants of their accepted jobs (loadTenantsForJobs).
    // No leases, rents, payments, valuations or ledger.
    if (isContractor) {
      await _loadContractorScope(orgId);
      return;
    }

    // 3. CURRENT LEASES
    final leases = await leaseRepo.getCurrentLeasesForOrg(orgId);
    _currentLeaseCache
      ..clear()
      ..addEntries(leases.map((l) => MapEntry(l.leaseId, l)));

    // 4. TENANTS
    final tenantIds = leases
        .expand((l) => l.tenantIds ?? [])
        .map((id) => id.toString())
        .toSet()
        .toList();

    final tenants = await tenantRepo.getTenantsByIds(orgId, tenantIds);

    _tenantCache
      ..clear()
      ..addEntries(tenants.map((t) => MapEntry(t.tenantId, t)));

    // A tenant keeps only their own lease, unit, building and tenant record.
    // No other tenants, staff profiles, valuations, payments or ledger.
    if (isTenantRole) {
      _pruneToTenant();
      notifyListeners();
      return;
    }

    // 5. ORG USERS
    final orgUsers = await orgUserRepo.getUsersForOrg(orgId);
    _orgUsersCache
      ..clear()
      ..addEntries(orgUsers.map((u) => MapEntry(u.userId, u)));

    // 6. USER PROFILES
    _userCache.clear();
    for (final orgUser in orgUsers) {
      final profile = await orgUserRepo.getUserProfile(orgUser.userId);
      if (profile != null) {
        _userCache[orgUser.userId] = profile;
      }
    }


    // 7. VALUATIONS
    _valuationCache.clear();
    for (final p in properties) {
      final val = await propertyRepo.getValuation(orgId, p.propertyId);
      if (val != null) {
        _valuationCache[p.propertyId] = val;
      }
    }

    // 8. PAYMENTS — only current month
    final now = DateTime.now();
    final payments = await paymentRepo.fetchPaymentsForMonth(
      orgId,
      now.year,
      now.month,
    );

    _paymentCache
      ..clear()
      ..addEntries(payments.map((p) => MapEntry(p.paymentId, p)));

    await preloadLedgerForPreviousMonth(activeOrgId!);
    notifyListeners();
  }

  static const _managerRoles = ['landlord', 'manager', 'property_manager'];

  void _pruneToTenant() {
    final email = (_user?.email ?? '').trim().toLowerCase();
    final mine = <String>{
      for (final t in _tenantCache.values)
        if (email.isNotEmpty && t.email.trim().toLowerCase() == email) t.tenantId,
    };
    _currentLeaseCache.removeWhere(
        (_, l) => !l.tenantIds.any((id) => mine.contains(id.toString())));
    final unitIds = {for (final l in _currentLeaseCache.values) l.unitId};
    _unitCache.removeWhere((id, _) => !unitIds.contains(id));
    final propIds = {for (final u in _unitCache.values) u.propertyId};
    _propertyCache.removeWhere((id, _) => !propIds.contains(id));
    _tenantCache.removeWhere((id, _) => !mine.contains(id));
    _orgUsersCache.clear();
    _userCache.clear();
    _valuationCache.clear();
    _paymentCache.clear();
    _ledgerMonthCache.clear();
    _recentPayments.clear();
  }

  Future<void> _loadContractorScope(String orgId) async {
    _currentLeaseCache.clear();
    _tenantCache.clear();
    _valuationCache.clear();
    _paymentCache.clear();
    _ledgerMonthCache.clear();
    _tenantLookups.clear();

    // Only the managers (to show who the job is for, and to message them) and the
    // contractor themself; not the tenants or the other contractors.
    final me = _user?.userId.toString();
    final orgUsers = (await orgUserRepo.getUsersForOrg(orgId)).where((u) =>
        u.userId == me || _managerRoles.any((r) => u.roles[r] == true));
    _orgUsersCache
      ..clear()
      ..addEntries(orgUsers.map((u) => MapEntry(u.userId, u)));

    _userCache.clear();
    for (final orgUser in _orgUsersCache.values) {
      final profile = await orgUserRepo.getUserProfile(orgUser.userId);
      if (profile != null) _userCache[orgUser.userId] = profile;
    }
    notifyListeners();
  }

  /// For a contractor: loads the tenants of the given jobs (name and phone for
  /// Call / Text). Ids already looked up are not requested again.
  Future<void> loadTenantsForJobs(Iterable<String> tenantIds, {String? orgId}) async {
    orgId ??= activeOrgId;
    if (orgId == null || !isContractor) return;
    final todo = tenantIds
        .map((e) => e.toString())
        .where((id) => id.isNotEmpty && !_tenantLookups.contains(id))
        .toSet()
        .toList();
    if (todo.isEmpty) return;
    _tenantLookups.addAll(todo);
    try {
      final tenants = await tenantRepo.getTenantsByIds(orgId, todo);
      for (final t in tenants) {
        _tenantCache[t.tenantId] = t;
      }
      if (tenants.isNotEmpty) notifyListeners();
    } catch (_) {
      _tenantLookups.removeAll(todo); // try again next time
    }
  }

  Future<Map<String, MonthlyLedgerModel>> getMonthlyLedger(
      String orgId,
      DateTime monthDate,
      ) async {
    final period = "${monthDate.year}-${monthDate.month.toString().padLeft(2, '0')}";

    // Return from cache
    if (_ledgerMonthCache.containsKey(period)) {

      return _ledgerMonthCache[period]!;
    }

    // Fetch from DB
    final ref = FirebaseDatabase.instance
        .ref("orgs/$orgId/MonthlyLedger/$period");

    final snapshot = await ref.get();
    if (!snapshot.exists) {
      updateLedgerMonthInCache(period, {});
      return {};
    }

    final raw = snapshot.value as Map<dynamic, dynamic>;
    final parsed = <String, MonthlyLedgerModel>{};

    raw.forEach((key, value) {
      parsed[key.toString()] =
          MonthlyLedgerModel.fromMap(key.toString(), Map<String, dynamic>.from(value));
    });

    updateLedgerMonthInCache(period, parsed);
    return parsed;
  }


  Future<List<PaymentModel>> getPaymentsForMonth(String orgId, int year, int month) async {
    return await paymentRepo.fetchPaymentsForMonth(orgId, year, month);
  }

  // ============================================================
  // LOAD USER + ORG + ROLE
  // ============================================================
  Future<void> ensureUserLoaded() async {
    if (_user == null) return;
    if (_activeOrgId != null && _activeRole != null && _activeOrgName != null) {
      return;
    }

    final userId = _user!.userId.toString();

    final orgs = await orgUserRepo.getOrgsForUser(userId);
    setOrganizations(orgs);

    final prefs = await prefsRepo.getPreferences(userId);

    if (prefs?.defaultOrgId != null) {
      final orgId = prefs!.defaultOrgId!;
      final orgUser = await orgUserRepo.getOrgUser(orgId, userId);
      final orgName = await orgUserRepo.getOrgName(orgId);

      if (orgUser != null) {
        final role = await roleResolver.resolveRole(
          userId: userId,
          orgId: orgId,
        );

        setActiveOrg(orgId);
        setActiveOrgName(orgName);
        setActiveRole(role);

        await loadOrgScopedData();
        return;
      }
    }

    final best = await roleResolver.chooseBestOrgAndRole(userId);

    if (best != null) {
      final orgId = best['orgId']!;
      final role = best['role']!;
      final orgName = await orgUserRepo.getOrgName(orgId);

      setActiveOrg(orgId);
      setActiveOrgName(orgName);
      setActiveRole(role);

      await prefsRepo.setDefaultOrg(userId, orgId);

      await loadOrgScopedData();
    }
  }
  Future<void> preloadLedgerForPreviousMonth(String orgId) async {
    final now = DateTime.now();
    final prevMonth = DateTime(now.year, now.month - 1, 1);
    await getMonthlyLedger(orgId, prevMonth);
  }


  // ============================================================
  // CLEAR ENTIRE SESSION
  // ============================================================
  void clear() {
    cacheSync.detachOrg();

    _user = null;
    _activeOrgId = null;
    _activeOrgName = null;
    _activeRole = null;

    clearOrgScopedData();
    _organizations = [];
    _orgOrder = [];
    _orgOrderFor = null;

    notifyListeners();
  }

  Future<void> setDefaultOrg(String orgId) async {
    await prefsRepo.setDefaultOrg(_user!.userId.toString(), orgId);
  }

  void noifyListeners() {
    notifyListeners();
  }
}


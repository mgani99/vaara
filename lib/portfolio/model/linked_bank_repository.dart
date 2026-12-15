import 'package:my_app/finance/domain/bank_transaction.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:my_app/finance/domain/bank_overview.dart';
import 'package:my_app/property/domain/property_model.dart';

import '../../finance/view/financial_dashboard_page.dart';

class LinkedBankRepository {
  final DatabaseReference db = FirebaseDatabase.instance.ref();

  // ------------------------------------------------------------
  // SAVE LINKED BANK RESULT (institution + accounts)
  // ------------------------------------------------------------
  Future<void> saveLinkedBankResult({
    required String orgId,
    required String userId,
    required LinkedBankResult result,
  }) async {
    final instPath = "orgs/$orgId/BankLink/$userId/${result.institutionName}";
    final instRef = db.child(instPath);

    // Save institution-level metadata
    await instRef.update({
      "access_token": result.accessToken,
      "item_id": result.itemId,
      "institution_name": result.institutionName,
      "linked_at": DateTime.now().millisecondsSinceEpoch,
      "status": "connected",
    });

    // Save accounts under /accounts/{mask}
    final accountsRef = instRef.child("accounts");

    for (final acct in result.accounts) {
      // update, not set: set would wipe the account's stored transactions
      // and balances when the same account is linked again.
      await accountsRef.child(acct.accountId).update(acct.toMap());
    }

    // Keep the small account index (used by the dashboard) up to date.
    try {
      await db.child('orgs/$orgId/BankAccountIndex').update({
        for (final acct in result.accounts)
          acct.accountId: {
            'userId': userId,
            'institution': result.institutionName,
          },
      });
      _indexCache.remove(orgId);
    } catch (_) {}
  }

  // ------------------------------------------------------------
  // MONTHLY TRANSACTIONS
  //
  // Fast path for the Financial dashboard. It never downloads the whole
  // BankLink tree (which holds every day of history plus access tokens):
  //   1. a small account index (orgs/{org}/BankAccountIndex) says where each
  //      account lives; it is built once from BankLink and then reused;
  //   2. each account is asked only for the folders of the month and the
  //      next one (daily_transactions keys are yyyymmdd), all in parallel.
  //
  // daily_transactions/{yyyymmdd} is the day the data was DOWNLOADED, not the
  // transaction's date: a download on Nov 1 can hold Oct 30 transactions.
  // The folders are replayed oldest first like Plaid's sync: "removed"
  // deletes, a later copy replaces an earlier one, a pending copy never
  // replaces a posted one. The transaction's own date picks the month.
  // ------------------------------------------------------------
  static final Map<String, _AccountIndexCache> _indexCache = {};
  static final Set<String> _backfilled = {};

  Future<List<_AccountRef>> _accountRefs(String orgId) async {
    final cached = _indexCache[orgId];
    if (cached != null &&
        DateTime.now().difference(cached.at) < const Duration(minutes: 10)) {
      return cached.refs;
    }

    var refs = await _readAccountIndex(orgId);
    if (refs.isEmpty) refs = await rebuildAccountIndex(orgId);
    _indexCache[orgId] = _AccountIndexCache(DateTime.now(), refs);
    return refs;
  }

  Future<List<_AccountRef>> _readAccountIndex(String orgId) async {
    final snap = await db.child('orgs/$orgId/BankAccountIndex').get();
    if (!snap.exists) return [];
    final refs = <_AccountRef>[];
    for (final c in snap.children) {
      final v = c.value;
      if (v is! Map) continue;
      if (v['hidden'] == true) continue; // account switched off by the user
      final user = '${v['userId'] ?? ''}';
      final inst = '${v['institution'] ?? ''}';
      if (c.key == null || user.isEmpty || inst.isEmpty) continue;
      final nm = '${v['name'] ?? ''}'.trim();
      final mk = '${v['mask'] ?? ''}'.trim();
      refs.add(_AccountRef(user, inst, c.key!,
          [if (nm.isNotEmpty) nm, if (mk.isNotEmpty) '••$mk'].join(' ')));
    }
    return refs;
  }

  /// Reads BankLink once (the slow, whole-tree read the dashboard used to do
  /// on every open) and saves a small index of where each account is.
  Future<List<_AccountRef>> rebuildAccountIndex(String orgId) async {
    final snap = await db.child('orgs/$orgId/BankLink').get();
    final refs = <_AccountRef>[];
    final writes = <String, Object?>{};
    if (snap.exists) {
      for (final userNode in snap.children) {
        for (final instNode in userNode.children) {
          if (instNode.child('status').value == 'disconnected') continue;
          for (final acct in instNode.child('accounts').children) {
            if (userNode.key == null || instNode.key == null || acct.key == null) {
              continue;
            }
            final off = acct.child('hidden').value == true;
            final nm = '${acct.child('account_name').value ?? ''}'.trim();
            final mk = '${acct.child('account_mask').value ?? ''}'.trim();
            if (!off) {
              refs.add(_AccountRef(userNode.key!, instNode.key!, acct.key!,
                  [if (nm.isNotEmpty) nm, if (mk.isNotEmpty) '••$mk'].join(' ')));
            }
            // Per field (update), so balances already in the index survive.
            final p = '${acct.key}';
            writes['$p/userId'] = userNode.key;
            writes['$p/institution'] = instNode.key;
            writes['$p/name'] = acct.child('account_name').value;
            writes['$p/mask'] = acct.child('account_mask').value;
            writes['$p/type'] = acct.child('account_type').value;
            writes['$p/subtype'] = acct.child('account_subtype').value;
            writes['$p/hidden'] = off ? true : null;
            final bal = acct.child('balance').value;
            if (bal is Map) writes['$p/balance'] = bal;
          }
        }
      }
    }
    if (writes.isNotEmpty) {
      await db.child('orgs/$orgId/BankAccountIndex').update(writes);
    }
    _indexCache.remove(orgId);
    return refs;
  }

  /// Everything the Banking tab shows, from the small account index plus a
  /// few tiny reads per bank. It never downloads transaction history.
  Future<List<BankItem>> loadBankingOverview(String orgId) async {
    Future<Map<String, Map<String, dynamic>>> readIndex() async {
      final snap = await db.child('orgs/$orgId/BankAccountIndex').get();
      final out = <String, Map<String, dynamic>>{};
      if (!snap.exists) return out;
      for (final c in snap.children) {
        final v = c.value;
        if (c.key != null && v is Map) out[c.key!] = Map<String, dynamic>.from(v);
      }
      return out;
    }

    var index = await readIndex();
    // Old index entries only know where the account is; fill in the rest once.
    if ((index.isEmpty ||
            index.values.any((m) => '${m['name'] ?? ''}'.isEmpty)) &&
        _backfilled.add(orgId)) {
      await rebuildAccountIndex(orgId); // once per app session
      index = await readIndex();
    }

    // acct -> bank
    final byBank = <String, List<MapEntry<String, Map<String, dynamic>>>>{};
    for (final e in index.entries) {
      final user = '${e.value['userId'] ?? ''}';
      final inst = '${e.value['institution'] ?? ''}';
      if (user.isEmpty || inst.isEmpty) continue;
      byBank.putIfAbsent('$user\u0000$inst', () => []).add(e);
    }

    Future<BankItem> one(String key, List<MapEntry<String, Map<String, dynamic>>> accts) async {
      final parts = key.split('\u0000');
      final user = parts[0], inst = parts[1];
      final base = 'orgs/$orgId/BankLink/$user/$inst';
      Future<Object?> field(String f) async {
        try {
          return (await db.child('$base/$f').get()).value;
        } catch (_) {
          return null;
        }
      }

      final results = await Future.wait([
        field('status'),
        field('last_sync_at'),
        field('last_error'),
        field('institution_name'),
      ]);

      final views = [
        for (final a in accts)
          BankAccountView(
            accountId: a.key,
            name: '${a.value['name'] ?? ''}',
            mask: '${a.value['mask'] ?? ''}',
            type: '${a.value['type'] ?? ''}',
            subtype: '${a.value['subtype'] ?? ''}',
            balance: a.value['balance'] is Map &&
                    (a.value['balance'] as Map)['current'] is num
                ? ((a.value['balance'] as Map)['current'] as num).toDouble()
                : null,
            currency: a.value['balance'] is Map
                ? '${(a.value['balance'] as Map)['currency'] ?? 'USD'}'
                : 'USD',
            asOf: a.value['balance'] is Map
                ? DateTime.tryParse('${(a.value['balance'] as Map)['asOf'] ?? ''}')?.toLocal()
                : null,
            hidden: a.value['hidden'] == true,
            statement: CardStatement.fromMap(a.value['liabilities']),
          ),
      ]..sort((a, b) => a.name.compareTo(b.name));

      return BankItem(
        userId: user,
        institution: inst,
        displayName: '${results[3] ?? inst}',
        status: '${results[0] ?? 'connected'}',
        lastSyncAt: DateTime.tryParse('${results[1] ?? ''}')?.toLocal(),
        lastError: results[2] == null ? null : '${results[2]}',
        accounts: views,
      );
    }

    final items = await Future.wait([
      for (final e in byBank.entries) one(e.key, e.value),
    ]);
    items.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
    return items;
  }

  /// Switches one account of a bank off (or back on) for Finance.
  ///
  /// Off: the sync stops importing its transactions, it leaves the account
  /// index (so month loading never reads it) and the categorizer skips it.
  /// Nothing is deleted. The bank's other accounts are not touched.
  Future<void> setAccountHidden({
    required String orgId,
    required String userId,
    required String institutionName,
    required String acctId,
    required bool hidden,
  }) async {
    final flag = hidden ? true : null;
    final base = 'orgs/$orgId/BankLink/$userId/$institutionName/accounts/$acctId';
    await db.child(base).update({'hidden': flag});

    final index = <String, Object?>{
      'userId': userId,
      'institution': institutionName,
      'hidden': flag,
    };
    if (!hidden) {
      // Make sure the index entry is complete (small reads, not the history).
      Future<Object?> f(String k) async {
        try {
          return (await db.child('$base/$k').get()).value;
        } catch (_) {
          return null;
        }
      }

      final v = await Future.wait([
        f('account_name'), f('account_mask'), f('account_type'),
        f('account_subtype'), f('balance'),
      ]);
      index['name'] = v[0];
      index['mask'] = v[1];
      index['type'] = v[2];
      index['subtype'] = v[3];
      if (v[4] is Map) index['balance'] = v[4];
    }
    await db.child('orgs/$orgId/BankAccountIndex/$acctId').update(index);
    _indexCache.remove(orgId);
    invalidateBankCache(orgId);
  }

  Future<void> _dropFromIndex(
    String orgId, {
    String? accountId,
    String? institution,
  }) async {
    try {
      final updates = <String, Object?>{};
      if (accountId != null) updates[accountId] = null;
      if (institution != null) {
        for (final r in await _readAccountIndex(orgId)) {
          if (r.institution == institution) updates[r.accountId] = null;
        }
      }
      if (updates.isNotEmpty) {
        await db.child('orgs/$orgId/BankAccountIndex').update(updates);
      }
    } catch (_) {}
    _indexCache.remove(orgId);
  }

  Future<List<PlaidTransaction>> _monthFromAccount(
    String orgId,
    _AccountRef ref,
    DateTime month,
  ) async {
    final from = '${month.year}${month.month.toString().padLeft(2, '0')}';
    final next = DateTime(month.year, month.month + 1, 1);
    final to = '${next.year}${next.month.toString().padLeft(2, '0')}';

    final snap = await db
        .child('orgs/$orgId/BankLink/${ref.userId}/${ref.institution}'
            '/accounts/${ref.accountId}/daily_transactions')
        .orderByKey()
        .startAt(from)
        .endAt('$to\uf8ff')
        .get();
    if (!snap.exists || snap.value is! Map) return [];

    // Oldest first. New entries say when they were synced ("synced_at");
    // old ones only have the day of their folder.
    final entries = <({String order, String day, String key, Map<String, dynamic> data})>[];
    for (final day in snap.children) {
      final d = day.key ?? '';
      for (final entry in day.children) {
        final raw = entry.value;
        if (raw is! Map || entry.key == null) continue;
        final data = Map<String, dynamic>.from(raw);
        final syncedAt = '${data['synced_at'] ?? ''}';
        final order = syncedAt.isNotEmpty || d.length != 8
            ? syncedAt
            : '${d.substring(0, 4)}-${d.substring(4, 6)}-${d.substring(6)}T00:00:00';
        entries.add((order: order, day: d, key: entry.key!, data: data));
      }
    }
    entries.sort((a, b) {
      final c = a.order.compareTo(b.order);
      if (c != 0) return c;
      final d = a.day.compareTo(b.day);
      return d != 0 ? d : a.key.compareTo(b.key);
    });

    final current = <String, PlaidTransaction>{};
    {
      for (final e in entries) {
        final entryKey = e.key;
        final data = e.data;

        // The node key is the bank's transaction id. Use it when the record
        // has none, or the transaction can never be matched to its category.
        final id = (data['transaction_id'] ?? '').toString().isEmpty
            ? entryKey
            : data['transaction_id'].toString();
        data['transaction_id'] = id;

        if (data['type'] == 'removed') {
          current.remove(id);
          continue;
        }
        if (data['amount'] == null) continue;

        final tx = PlaidTransaction.fromMap(data);
        final old = current[id];
        if (old != null && tx.pending && !old.pending) continue;
        // The posted copy replaces the pending one it came from.
        final prev = '${data['pending_transaction_id'] ?? ''}';
        if (prev.isNotEmpty && !tx.pending) current.remove(prev);
        current[id] = BankTransaction.of(
          tx,
          accountId: ref.accountId,
          institution: ref.institution,
          accountLabel: ref.label,
        );
      }
    }
    return current.values
        .where((t) => t.date.year == month.year && t.date.month == month.month)
        .toList();
  }

  // The bank sync runs once a day and records `orgs/{org}/bankSync/
  // lastChangeAt` whenever it stored something new. A month read stays valid
  // until that value changes, so opening the Finance tab again costs one
  // tiny read. Without that value (sync not updated yet) it lasts 5 minutes.
  static final Map<String, _MonthCache> _monthCache = {};

  Future<String> _lastBankChange(String orgId) async {
    try {
      final s = await db.child('orgs/$orgId/bankSync/lastChangeAt').get();
      return s.exists ? '${s.value}' : '';
    } catch (_) {
      return '';
    }
  }

  /// Forget cached months (after linking / unlinking, or a manual refresh).
  void invalidateBankCache([String? orgId]) {
    if (orgId == null) {
      _monthCache.clear();
    } else {
      _monthCache.removeWhere((k, _) => k.startsWith('$orgId|'));
    }
  }

  /// Call at start-up and when the organization changes, so the Finance
  /// tab opens from memory. Never throws.
  Future<void> warm(String orgId) async {
    try {
      final now = DateTime.now();
      await getMonthlyTransactionsForOrg(
        orgId: orgId,
        month: DateTime(now.year, now.month, 1),
      );
    } catch (_) {}
  }

  Future<List<PlaidTransaction>> getMonthlyTransactionsForOrg({
    required String orgId,
    required DateTime month,
    bool force = false,
  }) async {
    final cacheKey = '$orgId|${month.year}${month.month.toString().padLeft(2, '0')}';
    final change = await _lastBankChange(orgId);
    final hit = _monthCache[cacheKey];
    if (!force && hit != null) {
      final age = DateTime.now().difference(hit.at);
      final fresh = change.isNotEmpty
          ? hit.change == change && age < const Duration(hours: 24)
          : age < const Duration(minutes: 5);
      if (fresh) return List.of(hit.items);
    }

    final items = await _loadMonthFromBank(orgId, month);
    _monthCache[cacheKey] = _MonthCache(change, DateTime.now(), items);
    return List.of(items);
  }

  Future<List<PlaidTransaction>> _loadMonthFromBank(
    String orgId,
    DateTime month,
  ) async {
    final refs = await _accountRefs(orgId);
    final perAccount = await Future.wait(
      refs.map((r) => _monthFromAccount(orgId, r, month)),
    );

    // Two accounts never share a transaction id, but keep one per id anyway,
    // preferring the posted copy.
    final byId = <String, PlaidTransaction>{};
    for (final t in perAccount.expand((x) => x)) {
      final existing = byId[t.transactionId];
      if (existing == null || (existing.pending && !t.pending)) {
        byId[t.transactionId] = t;
      }
    }
    final unique = byId.values.toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    return unique;
  }

  // ------------------------------------------------------------
  // REMOVE BANK TRANSACTIONS (one month)
  // ------------------------------------------------------------
  /// Permanently removes bank transactions of [month]: their stored copies
  /// (and the pending copy each one replaced), their waiting suggestions,
  /// and a `dismissed` mark on the account so a later sync or a cursor reset
  /// does not bring them back. Returns how many were removed.
  Future<int> removeBankTransactions({
    required String orgId,
    required DateTime month,
    required Set<String> transactionIds,
  }) async {
    if (transactionIds.isEmpty) return 0;
    final from = '${month.year}${month.month.toString().padLeft(2, '0')}';
    final next = DateTime(month.year, month.month + 1, 1);
    final to = '${next.year}${next.month.toString().padLeft(2, '0')}';

    final writes = <String, Object?>{};
    final removed = <String>{};

    for (final ref in await _accountRefs(orgId)) {
      final base = 'orgs/$orgId/BankLink/${ref.userId}/${ref.institution}'
          '/accounts/${ref.accountId}';
      // The same folders the month is read from (this month and the next).
      final snap = await db
          .child('$base/daily_transactions')
          .orderByKey()
          .startAt(from)
          .endAt('$to\uf8ff')
          .get();
      if (!snap.exists) continue;

      final entries = <({String day, String key, String pending})>[];
      for (final day in snap.children) {
        for (final e in day.children) {
          if (day.key == null || e.key == null) continue;
          final raw = e.value;
          entries.add((
            day: day.key!,
            key: e.key!,
            pending: raw is Map ? '${raw['pending_transaction_id'] ?? ''}' : '',
          ));
        }
      }

      // A posted copy replaced a pending one: remove that one too.
      final ids = {...transactionIds};
      for (final e in entries) {
        if (transactionIds.contains(e.key) && e.pending.isNotEmpty) {
          ids.add(e.pending);
        }
      }
      for (final e in entries) {
        if (!ids.contains(e.key)) continue;
        writes['$base/daily_transactions/${e.day}/${e.key}'] = null;
        writes['$base/dismissed/${e.key}'] = true;
        writes['orgs/$orgId/financial/suggestions/${e.key}'] = null;
        if (transactionIds.contains(e.key)) removed.add(e.key);
      }
    }

    final paths = writes.keys.toList();
    for (var i = 0; i < paths.length; i += 300) {
      await db.update({
        for (final p in paths.skip(i).take(300)) p: writes[p],
      });
    }

    // Tell every device (and the cache) that the data changed.
    invalidateBankCache(orgId);
    try {
      await db
          .child('orgs/$orgId/bankSync/lastChangeAt')
          .set(DateTime.now().toUtc().toIso8601String());
    } catch (_) {}
    return removed.length;
  }

  // ------------------------------------------------------------
  // SAVE DAILY BALANCE FOR AN ACCOUNT
  // ------------------------------------------------------------
  Future<void> saveDailyBalance({
    required String orgId,
    required String institutionName,
    required String userId,
    required String acctId,
    required double balance,
  }) async {
    final today = DateTime.now();
    final dateKey =
        "${today.year}${today.month.toString().padLeft(2, '0')}${today.day.toString().padLeft(2, '0')}";

    await db.child(
      "orgs/$orgId/BankLink/$userId/$institutionName/accounts/$acctId/daily_balance/$dateKey",
    ).set(balance);
  }

  // ------------------------------------------------------------
  // FIND USER WHO OWNS THIS ACCOUNT (BY MASK)
  // ------------------------------------------------------------
  Future<String?> findUserIdForAccount({
    required String orgId,
    required String institutionName,
    required String acctId,
  }) async {
    // Fast path: the small account index says who owns the account.
    try {
      final hit = await db.child('orgs/$orgId/BankAccountIndex/$acctId').get();
      if (hit.exists && hit.value is Map) {
        final m = hit.value as Map;
        if ('${m['institution']}' == institutionName && m['userId'] != null) {
          return '${m['userId']}';
        }
      }
    } catch (_) {}

    // Fallback: scan BankLink (downloads everything; only for old data).
    final snap = await db.child("orgs/$orgId/BankLink").get();
    if (!snap.exists) return null;

    for (final userNode in snap.children) {
      final userId = userNode.key!;
      final instNode = userNode.child(institutionName);

      if (!instNode.exists) continue;

      final accountsNode = instNode.child("accounts");
      if (!accountsNode.exists) continue;

      for (final acctNode in accountsNode.children) {
        if (acctNode.key == acctId) {
          return userId; // FOUND THE OWNER
        }
      }
    }

    return null;
  }

  // ------------------------------------------------------------
  // DELETE A SINGLE ACCOUNT (but keep balances + transactions)
  // ------------------------------------------------------------
  Future<void> deleteAccount({
    required String orgId,
    required String userId,
    required String institutionName,
    required String acctId,
  }) async {
    await db.child(
      "orgs/$orgId/BankLink/$userId/$institutionName/accounts/$acctId",
    ).remove();
    await _dropFromIndex(orgId, accountId: acctId);
  }

  Future<void> disconnectBank({
    required String orgId,
    required String userId,
    required String institutionName,
  }) async {
    await _dropFromIndex(orgId, institution: institutionName);
    await db.child("orgs/$orgId/BankLink/$userId/$institutionName").update({
      "access_token": null,
      "cursor" : null,
      "item_id": null,
      "status": "disconnected",
      "disconnectedAt": DateTime.now().toIso8601String(),
    });
  }

  // ------------------------------------------------------------
  // CHECK IF USER HAS LINKED A SPECIFIC BANK
  // ------------------------------------------------------------
  Future<bool> isBankLinked({
    required String orgId,
    required String userId,
    required String institutionName,
  }) async {
    final snap = await db
        .child("orgs/$orgId/BankLink/$userId/$institutionName")
        .get();

    return snap.exists;
  }

  // ------------------------------------------------------------
  // GET DAILY BALANCE FOR AN ACCOUNT
  // ------------------------------------------------------------
  Future<double?> getDailyBalance({
    required String orgId,
    required String userId,
    required String institutionName,
    required String mask,
    required acct_id,
    required String dateKey, // YYYYMMDD
  }) async {
    final snap = await db.child(
      "orgs/$orgId/BankLink/$userId/$institutionName/accounts/$acct_id/daily_balance/$dateKey",
    ).get();

    if (!snap.exists) return null;

    if (snap.value is num) {
      return (snap.value as num).toDouble();
    }

    if (snap.value is Map) {
      final map = Map<String, dynamic>.from(snap.value as Map);
      if (map["current"] is num) {
        return (map["current"] as num).toDouble();
      }
    }

    return null;
  }

  // ------------------------------------------------------------
  // GET ALL INSTITUTIONS LINKED BY USER
  // ------------------------------------------------------------
  Future<List<String>> getLinkedInstitutions({
    required String orgId,
    required String userId,
  }) async {
    final snap = await db.child("orgs/$orgId/BankLink/$userId").get();
    if (!snap.exists) return [];

    return snap.children.map((c) => c.key ?? "").toList();
  }

  // ------------------------------------------------------------
  // GET ALL ACCOUNTS FOR AN INSTITUTION
  // ------------------------------------------------------------
  Future<List<BankAccount>> getAccounts({
    required String orgId,
    required String userId,
    required String institutionName,
  }) async {
    final snap = await db
        .child("orgs/$orgId/BankLink/$userId/$institutionName/accounts")
        .get();

    if (!snap.exists) return [];

    return snap.children.map((c) {
      final data = Map<String, dynamic>.from(c.value as Map);

      return BankAccount.fromJson({
        "account_id": data["account_id"] ?? "",   // ⭐ NEW
        "account_name": data["account_name"],
        "account_mask": data["account_mask"],
        "account_type": data["account_type"],
        "account_subtype": data["account_subtype"],
      });
    }).toList();
  }

  // ------------------------------------------------------------
  // GET SINGLE ACCOUNT BY MASK
  // ------------------------------------------------------------
  Future<BankAccount?> getAccount({
    required String orgId,
    required String userId,
    required String institutionName,
    required String mask,
  }) async {
    final snap = await db.child(
      "orgs/$orgId/BankLink/$userId/$institutionName/accounts/$mask",
    ).get();

    if (!snap.exists) return null;

    final data = Map<String, dynamic>.from(snap.value as Map);

    return BankAccount.fromJson({
      "account_id": data["account_id"] ?? "",     // ⭐ NEW
      "account_name": data["account_name"],
      "account_mask": data["account_mask"],
      "account_type": data["account_type"],
      "account_subtype": data["account_subtype"],
    });
  }

  // ------------------------------------------------------------
  // DELETE LINKED BANK (FULL DELETE)
  // ------------------------------------------------------------
  Future<void> deleteLinkedBank({
    required String orgId,
    required String userId,
    required String institutionName,
  }) async {
    await db.child("orgs/$orgId/BankLink/$userId/$institutionName").remove();
  }

  // ------------------------------------------------------------
  // GET ALL BANKS FOR ORG (MERGED ACROSS USERS)
  // ------------------------------------------------------------
  Future<Map<String, List<BankAccount>>> getAllOrgBanks(String orgId) async {
    final snap = await db.child("orgs/$orgId/BankLink").get();
    if (!snap.exists) return {};

    final result = <String, List<BankAccount>>{};

    for (final userNode in snap.children) {
      final userId = userNode.key ?? "";

      for (final instNode in userNode.children) {
        final institutionName = instNode.key ?? "";

        final status = instNode.child("status").value;
        if (status == "disconnected") continue;

        final accountsSnap = instNode.child("accounts");

        final accounts = accountsSnap.children.map((c) {
          final data = Map<String, dynamic>.from(c.value as Map);

          return BankAccount.fromJson({
            "account_id": data["account_id"] ?? "",   // ⭐ NEW
            "account_name": data["account_name"],
            "account_mask": data["account_mask"],
            "account_type": data["account_type"],
            "account_subtype": data["account_subtype"],
          });
        }).toList();

        if (result.containsKey(institutionName)) {
          result[institutionName]!.addAll(accounts);
        } else {
          result[institutionName] = accounts;
        }
      }
    }

    return result;
  }

  Future<List<PlaidTransaction>> getDailyTransactions({
    required String orgId,
    required String userId,
    required String institutionName,
    required String accountId,
    required String dayKey, // yyyymmdd
  }) async {
    final path =
        "orgs/$orgId/BankLink/$userId/$institutionName/accounts/$accountId/daily_transactions/$dayKey";

    final snapshot = await db.child(path).get();

    if (!snapshot.exists) return [];

    final map = Map<String, dynamic>.from(snapshot.value as Map);

    final List<PlaidTransaction> txList = [];

    map.forEach((txId, txData) {
      final txMap = Map<String, dynamic>.from(txData);
      txList.add(PlaidTransaction.fromMap(txMap));
    });

    return txList;
  }
  Future<FinancialDashboardSummary> buildFinancialDashboardSummary({
    required String orgId,
    required DateTime month,
  }) async {
    final transactions = await getMonthlyTransactionsForOrg(
      orgId: orgId,
      month: month,
    );


    double incomeCategorized = 0;
    double incomeUncategorized = 0;
    int incomeUncategorizedCount = 0;

    double expenseCategorized = 0;
    double expenseUncategorized = 0;
    int expenseUncategorizedCount = 0;

    double debtCategorized = 0;
    double debtUncategorized = 0;
    int debtUncategorizedCount = 0;

    final uncategorizedTransactions = <PlaidTransaction>[];


    for (final tx in transactions) {
      print(
          '${tx.name} '
              'amount=${tx.amount} '
              'date=${tx.date} '
              'category=${tx.category}'
      );
      final amount = tx.amount.abs();

      final hasCategory =
          tx.category.isNotEmpty &&
              tx.category.any((c) => c.trim().isNotEmpty);

      final isDebt = _isDebtTransaction(tx);

      if (isDebt) {
        if (hasCategory) {
          debtCategorized += amount;
        } else {
          debtUncategorized += amount;
          debtUncategorizedCount++;
          uncategorizedTransactions.add(tx);
        }
        continue;
      }

      final isIncome = tx.amount < 0;

      if (isIncome) {
        if (hasCategory) {
          incomeCategorized += amount;
        } else {
          incomeUncategorized += amount;
          incomeUncategorizedCount++;
          uncategorizedTransactions.add(tx);
        }
      } else {
        if (hasCategory) {
          expenseCategorized += amount;
        } else {
          expenseUncategorized += amount;
          expenseUncategorizedCount++;
          uncategorizedTransactions.add(tx);
        }
      }
    }

    return FinancialDashboardSummary(
      incomeCategorized: incomeCategorized,
      incomeUncategorized: incomeUncategorized,
      incomeUncategorizedCount: incomeUncategorizedCount,

      expenseCategorized: expenseCategorized,
      expenseUncategorized: expenseUncategorized,
      expenseUncategorizedCount: expenseUncategorizedCount,

      debtCategorized: debtCategorized,
      debtUncategorized: debtUncategorized,
      debtUncategorizedCount: debtUncategorizedCount,

      uncategorizedTransactions: uncategorizedTransactions,
    );
  }
  bool _isDebtTransaction(PlaidTransaction tx) {
    final categoryText =
    tx.category.join(' ').toLowerCase();

    return categoryText.contains('loan') ||
        categoryText.contains('mortgage') ||
        categoryText.contains('debt') ||
        categoryText.contains('credit');
  }
}

class _AccountRef {
  final String userId;
  final String institution;
  final String accountId;
  final String label; // "Checking ••0001"
  const _AccountRef(this.userId, this.institution, this.accountId,
      [this.label = '']);
}

class _AccountIndexCache {
  final DateTime at;
  final List<_AccountRef> refs;
  const _AccountIndexCache(this.at, this.refs);
}

class _MonthCache {
  final String change;
  final DateTime at;
  final List<PlaidTransaction> items;
  const _MonthCache(this.change, this.at, this.items);
}

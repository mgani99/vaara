import 'dart:async';

import 'package:firebase_database/firebase_database.dart';
import 'package:my_app/issues/domain/issue_model.dart';

/// Realtime Database access for `orgs/{orgId}/Issues`.
class IssueRepository {
  final FirebaseDatabase _db;
  IssueRepository({FirebaseDatabase? db}) : _db = db ?? FirebaseDatabase.instance;

  DatabaseReference _ref(String orgId) => _db.ref('orgs/$orgId/Issues');

  /// A fresh key, so photos can be uploaded under the final id before the
  /// issue itself is saved.
  String newId(String orgId) => _ref(orgId).push().key!;

  /// Live list of the org's issues (deleted ones are dropped), newest first.
  Stream<List<IssueModel>> watch(String orgId) {
    return _ref(orgId).onValue.map((event) {
      final list = <IssueModel>[];
      for (final child in event.snapshot.children) {
        final v = child.value;
        if (v is! Map) continue;
        final issue = IssueModel.fromMap(child.key!, v);
        if (!issue.isDeleted) list.add(issue);
      }
      list.sort((a, b) => b.createdAtEpoch.compareTo(a.createdAtEpoch));
      return list;
    });
  }

  /// What a contractor may see: their own jobs and open jobs nobody has taken
  /// (contractorId is ''). Two indexed queries, so the app never downloads the
  /// other contractors' jobs and invoices. Needs `.indexOn: contractorId` on
  /// `orgs/{org}/Issues` (see database.rules.FULL.json).
  Stream<List<IssueModel>> watchForContractor(String orgId, String contractorId) {
    late final StreamController<List<IssueModel>> out;
    final mine = <String, IssueModel>{};
    final open = <String, IssueModel>{};
    final subs = <StreamSubscription<DatabaseEvent>>[];

    void emit() {
      final byId = <String, IssueModel>{...open, ...mine};
      final list = byId.values.where((i) => !i.isDeleted).toList()
        ..sort((a, b) => b.createdAtEpoch.compareTo(a.createdAtEpoch));
      if (!out.isClosed) out.add(list);
    }

    void listen(String value, Map<String, IssueModel> into) {
      subs.add(_ref(orgId)
          .orderByChild('contractorId')
          .equalTo(value)
          .onValue
          .listen((event) {
        into.clear();
        for (final child in event.snapshot.children) {
          final v = child.value;
          if (v is Map) into[child.key!] = IssueModel.fromMap(child.key!, v);
        }
        emit();
      }, onError: (Object e, StackTrace st) {
        if (!out.isClosed) out.addError(e, st);
      }));
    }

    out = StreamController<List<IssueModel>>(
      onListen: () {
        listen(contractorId, mine);
        listen('', open);
      },
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
        await out.close();
      },
    );
    return out.stream;
  }

  Future<void> create(IssueModel issue, {String? firstEvent, String byName = ''}) async {
    final ref = _ref(issue.orgId).child(issue.issueId);
    await ref.set(issue.toMap());
    if (firstEvent != null) {
      await addEvent(issue.orgId, issue.issueId, byName, firstEvent);
    }
  }

  /// Merges [updates] into the issue and stamps `updatedAtEpoch`.
  Future<void> update(
    String orgId,
    String issueId,
    Map<String, Object?> updates, {
    String? event,
    String byName = '',
  }) async {
    final data = <String, Object?>{
      ...updates,
      'updatedAtEpoch': DateTime.now().millisecondsSinceEpoch,
    };
    await _ref(orgId).child(issueId).update(data);
    if (event != null && event.isNotEmpty) {
      await addEvent(orgId, issueId, byName, event);
    }
  }

  Future<void> addEvent(String orgId, String issueId, String byName, String text) {
    final ev = IssueEvent(
      atEpoch: DateTime.now().millisecondsSinceEpoch,
      byName: byName,
      text: text,
    );
    return _ref(orgId).child(issueId).child('events').push().set(ev.toMap());
  }

  /// Soft delete: the row stays in the database but disappears from the app.
  Future<void> softDelete(String orgId, String issueId) {
    return update(orgId, issueId, {
      'isDeleted': true,
      'deletedAtEpoch': DateTime.now().millisecondsSinceEpoch,
    });
  }
}

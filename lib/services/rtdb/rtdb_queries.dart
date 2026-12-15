import '../../core/utils/firebase_data.dart';
import 'rtdb_service.dart';

/// Records of one user (`userId`). With [limitToLast], only the newest ones:
/// ties on the user are ordered by push key, which follows creation time.
Future<Map<String, Map<String, dynamic>>> queryUserChildren(
  RtdbService rtdb,
  String path, {
  required String userId,
  String userField = 'userId',
  int? limitToLast,
}) {
  return rtdb.queryChildren(
    path,
    orderBy: userField,
    equalTo: userId,
    limitToLast: limitToLast,
  );
}

/// Records whose numeric `createdAt` is at or after [since]. Text dates from
/// older imports sort after numbers, so those are always included.
Future<Map<String, Map<String, dynamic>>> queryCreatedSince(
  RtdbService rtdb,
  String path,
  DateTime since,
) {
  return rtdb.queryChildren(
    path,
    orderBy: 'createdAt',
    startAt: writeFirebaseDate(since),
  );
}

Future<Map<String, Map<String, dynamic>>> queryPending(
  RtdbService rtdb,
  String path,
) {
  return rtdb.queryChildren(path, orderBy: 'status', equalTo: 'pending');
}

/// Records of one company, found by `companyDocumentId` plus older records
/// without one (matched on `companyId` locally). Records filed under another
/// company's document id are excluded even when their `companyId` matches.
Future<Map<String, Map<String, dynamic>>> queryCompanyChildren(
  RtdbService rtdb,
  String path, {
  required String companyId,
  String? companyDocumentId,
}) async {
  final biz = companyId.trim();
  final doc = companyDocumentId?.trim() ?? '';
  final results = await Future.wait([
    for (final id in {if (doc.isNotEmpty) doc, if (biz.isNotEmpty) biz})
      rtdb.queryChildren(path, orderBy: 'companyDocumentId', equalTo: id),
    rtdb.queryChildren(path, orderBy: 'companyDocumentId', endAt: ''),
  ]);
  final out = <String, Map<String, dynamic>>{};
  for (final result in results) {
    for (final entry in result.entries) {
      final data = entry.value;
      if (matchesCompanyRef(
        storedCompanyId: data['companyId']?.toString(),
        storedDocumentId: data['companyDocumentId']?.toString(),
        companyId: biz,
        companyDocumentId: doc,
      )) {
        out[entry.key] = data;
      }
    }
  }
  return out;
}

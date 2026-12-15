import 'package:flutter/foundation.dart';

import '../core/utils/firebase_data.dart';
import '../models/company_model.dart';
import '../models/time_entry.dart';
import '../models/user_model.dart';
import 'rtdb/rtdb_paths.dart';
import 'rtdb/rtdb_queries.dart';
import 'rtdb/rtdb_service.dart';

/// Whether `timeEntries` can be queried by date range on the server.
enum PeriodIndexState {
  ready,

  /// Some entries lack [TimeEntryRepository.userDayField]; an admin's app
  /// fills them in (see [TimeEntryRepository.backfillPeriodFields]).
  needsBackfill,

  /// The index rule is missing or the check failed.
  unavailable,
}

class TimeEntryRepository {
  TimeEntryRepository({RtdbService? rtdb}) : _rtdb = rtdb ?? RtdbService();

  final RtdbService _rtdb;

  static const String collectionName = RtdbPaths.timeEntries;

  /// `{userId}|{workDate}` and `{companyDocumentId}|{workDate}`: indexed so
  /// one user's or company's days can be fetched without their full history.
  static const userDayField = 'userDay';
  static const companyDayField = 'companyDay';

  static String dayKey(String owner, String workDate) => '$owner|$workDate';

  static Map<String, String> periodFields({
    required String userId,
    required String companyDocumentId,
    required String workDate,
  }) => {
    userDayField: dayKey(userId, workDate),
    companyDayField: dayKey(companyDocumentId, workDate),
  };

  static Future<PeriodIndexState>? _periodIndex;

  static void resetPeriodIndexState() => _periodIndex = null;

  String _entryPath(String entryId) => '${RtdbPaths.timeEntries}/$entryId';

  Future<List<TimeEntry>> _loadForUser(String userId) async {
    return _parse(
      await queryUserChildren(_rtdb, RtdbPaths.timeEntries, userId: userId),
    );
  }

  /// Checked once per session: entries without [userDayField] sort first, so
  /// the first entry by that field tells whether any still lack it.
  Future<PeriodIndexState> periodIndexState() =>
      _periodIndex ??= _probePeriodIndex();

  Future<PeriodIndexState> _probePeriodIndex() async {
    try {
      final first = await _rtdb.queryChildren(
        RtdbPaths.timeEntries,
        orderBy: userDayField,
        limitToFirst: 1,
        requireIndex: true,
      );
      if (first.isEmpty) return PeriodIndexState.ready;
      final value = first.values.first[userDayField];
      return value is String && value.isNotEmpty
          ? PeriodIndexState.ready
          : PeriodIndexState.needsBackfill;
    } catch (_) {
      _periodIndex = null;
      return PeriodIndexState.unavailable;
    }
  }

  Future<bool> _periodIndexReady() async =>
      await periodIndexState() == PeriodIndexState.ready;

  /// Adds the period fields to entries saved before they existed or by older
  /// app versions. Needs admin write access; returns how many were updated.
  Future<int> backfillPeriodFields() async {
    final legacy = await _rtdb.queryChildren(
      RtdbPaths.timeEntries,
      orderBy: userDayField,
      endAt: '',
      requireIndex: true,
    );
    final updates = <String, Object?>{};
    for (final child in legacy.entries) {
      final entry = TimeEntry.fromFirestore(id: child.key, data: child.value);
      final fields = periodFields(
        userId: entry.userId,
        companyDocumentId: entry.companyDocumentId.isNotEmpty
            ? entry.companyDocumentId
            : entry.companyId,
        workDate: entry.workDate.isNotEmpty
            ? entry.workDate
            : formatWorkDate(entry.timeIn),
      );
      for (final field in fields.entries) {
        updates['${_entryPath(child.key)}/${field.key}'] = field.value;
      }
    }
    final paths = updates.keys.toList();
    for (var i = 0; i < paths.length; i += 1000) {
      await _rtdb.updatePaths({
        for (final path in paths.skip(i).take(1000)) path: updates[path],
      });
    }
    _periodIndex = Future.value(PeriodIndexState.ready);
    return legacy.length;
  }

  static Future<void>? _repair;

  /// Called from admin sessions, which may write any entry: fills in the
  /// period fields older entries lack. Runs at most once per app session.
  static Future<void> repairPeriodFieldsOnce() => _repair ??= () async {
    final repository = TimeEntryRepository();
    try {
      if (await repository.periodIndexState() ==
          PeriodIndexState.needsBackfill) {
        final count = await repository.backfillPeriodFields();
        debugPrint('Added period fields to $count time entries.');
      }
    } catch (error) {
      debugPrint('Time entry period fields not updated: $error');
    }
  }();

  static bool _inRange(String workDate, String start, String end) =>
      workDate.compareTo(start) >= 0 && workDate.compareTo(end) <= 0;

  /// Entries from [start] to [end] saved without the period fields (by app
  /// versions older than them) and not yet filled in by an admin session.
  /// Normally none, so this costs almost nothing.
  Future<List<TimeEntry>> _withoutPeriodFields(String start, String end) async {
    final children = await _rtdb.queryChildren(
      RtdbPaths.timeEntries,
      orderBy: userDayField,
      endAt: '',
    );
    return _parse(
      children,
    ).where((entry) => _inRange(entry.workDate, start, end)).toList();
  }

  static List<TimeEntry> _distinct(Iterable<TimeEntry> entries) => {
    for (final entry in entries) entry.id: entry,
  }.values.toList();

  /// All of [userId]'s entries, in any company, from [start] to [end]
  /// (`yyyy-MM-dd`, inclusive).
  Future<List<TimeEntry>> _userEntriesBetween(
    String userId,
    String start,
    String end,
  ) async {
    if (userId.isEmpty) return [];
    if (!await _periodIndexReady()) {
      return (await _loadForUser(userId))
          .where((entry) => _inRange(entry.workDate, start, end))
          .toList();
    }
    final results = await Future.wait([
      _rtdb
          .queryChildren(
            RtdbPaths.timeEntries,
            orderBy: userDayField,
            startAt: dayKey(userId, start),
            endAt: dayKey(userId, end),
          )
          .then(_parse),
      _withoutPeriodFields(start, end),
    ]);
    return _distinct([
      ...results[0],
      ...results[1].where((entry) => entry.userId == userId),
    ]);
  }

  bool Function(TimeEntry) _inCompany(
    String companyId,
    String? companyDocumentId,
  ) => (entry) => matchesCompanyRef(
    storedCompanyId: entry.companyId,
    storedDocumentId: entry.companyDocumentId,
    companyId: companyId,
    companyDocumentId: companyDocumentId,
  );

  static void _sortNewestFirst(List<TimeEntry> entries) => entries.sort((a, b) {
    final aDate = a.timeOut ?? a.timeIn;
    final bDate = b.timeOut ?? b.timeIn;
    return bDate.compareTo(aDate);
  });

  List<TimeEntry> _parse(Map<String, Map<String, dynamic>> children) {
    return children.entries
        .map(
          (entry) => TimeEntry.fromFirestore(id: entry.key, data: entry.value),
        )
        .toList();
  }

  Future<TimeEntry?> getById(String entryId) async {
    if (entryId.isEmpty) return null;
    final data = await _rtdb.getMap(_entryPath(entryId));
    if (data == null) return null;
    return TimeEntry.fromFirestore(id: entryId, data: data);
  }

  Future<TimeEntry?> findPriorEntry({
    required String userId,
    required String companyId,
    String? companyDocumentId,
    required String workDate,
    String? entryId,
  }) async {
    if (entryId != null && entryId.trim().isNotEmpty) {
      final byId = await getById(entryId.trim());
      if (byId != null) return byId;
    }

    final byCompanyId = await getEntryForWorkDate(
      userId: userId,
      companyId: companyId,
      workDate: workDate,
    );
    if (byCompanyId != null) return byCompanyId;

    final docId = companyDocumentId?.trim() ?? '';
    final mine = await _userEntriesBetween(userId, workDate, workDate);
    if (docId.isNotEmpty && docId != companyId) {
      for (final entry in mine) {
        if (entry.companyDocumentId == docId && entry.workDate == workDate) {
          return entry;
        }
      }
    }

    final loose = mine
        .where((entry) => entry.workDate == workDate)
        .take(5)
        .toList();
    if (loose.isEmpty) return null;

    for (final entry in loose) {
      if (matchesCompanyRef(
        storedCompanyId: entry.companyId,
        storedDocumentId: entry.companyDocumentId,
        companyId: companyId,
        companyDocumentId: docId.isEmpty ? null : docId,
      )) {
        return entry;
      }
    }
    // Never fall back across companies for multi-company users.
    return null;
  }

  Future<TimeEntry?> getOpenEntry({
    required String userId,
    required String companyId,
    String? companyDocumentId,
  }) async {
    final today = await listForWorkDate(
      userId: userId,
      companyId: companyId,
      workDate: formatWorkDate(DateTime.now()),
      companyDocumentId: companyDocumentId,
    );
    for (final entry in today) {
      if (entry.status == TimeEntryStatus.open) return entry;
    }
    return null;
  }

  Future<TimeEntry?> getEntryForWorkDate({
    required String userId,
    required String companyId,
    required String workDate,
    String? companyDocumentId,
  }) async {
    final entries = await listForWorkDate(
      userId: userId,
      companyId: companyId,
      workDate: workDate,
      companyDocumentId: companyDocumentId,
    );
    if (entries.isEmpty) return null;
    return entries.first;
  }

  Future<TimeEntry> clockIn({
    required UserModel user,
    required CompanyModel company,
  }) async {
    final now = DateTime.now();
    final workDate = formatWorkDate(now);
    final today = await listForWorkDate(
      userId: user.id,
      companyId: company.id,
      workDate: workDate,
      companyDocumentId: company.firestoreId,
    );
    if (today.any((entry) => entry.status == TimeEntryStatus.open)) {
      throw StateError('You are already clocked in for this company.');
    }
    if (today.isNotEmpty) {
      throw StateError(
        'You already recorded time in / time out for today. '
        'Only one session is allowed per day.',
      );
    }

    final id = _rtdb.newKey(RtdbPaths.timeEntries);
    final data = <String, dynamic>{
      'userId': user.id,
      'userEmail': user.email,
      'username': user.username,
      'companyId': company.id,
      'companyDocumentId': company.firestoreId,
      'companyName': company.name,
      'status': TimeEntryStatus.open.storageValue,
      'timeIn': writeFirebaseDate(now),
      'timeOut': null,
      'durationSeconds': null,
      'workDate': workDate,
      ...periodFields(
        userId: user.id,
        companyDocumentId: company.firestoreId,
        workDate: workDate,
      ),
      'createdAt': serverTimestamp(),
      'updatedAt': serverTimestamp(),
    };

    await _rtdb.set(_entryPath(id), data);
    return TimeEntry.fromFirestore(id: id, data: data);
  }

  Future<TimeEntry> clockOut({required String entryId}) async {
    final path = _entryPath(entryId);
    final data = await _rtdb.getMap(path);
    if (data == null) {
      throw StateError('Time entry not found.');
    }

    final entry = TimeEntry.fromFirestore(id: entryId, data: data);
    if (!entry.isOpen) {
      throw StateError('This time entry is already closed.');
    }

    final now = DateTime.now();
    final durationSeconds = now.difference(entry.timeIn).inSeconds;
    if (entry.workDate != formatWorkDate(now)) {
      throw StateError('Use a time-out correction request for a previous day.');
    }
    if (!now.isAfter(entry.timeIn)) {
      throw StateError('Time out must be after time in.');
    }

    final update = <String, dynamic>{
      'status': TimeEntryStatus.closed.storageValue,
      'timeOut': writeFirebaseDate(now),
      'durationSeconds': durationSeconds,
      'updatedAt': serverTimestamp(),
    };
    await _rtdb.merge(path, update);

    return TimeEntry.fromFirestore(id: entryId, data: {...data, ...update});
  }

  Future<List<TimeEntry>> listForWorkDate({
    required String userId,
    required String companyId,
    required String workDate,
    String? companyDocumentId,
  }) async {
    final entries = (await _userEntriesBetween(userId, workDate, workDate))
        .where(_inCompany(companyId, companyDocumentId))
        .toList();
    entries.sort((a, b) => b.timeIn.compareTo(a.timeIn));
    return entries;
  }

  /// The user's latest [limit] entries at this company, whatever their date.
  Future<List<TimeEntry>> listRecent({
    required String userId,
    required String companyId,
    String? companyDocumentId,
    int limit = 12,
  }) async {
    if (userId.isEmpty) return [];
    final List<TimeEntry> mine;
    if (await _periodIndexReady()) {
      final results = await Future.wait([
        _rtdb
            .queryChildren(
              RtdbPaths.timeEntries,
              orderBy: userDayField,
              startAt: dayKey(userId, ''),
              endAt: dayKey(userId, '\uf8ff'),
              limitToLast: limit * 2,
            )
            .then(_parse),
        _withoutPeriodFields('', '\uf8ff'),
      ]);
      mine = _distinct([
        ...results[0],
        ...results[1].where((entry) => entry.userId == userId),
      ]);
    } else {
      mine = await _loadForUser(userId);
    }
    final entries = mine
        .where(_inCompany(companyId, companyDocumentId))
        .toList();
    _sortNewestFirst(entries);
    return entries.take(limit).toList();
  }

  /// The user's entries at this company from [start] to [end], newest first.
  Future<List<TimeEntry>> listForUserPeriod({
    required String userId,
    required String companyId,
    String? companyDocumentId,
    required DateTime start,
    required DateTime end,
  }) async {
    final entries =
        (await _userEntriesBetween(
              userId,
              formatWorkDate(start),
              formatWorkDate(end),
            ))
            .where(_inCompany(companyId, companyDocumentId))
            .toList();
    _sortNewestFirst(entries);
    return entries;
  }

  /// Every employee's entries at this company from [start] to [end].
  Future<List<TimeEntry>> listForCompanyPeriod(
    String companyId, {
    String? companyDocumentId,
    required DateTime start,
    required DateTime end,
  }) async {
    final from = formatWorkDate(start);
    final to = formatWorkDate(end);
    final List<TimeEntry> entries;
    if (await _periodIndexReady()) {
      final doc = companyDocumentId?.trim() ?? '';
      final ids = {
        if (doc.isNotEmpty) doc,
        if (companyId.isNotEmpty) companyId,
      };
      final results = await Future.wait([
        for (final id in ids)
          _rtdb
              .queryChildren(
                RtdbPaths.timeEntries,
                orderBy: companyDayField,
                startAt: dayKey(id, from),
                endAt: dayKey(id, to),
              )
              .then(_parse),
        _withoutPeriodFields(from, to),
      ]);
      entries = _distinct([
        for (final result in results) ...result,
      ]).where(_inCompany(companyId, companyDocumentId)).toList();
    } else {
      entries = _parse(
        await queryCompanyChildren(
          _rtdb,
          RtdbPaths.timeEntries,
          companyId: companyId,
          companyDocumentId: companyDocumentId,
        ),
      ).where((entry) => _inRange(entry.workDate, from, to)).toList();
    }
    entries.sort((a, b) {
      final byDate = b.workDate.compareTo(a.workDate);
      if (byDate != 0) return byDate;
      return b.timeIn.compareTo(a.timeIn);
    });
    return entries;
  }

  Future<TimeEntry> applyApprovedClockIn({
    required String userId,
    required String userEmail,
    required String username,
    required String companyId,
    required String companyDocumentId,
    required String companyName,
    required String workDate,
    required DateTime timeIn,
  }) async {
    final today = await getEntryForWorkDate(
      userId: userId,
      companyId: companyId,
      workDate: workDate,
      companyDocumentId: companyDocumentId,
    );
    if (today != null) {
      throw StateError('Employee already has a time card for $workDate.');
    }

    final id = _rtdb.newKey(RtdbPaths.timeEntries);
    final data = <String, dynamic>{
      'userId': userId,
      'userEmail': userEmail,
      'username': username,
      'companyId': companyId,
      'companyDocumentId': companyDocumentId,
      'companyName': companyName,
      'status': TimeEntryStatus.open.storageValue,
      'timeIn': writeFirebaseDate(timeIn),
      'timeOut': null,
      'durationSeconds': null,
      'workDate': workDate,
      ...periodFields(
        userId: userId,
        companyDocumentId: companyDocumentId,
        workDate: workDate,
      ),
      'createdAt': serverTimestamp(),
      'updatedAt': serverTimestamp(),
    };
    await _rtdb.set(_entryPath(id), data);
    return TimeEntry.fromFirestore(id: id, data: data);
  }

  Future<TimeEntry> applyApprovedClockOut({
    required String entryId,
    required DateTime timeOut,
  }) async {
    final path = _entryPath(entryId);
    final data = await _rtdb.getMap(path);
    if (data == null) {
      throw StateError('Open time entry not found for clock-out.');
    }
    final entry = TimeEntry.fromFirestore(id: entryId, data: data);
    if (!entry.isOpen) {
      throw StateError('Time entry is already closed.');
    }
    if (!timeOut.isAfter(entry.timeIn)) {
      throw StateError('Time out must be after time in.');
    }

    final durationSeconds = timeOut.difference(entry.timeIn).inSeconds;
    final update = <String, dynamic>{
      'status': TimeEntryStatus.closed.storageValue,
      'timeOut': writeFirebaseDate(timeOut),
      'durationSeconds': durationSeconds,
      'updatedAt': serverTimestamp(),
    };
    await _rtdb.merge(path, update);
    return TimeEntry.fromFirestore(id: entryId, data: {...data, ...update});
  }

  Future<TimeEntry> adminSaveEntry({
    String? entryId,
    required String userId,
    required String userEmail,
    required String username,
    required CompanyModel company,
    required DateTime timeIn,
    DateTime? timeOut,
  }) async {
    if (timeOut != null && !timeOut.isAfter(timeIn)) {
      throw StateError('Time out must be after time in.');
    }

    final workDate = formatWorkDate(timeIn);
    final existingSameDay = await getEntryForWorkDate(
      userId: userId,
      companyId: company.id,
      workDate: workDate,
    );
    if (existingSameDay != null && existingSameDay.id != entryId) {
      throw StateError(
        'This employee already has a time card for $workDate. '
        'Edit the existing record instead.',
      );
    }

    final closed = timeOut != null;
    final durationSeconds = timeOut?.difference(timeIn).inSeconds;

    final data = <String, dynamic>{
      'userId': userId,
      'userEmail': userEmail,
      'username': username,
      'companyId': company.id,
      'companyDocumentId': company.firestoreId,
      'companyName': company.name,
      'status': closed
          ? TimeEntryStatus.closed.storageValue
          : TimeEntryStatus.open.storageValue,
      'timeIn': writeFirebaseDate(timeIn),
      'timeOut': closed ? writeFirebaseDate(timeOut) : null,
      'durationSeconds': durationSeconds,
      'workDate': workDate,
      ...periodFields(
        userId: userId,
        companyDocumentId: company.firestoreId,
        workDate: workDate,
      ),
      'updatedAt': serverTimestamp(),
    };

    if (entryId == null || entryId.isEmpty) {
      final id = _rtdb.newKey(RtdbPaths.timeEntries);
      data['createdAt'] = serverTimestamp();
      await _rtdb.set(_entryPath(id), data);
      return TimeEntry.fromFirestore(id: id, data: data);
    }

    final path = _entryPath(entryId);
    final existing = await _rtdb.getMap(path);
    if (existing == null) {
      throw StateError('Time entry not found.');
    }
    await _rtdb.merge(path, data);
    return TimeEntry.fromFirestore(id: entryId, data: {...existing, ...data});
  }

  Future<void> adminDeleteEntry(String entryId) async {
    await _rtdb.remove(_entryPath(entryId));
  }

  /// Deletes the user's time in / time out at this company on every date
  /// from [start] to [end], for days turned into a day off or leave.
  /// Returns how many entries were removed.
  Future<int> removeEntriesForDates({
    required String userId,
    required String companyId,
    String? companyDocumentId,
    required DateTime start,
    required DateTime end,
  }) async {
    final entries = await listForUserPeriod(
      userId: userId,
      companyId: companyId,
      companyDocumentId: companyDocumentId,
      start: start,
      end: end,
    );
    return removeEntries(entries);
  }

  Future<int> removeEntries(List<TimeEntry> entries) async {
    if (entries.isEmpty) return 0;
    await _rtdb.updatePaths({
      for (final entry in entries) _entryPath(entry.id): null,
    });
    return entries.length;
  }
}

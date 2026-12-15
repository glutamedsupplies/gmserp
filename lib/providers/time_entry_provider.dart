import '../core/utils/realtime_refresh.dart';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import '../models/clock_request.dart';
import '../models/company_model.dart';
import '../models/employee_time_card_profile.dart';
import '../models/employee_day_schedule_override.dart';
import '../models/leave_request.dart';
import '../models/loaded_periods.dart';
import '../models/time_card_salary.dart';
import '../models/time_card_schedule.dart';
import '../models/time_entry.dart';
import '../models/user_model.dart';
import '../services/clock_request_repository.dart';
import '../services/time_entry_repository.dart';

String _clockRequestErrorMessage(Object error, String fallback) {
  if (error is StateError) {
    final message = error.message.trim();
    if (message.isNotEmpty) return message;
  }
  if (error is FirebaseException) {
    final message = error.message?.trim();
    if (message != null && message.isNotEmpty) return message;
  }
  return fallback;
}

class TimeEntryProvider extends ChangeNotifier {
  TimeEntryProvider({
    TimeEntryRepository? repository,
    ClockRequestRepository? clockRequests,
  }) : _repository = repository ?? TimeEntryRepository(),
       _clockRequests = clockRequests ?? ClockRequestRepository();

  final TimeEntryRepository _repository;
  final ClockRequestRepository _clockRequests;

  bool isLoading = false;
  bool isSaving = false;
  String? errorMessage;
  TimeEntry? activeEntry;
  List<TimeEntry> todayEntries = [];
  List<TimeEntry> recentEntries = [];
  List<TimeEntry> allEntries = [];
  ClockRequest? pendingClockIn;
  ClockRequest? pendingClockOut;

  /// Bumped by [clear] so a reload started before sign-out is dropped.
  int _session = 0;

  Duration get todayWorked => sumEntriesDuration(todayEntries);

  Duration get weekWorked => sumEntriesInRange(
    allEntries,
    startOfWeek(DateTime.now()),
    DateTime.now(),
  );

  Duration get cutoffWorked => sumEntriesInRange(
    allEntries,
    cutoffBounds(DateTime.now()).start,
    DateTime.now(),
  );

  /// Date ranges held in [allEntries]; older periods are added on request.
  final LoadedPeriods _periods = LoadedPeriods();
  bool isLoadingPeriod = false;

  bool hasLoadedPeriod(DateTime start, DateTime end) =>
      _periods.covers(start, end);

  /// True when today already has a closed attendance session.
  bool get hasCompletedToday => todayEntries.any((entry) => !entry.isOpen);

  /// True when the employee may time in for today.
  bool get canClockInToday =>
      (activeEntry == null || hasStaleOpenEntry) &&
      todayEntries.isEmpty &&
      pendingClockIn == null;

  /// Open session from a previous work day (forgot to time out).
  bool get hasStaleOpenEntry {
    final entry = activeEntry;
    if (entry == null) return false;
    return entry.workDate != formatWorkDate(DateTime.now());
  }

  /// True when a time-out can be submitted for a prior day's open session.
  bool get canClockOutStaleSession {
    if (!hasStaleOpenEntry) return false;
    final staleDate = activeEntry!.workDate;
    if (pendingClockOut != null && pendingClockOut!.workDate == staleDate) {
      return false;
    }
    return true;
  }

  /// Allows direct clock-out for today's approved session, or a correction
  /// request for a forgotten session from a prior day.
  bool get canClockOutToday =>
      canClockOutStaleSession ||
      (!hasStaleOpenEntry && pendingClockOut == null && activeEntry != null);

  Future<bool> clockOut({
    required UserModel user,
    required CompanyModel company,
  }) async {
    if (isSaving) return false;
    final entry = activeEntry;
    if (entry == null ||
        hasStaleOpenEntry ||
        entry.userId != user.id ||
        entry.companyId != company.id) {
      errorMessage = 'An approved time-in for today is required. Use a correction request for a missed time-out.';
      notifyListeners();
      return false;
    }
    isSaving = true;
    errorMessage = null;
    notifyListeners();
    try {
      final closed = await _repository.clockOut(entryId: entry.id);
      activeEntry = null;
      todayEntries = [
        for (final item in todayEntries)
          if (item.id == closed.id) closed else item,
      ];
      recentEntries = [
        for (final item in recentEntries)
          if (item.id == closed.id) closed else item,
      ];
      _reloadInBackground(user: user, company: company);
      return true;
    } catch (error) {
      errorMessage = _clockRequestErrorMessage(
        error,
        'Could not save time out.',
      );
      return false;
    } finally {
      isSaving = false;
      notifyListeners();
    }
  }

  Future<void> loadForCompany({
    required UserModel user,
    required CompanyModel company,
  }) async {
    if (!isRealtimeRefresh) isLoading = true;
    errorMessage = null;
    notifyListeners();

    try {
      final workDate = formatWorkDate(DateTime.now());
      final results = await Future.wait([
        _repository.getOpenEntry(
          userId: user.id,
          companyId: company.id,
          companyDocumentId: company.firestoreId,
        ),
        _repository.listForWorkDate(
          userId: user.id,
          companyId: company.id,
          workDate: workDate,
          companyDocumentId: company.firestoreId,
        ),
        _repository.listRecent(
          userId: user.id,
          companyId: company.id,
          companyDocumentId: company.firestoreId,
        ),
        _clockRequests.findPendingClockIn(
          userId: user.id,
          companyId: company.id,
          workDate: workDate,
        ),
        _clockRequests.findPendingClockOut(
          userId: user.id,
          companyId: company.id,
          workDate: workDate,
        ),
      ]);

      activeEntry = results[0] as TimeEntry?;
      todayEntries = results[1] as List<TimeEntry>;
      recentEntries = results[2] as List<TimeEntry>;
      pendingClockIn = results[3] as ClockRequest?;
      pendingClockOut = await _findRelevantPendingClockOut(
        userId: user.id,
        companyId: company.id,
        todayWorkDate: workDate,
        openEntry: activeEntry,
        todayPending: results[4] as ClockRequest?,
      );
    } catch (_) {
      errorMessage = 'Unable to load time card records.';
      activeEntry = null;
      todayEntries = [];
      recentEntries = [];
      pendingClockIn = null;
      pendingClockOut = null;
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  void clear() {
    _session++;
    activeEntry = null;
    todayEntries = [];
    recentEntries = [];
    allEntries = [];
    _periods.clear();
    pendingClockIn = null;
    pendingClockOut = null;
    errorMessage = null;
    isLoading = false;
    isSaving = false;
    notifyListeners();
  }

  Future<List<TimeEntry>> _fetchLoadedPeriods({
    required UserModel user,
    required CompanyModel company,
  }) async {
    final batches = await Future.wait([
      for (final range in _periods.ranges)
        _repository.listForUserPeriod(
          userId: user.id,
          companyId: company.id,
          companyDocumentId: company.firestoreId,
          start: parseWorkDateString(range.start)!,
          end: parseWorkDateString(range.end)!,
        ),
    ]);
    final byId = {
      for (final batch in batches)
        for (final entry in batch) entry.id: entry,
    };
    return byId.values.toList()..sort((a, b) {
      final aDate = a.timeOut ?? a.timeIn;
      final bDate = b.timeOut ?? b.timeIn;
      return bDate.compareTo(aDate);
    });
  }

  /// Loads the current cut-off (see [defaultLoadRange]) plus any older
  /// periods already requested with [loadPeriod] for this user and company.
  Future<void> loadDetailsForCompany({
    required UserModel user,
    required CompanyModel company,
  }) async {
    if (!isRealtimeRefresh) isLoading = true;
    errorMessage = null;
    notifyListeners();

    _periods.useOwner('${user.id}:${company.id}');
    final range = defaultLoadRange(DateTime.now());
    _periods.add(range.start, range.end);

    try {
      final workDate = formatWorkDate(DateTime.now());
      final results = await Future.wait([
        _repository.getOpenEntry(
          userId: user.id,
          companyId: company.id,
          companyDocumentId: company.firestoreId,
        ),
        _repository.listForWorkDate(
          userId: user.id,
          companyId: company.id,
          workDate: workDate,
          companyDocumentId: company.firestoreId,
        ),
        _fetchLoadedPeriods(user: user, company: company),
        _clockRequests.findPendingClockIn(
          userId: user.id,
          companyId: company.id,
          workDate: workDate,
        ),
        _clockRequests.findPendingClockOut(
          userId: user.id,
          companyId: company.id,
          workDate: workDate,
        ),
      ]);

      activeEntry = results[0] as TimeEntry?;
      todayEntries = results[1] as List<TimeEntry>;
      allEntries = results[2] as List<TimeEntry>;
      pendingClockIn = results[3] as ClockRequest?;
      pendingClockOut = await _findRelevantPendingClockOut(
        userId: user.id,
        companyId: company.id,
        todayWorkDate: workDate,
        openEntry: activeEntry,
        todayPending: results[4] as ClockRequest?,
      );
      recentEntries = allEntries.length <= 12
          ? allEntries
          : allEntries.take(12).toList();
    } catch (_) {
      errorMessage = 'Unable to load time card records.';
      activeEntry = null;
      todayEntries = [];
      recentEntries = [];
      allEntries = [];
      pendingClockIn = null;
      pendingClockOut = null;
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  /// Downloads one older period the user asked for and keeps it loaded.
  Future<void> loadPeriod({
    required UserModel user,
    required CompanyModel company,
    required DateTime start,
    required DateTime end,
  }) async {
    if (isLoadingPeriod) return;
    isLoadingPeriod = true;
    errorMessage = null;
    notifyListeners();
    try {
      final entries = await _repository.listForUserPeriod(
        userId: user.id,
        companyId: company.id,
        companyDocumentId: company.firestoreId,
        start: start,
        end: end,
      );
      _periods.useOwner('${user.id}:${company.id}');
      _periods.add(start, end);
      final ids = {for (final entry in entries) entry.id};
      allEntries = [
        ...entries,
        ...allEntries.where((entry) => !ids.contains(entry.id)),
      ];
    } catch (_) {
      errorMessage = 'Unable to load time card records for that period.';
    } finally {
      isLoadingPeriod = false;
      notifyListeners();
    }
  }

  /// Saves today's time in immediately, without an approval request.
  Future<bool> clockIn({
    required UserModel user,
    required CompanyModel company,
    EmployeeWeeklySchedule? weeklySchedule,
    TimeCardSchedule? globalSchedule,
    List<LeaveRequest> leaves = const [],
    List<EmployeeDayScheduleOverride> dayOverrides = const [],
  }) async {
    if (isSaving) return false;
    final at = DateTime.now();
    final global = globalSchedule ?? TimeCardSchedule.defaults;
    final blockReason = clockInBlockReasonFor(
      at: at,
      weeklySchedule: weeklySchedule,
      globalSchedule: global,
      leaves: leaves,
      dayOverrides: dayOverrides,
      employeeId: user.id,
    );
    if (blockReason != null) {
      errorMessage = clockInBlockedMessage(
        at: at,
        reason: blockReason,
        dayOverrides: dayOverrides,
        employeeId: user.id,
        weeklySchedule: weeklySchedule,
        globalSchedule: global,
      );
      notifyListeners();
      return false;
    }

    isSaving = true;
    errorMessage = null;
    notifyListeners();
    try {
      final entry = await _repository.clockIn(user: user, company: company);
      activeEntry = entry;
      todayEntries = [entry, ...todayEntries];
      recentEntries = [entry, ...recentEntries];
      _reloadInBackground(user: user, company: company);
      return true;
    } catch (error) {
      errorMessage = _clockRequestErrorMessage(error, 'Could not save time in.');
      return false;
    } finally {
      isSaving = false;
      notifyListeners();
    }
  }

  Future<bool> requestClockOut({
    required UserModel user,
    required CompanyModel company,
    required String note,
    DateTime? requestedAt,
  }) async {
    if (!canClockOutToday) {
      errorMessage = pendingClockOut != null
          ? 'Your time-out request is already pending approval.'
          : 'Time in for today before timing out.';
      notifyListeners();
      return false;
    }

    isSaving = true;
    errorMessage = null;
    notifyListeners();

    try {
      pendingClockOut = await _clockRequests.submitClockOut(
        user: user,
        company: company,
        note: note,
        entryId: activeEntry?.id,
        requestedAt: requestedAt,
      );
      _reloadInBackground(user: user, company: company);
      return true;
    } catch (error) {
      errorMessage = _clockRequestErrorMessage(
        error,
        'Could not submit time-out request.',
      );
      notifyListeners();
      return false;
    } finally {
      isSaving = false;
      notifyListeners();
    }
  }

  /// Confirms a saved change with fresh data without holding up the tap.
  void _reloadInBackground({
    required UserModel user,
    required CompanyModel company,
  }) {
    _reloadLists(user: user, company: company).then(
      (_) => notifyListeners(),
      // The change itself is saved; the next refresh catches up.
      onError: (Object _) {},
    );
  }

  Future<void> _reloadLists({
    required UserModel user,
    required CompanyModel company,
  }) async {
    final session = _session;
    final workDate = formatWorkDate(DateTime.now());
    final results = await Future.wait([
      _repository.getOpenEntry(
        userId: user.id,
        companyId: company.id,
        companyDocumentId: company.firestoreId,
      ),
      _repository.listForWorkDate(
        userId: user.id,
        companyId: company.id,
        workDate: workDate,
        companyDocumentId: company.firestoreId,
      ),
      _repository.listRecent(
        userId: user.id,
        companyId: company.id,
        companyDocumentId: company.firestoreId,
      ),
      _clockRequests.findPendingClockIn(
        userId: user.id,
        companyId: company.id,
        workDate: workDate,
      ),
      _clockRequests.findPendingClockOut(
        userId: user.id,
        companyId: company.id,
        workDate: workDate,
      ),
    ]);
    if (session != _session) return;
    activeEntry = results[0] as TimeEntry?;
    todayEntries = results[1] as List<TimeEntry>;
    recentEntries = results[2] as List<TimeEntry>;
    pendingClockIn = results[3] as ClockRequest?;
    pendingClockOut = await _findRelevantPendingClockOut(
      userId: user.id,
      companyId: company.id,
      todayWorkDate: workDate,
      openEntry: activeEntry,
      todayPending: results[4] as ClockRequest?,
    );
  }

  Future<ClockRequest?> _findRelevantPendingClockOut({
    required String userId,
    required String companyId,
    required String todayWorkDate,
    required TimeEntry? openEntry,
    required ClockRequest? todayPending,
  }) async {
    if (todayPending != null) return todayPending;
    if (openEntry == null || openEntry.workDate == todayWorkDate) {
      return null;
    }
    return _clockRequests.findPendingClockOut(
      userId: userId,
      companyId: companyId,
      workDate: openEntry.workDate,
    );
  }
}

DateTime startOfWeek(DateTime date) {
  final local = DateTime(date.year, date.month, date.day);
  return local.subtract(Duration(days: local.weekday - 1));
}

DateTime startOfMonth(DateTime date) {
  return DateTime(date.year, date.month);
}

Duration sumEntriesDuration(List<TimeEntry> entries, [DateTime? asOf]) {
  final now = asOf ?? DateTime.now();
  var total = Duration.zero;
  for (final entry in entries) {
    total += entryDuration(entry, now);
  }
  return total;
}

Duration sumEntriesInRange(
  List<TimeEntry> entries,
  DateTime rangeStart,
  DateTime rangeEnd, [
  DateTime? asOf,
]) {
  final now = asOf ?? DateTime.now();
  var total = Duration.zero;
  for (final entry in entries) {
    if (entry.isMissingTimeOutAt(now)) continue;
    final entryEnd = entry.timeOut ?? now;
    if (entry.timeIn.isBefore(rangeEnd) && entryEnd.isAfter(rangeStart)) {
      final overlapStart = entry.timeIn.isAfter(rangeStart)
          ? entry.timeIn
          : rangeStart;
      final overlapEnd = entryEnd.isBefore(rangeEnd) ? entryEnd : rangeEnd;
      if (overlapEnd.isAfter(overlapStart)) {
        total += overlapEnd.difference(overlapStart);
      }
    }
  }
  return total;
}

Duration entryDuration(TimeEntry entry, DateTime asOf) {
  if (entry.isMissingTimeOutAt(asOf)) return Duration.zero;
  if (entry.isOpen) return asOf.difference(entry.timeIn);
  return entry.duration;
}

Map<String, List<TimeEntry>> groupEntriesByWorkDate(List<TimeEntry> entries) {
  final grouped = <String, List<TimeEntry>>{};
  for (final entry in entries) {
    grouped.putIfAbsent(entry.workDate, () => []).add(entry);
  }
  for (final list in grouped.values) {
    list.sort((a, b) => b.timeIn.compareTo(a.timeIn));
  }
  return grouped;
}

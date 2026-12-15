import '../core/utils/rtdb_platform.dart';
import '../models/activity_log_entry.dart';
import '../models/announcement.dart';
import '../models/clock_request.dart';
import '../models/leave_request.dart';
import '../models/loaded_periods.dart';
import '../models/salary_rate_change.dart';
import '../models/time_card_change_request.dart';
import '../models/time_card_profile_change.dart';
import 'announcement_repository.dart';
import 'clock_request_repository.dart';
import 'leave_request_repository.dart';
import 'salary_rate_change_repository.dart';
import 'time_card_profile_change_repository.dart';
import 'time_card_change_request_repository.dart';

class ActivityLogRepository {
  ActivityLogRepository({
    LeaveRequestRepository? leaveRepository,
    TimeCardChangeRequestRepository? timeChangeRepository,
    ClockRequestRepository? clockRepository,
    SalaryRateChangeRepository? salaryRateRepository,
    TimeCardProfileChangeRepository? timeCardProfileChangeRepository,
    AnnouncementRepository? announcementRepository,
  })  : _leaveRepository = leaveRepository ?? LeaveRequestRepository(),
        _timeChangeRepository =
            timeChangeRepository ?? TimeCardChangeRequestRepository(),
        _clockRepository = clockRepository ?? ClockRequestRepository(),
        _salaryRateRepository =
            salaryRateRepository ?? SalaryRateChangeRepository(),
        _timeCardProfileRepository =
            timeCardProfileChangeRepository ?? TimeCardProfileChangeRepository(),
        _announcementRepository =
            announcementRepository ?? AnnouncementRepository();

  /// Missing timestamps sort to the bottom (oldest), not the top.
  static final DateTime _unknownOccurredAt =
      DateTime.fromMillisecondsSinceEpoch(0);

  static const _personalRecordsPerWeek = 20;

  final LeaveRequestRepository _leaveRepository;
  final TimeCardChangeRequestRepository _timeChangeRepository;
  final ClockRequestRepository _clockRepository;
  final SalaryRateChangeRepository _salaryRateRepository;
  final TimeCardProfileChangeRepository _timeCardProfileRepository;
  final AnnouncementRepository _announcementRepository;

  /// Everything resolved or recorded from [since] onward (plus pending).
  Future<List<ActivityLogEntry>> listResolved({required DateTime since}) async {
    late List<LeaveRequest> leaves;
    late List<TimeCardChangeRequest> timeEdits;
    late List<ClockRequest> clocks;
    late List<SalaryRateChange> salaryChanges;
    late List<TimeCardProfileChange> profileChanges;
    late List<Announcement> announcements;

    if (preferRtdbPolling) {
      leaves = await _leaveRepository.listSince(since);
      timeEdits = await _timeChangeRepository.listSince(since, hydrate: false);
      clocks = await _safeList(() => _clockRepository.listSince(since), const <ClockRequest>[]);
      salaryChanges =
          await _safeList(() => _salaryRateRepository.listSince(since), const <SalaryRateChange>[]);
      profileChanges = await _safeList(
        () => _timeCardProfileRepository.listSince(since),
        const <TimeCardProfileChange>[],
      );
      announcements =
          await _safeList(() => _announcementRepository.listSince(since), const <Announcement>[]);
    } else {
      final results = await Future.wait([
        _leaveRepository.listSince(since),
        _timeChangeRepository.listSince(since),
        _safeList(() => _clockRepository.listSince(since), const <ClockRequest>[]),
        _safeList(() => _salaryRateRepository.listSince(since), const <SalaryRateChange>[]),
        _safeList(
          () => _timeCardProfileRepository.listSince(since),
          const <TimeCardProfileChange>[],
        ),
        _safeList(() => _announcementRepository.listSince(since), const <Announcement>[]),
      ]);
      leaves = results[0] as List<LeaveRequest>;
      timeEdits = results[1] as List<TimeCardChangeRequest>;
      clocks = results[2] as List<ClockRequest>;
      salaryChanges = results[3] as List<SalaryRateChange>;
      profileChanges = results[4] as List<TimeCardProfileChange>;
      announcements = results[5] as List<Announcement>;
    }

    final logs = <ActivityLogEntry>[
      for (final leave in leaves)
        if (_isResolved(leave.status)) _fromLeave(leave),
      for (final change in timeEdits)
        if (_isResolved(change.status)) _fromTimeEdit(change),
      for (final clock in clocks)
        if (_isResolved(clock.status)) _fromClock(clock),
      for (final change in salaryChanges) _fromSalary(change),
      for (final change in profileChanges) _fromTimeCardProfile(change),
      for (final item in announcements) _fromAnnouncement(item),
    ];

    logs.sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
    return logs;
  }

  /// Approved/declined leave, time-card, and clock outcomes for one user,
  /// plus salary / announcement updates addressed to that user.
  Future<List<ActivityLogEntry>> listResolvedForUser(
    String userId, {
    required DateTime since,
    String? companyId,
    String? companyDocumentId,
  }) async {
    late List<LeaveRequest> leaves;
    late List<TimeCardChangeRequest> asRequester;
    late List<TimeCardChangeRequest> asEmployee;
    late List<ClockRequest> clocks;
    late List<SalaryRateChange> salaryChanges;
    late List<TimeCardProfileChange> profileChanges;
    late List<Announcement> announcements;

    // Per-user lists cannot also filter by date on the server, so only the
    // newest records are downloaded: plenty for the weeks being shown.
    final weeks = (DateTime.now().difference(since).inDays / activityWindowDays)
        .ceil()
        .clamp(1, 52);
    final limit = weeks * _personalRecordsPerWeek;

    if (preferRtdbPolling) {
      leaves = await _safeList(
        () => _leaveRepository.listByUserId(userId, limit: limit),
        const <LeaveRequest>[],
      );
      asRequester = await _safeList(
        () => _timeChangeRepository.listByRequester(userId, limit: limit),
        const <TimeCardChangeRequest>[],
      );
      asEmployee = await _safeList(
        () => _timeChangeRepository.listByEmployeeId(userId, limit: limit),
        const <TimeCardChangeRequest>[],
      );
      clocks = await _safeList(
        () => _clockRepository.listForUser(userId, limit: limit),
        const <ClockRequest>[],
      );
      salaryChanges = await _safeList(
        () => _salaryRateRepository.listForRecipient(userId, since: since),
        const <SalaryRateChange>[],
      );
      profileChanges = await _safeList(
        () => _timeCardProfileRepository.listForRecipient(userId, since: since),
        const <TimeCardProfileChange>[],
      );
      announcements = await _safeList(
        () => _announcementRepository.listForRecipient(userId, since: since),
        const <Announcement>[],
      );
    } else {
      final results = await Future.wait([
        _safeList(
          () => _leaveRepository.listByUserId(userId, limit: limit),
          const <LeaveRequest>[],
        ),
        _safeList(
          () => _timeChangeRepository.listByRequester(userId, limit: limit),
          const <TimeCardChangeRequest>[],
        ),
        _safeList(
          () => _timeChangeRepository.listByEmployeeId(userId, limit: limit),
          const <TimeCardChangeRequest>[],
        ),
        _safeList(
          () => _clockRepository.listForUser(userId, limit: limit),
          const <ClockRequest>[],
        ),
        _safeList(
          () => _salaryRateRepository.listForRecipient(userId, since: since),
          const <SalaryRateChange>[],
        ),
        _safeList(
          () => _timeCardProfileRepository.listForRecipient(userId, since: since),
          const <TimeCardProfileChange>[],
        ),
        _safeList(
          () => _announcementRepository.listForRecipient(userId, since: since),
          const <Announcement>[],
        ),
      ]);
      leaves = results[0] as List<LeaveRequest>;
      asRequester = results[1] as List<TimeCardChangeRequest>;
      asEmployee = results[2] as List<TimeCardChangeRequest>;
      clocks = results[3] as List<ClockRequest>;
      salaryChanges = results[4] as List<SalaryRateChange>;
      profileChanges = results[5] as List<TimeCardProfileChange>;
      announcements = results[6] as List<Announcement>;
    }

    final seenTimeIds = <String>{};
    final logs = <ActivityLogEntry>[
      for (final leave in leaves)
        if (_isResolved(leave.status))
          _fromLeave(leave, forViewerId: userId),
      for (final clock in clocks)
        if (_isResolved(clock.status))
          _fromClock(clock, forViewerId: userId),
      for (final change in salaryChanges)
        _fromSalary(change, forViewerId: userId),
      for (final change in profileChanges)
        _fromTimeCardProfile(change, forViewerId: userId),
      for (final item in announcements) _fromAnnouncement(item),
    ];

    void addTime(TimeCardChangeRequest change) {
      if (!_isResolved(change.status)) return;
      if (!seenTimeIds.add(change.id)) return;
      logs.add(_fromTimeEdit(change, forViewerId: userId));
    }

    for (final change in asRequester) {
      addTime(change);
    }
    for (final change in asEmployee) {
      addTime(change);
    }

    logs
      ..removeWhere((entry) => entry.occurredAt.isBefore(since))
      ..sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
    if (companyId == null && companyDocumentId == null) return logs;
    return logs
        .where(
          (entry) => _matchesCompany(
            entry,
            companyId: companyId,
            companyDocumentId: companyDocumentId,
          ),
        )
        .toList();
  }

  bool _matchesCompany(
    ActivityLogEntry entry, {
    String? companyId,
    String? companyDocumentId,
  }) {
    if (companyId != null &&
        (entry.companyId == companyId ||
            entry.companyDocumentId == companyId)) {
      return true;
    }
    if (companyDocumentId != null &&
        (entry.companyId == companyDocumentId ||
            entry.companyDocumentId == companyDocumentId)) {
      return true;
    }
    return false;
  }

  Future<List<T>> _safeList<T>(
    Future<List<T>> Function() load,
    List<T> fallback,
  ) async {
    try {
      return await load();
    } catch (_) {
      return fallback;
    }
  }

  bool _isResolved(String status) {
    final s = status.toLowerCase();
    return s == 'approved' || s == 'rejected';
  }

  ActivityLogEntry _fromLeave(LeaveRequest leave, {String? forViewerId}) {
    final approved = leave.status.toLowerCase() == 'approved';
    final range = '${leave.startDate} → ${leave.endDate}';
    final isMine = forViewerId != null && leave.userId == forViewerId;
    final reviewer = leave.reviewedByName.trim();
    final summary = isMine
        ? (approved
            ? 'Your leave request was approved'
            : 'Your leave request was declined')
        : (approved ? 'Leave approved' : 'Leave rejected');
    final detailParts = <String>[
      if (leave.reason.trim().isNotEmpty) leave.reason.trim(),
      range,
      if (reviewer.isNotEmpty)
        approved ? 'Approved by $reviewer' : 'Declined by $reviewer',
    ];
    return ActivityLogEntry(
      id: 'leave:${leave.id}',
      kind: ActivityLogKind.leave,
      status: leave.status,
      companyId: leave.companyId,
      companyDocumentId: leave.companyDocumentId,
      companyName: leave.companyName,
      subjectName: leave.username,
      subjectEmail: leave.userEmail,
      summary: summary,
      detail: detailParts.join(' · '),
      occurredAt: leave.updatedAt ?? leave.createdAt ?? _unknownOccurredAt,
      leaveRange: range,
      reviewerName: reviewer,
    );
  }

  ActivityLogEntry _fromTimeEdit(
    TimeCardChangeRequest change, {
    String? forViewerId,
  }) {
    final approved = change.status.toLowerCase() == 'approved';
    final current = change.hasPriorRecord
        ? '${change.currentTimeInLabel} → ${change.currentTimeOutLabel}'
        : 'No prior record';
    final proposed =
        '${change.proposedTimeInLabel} → ${change.proposedTimeOutLabel}';
    final asRequester =
        forViewerId != null && change.requesterId == forViewerId;
    final asEmployee =
        forViewerId != null && change.employeeId == forViewerId;
    final reviewer = change.reviewedByName.trim();
    final direct = change.isDirectEdit;
    final String summary;
    if (direct) {
      if (asEmployee) {
        summary = 'Your time entry was updated';
      } else if (asRequester) {
        summary = 'You updated an employee time entry';
      } else {
        summary = 'Employee time entry updated';
      }
    } else if (asRequester) {
      summary = approved
          ? 'Your time change request was approved'
          : 'Your time change request was declined';
    } else if (asEmployee) {
      summary = approved
          ? 'A time card change for you was approved'
          : 'A time card change for you was declined';
    } else {
      summary = approved ? 'Time change approved' : 'Time change rejected';
    }
    final detailParts = <String>[
      '$current → $proposed',
      if (change.workDate.isNotEmpty) 'Date ${change.workDate}',
      if (change.note.trim().isNotEmpty) 'Note: ${change.note.trim()}',
      if (reviewer.isNotEmpty)
        direct
            ? 'Updated by $reviewer'
            : (approved ? 'Approved by $reviewer' : 'Declined by $reviewer'),
    ];
    return ActivityLogEntry(
      id: 'time:${change.id}',
      kind: ActivityLogKind.timeEdit,
      status: change.status,
      companyId: change.companyId,
      companyDocumentId: change.companyDocumentId,
      companyName: change.companyName,
      subjectName: change.employeeName,
      subjectEmail: change.employeeEmail,
      actorName: change.requesterName,
      reviewerName: reviewer,
      workDate: change.workDate,
      summary: summary,
      detail: detailParts.join(' · '),
      occurredAt: change.updatedAt ?? change.createdAt ?? _unknownOccurredAt,
    );
  }

  ActivityLogEntry _fromClock(ClockRequest clock, {String? forViewerId}) {
    final approved = clock.status.toLowerCase() == 'approved';
    final isMine = forViewerId != null && clock.userId == forViewerId;
    final reviewer = clock.reviewedByName.trim();
    final kind = clock.typeLabel.toLowerCase();
    final summary = isMine
        ? (approved
            ? 'Your $kind request was approved'
            : 'Your $kind request was declined')
        : (approved
            ? '${clock.typeLabel} approved'
            : '${clock.typeLabel} rejected');
    final detailParts = <String>[
      'Date ${clock.workDate}',
      'Requested at ${clock.requestedAtLabel}',
      if (clock.note.trim().isNotEmpty) 'Note: ${clock.note.trim()}',
      if (reviewer.isNotEmpty)
        approved ? 'Approved by $reviewer' : 'Declined by $reviewer',
    ];
    return ActivityLogEntry(
      id: 'clock:${clock.id}',
      kind: ActivityLogKind.clock,
      status: clock.status,
      companyId: clock.companyId,
      companyDocumentId: clock.companyDocumentId,
      companyName: clock.companyName,
      subjectName: clock.username,
      subjectEmail: clock.userEmail,
      reviewerName: reviewer,
      workDate: clock.workDate,
      summary: summary,
      detail: detailParts.join(' · '),
      occurredAt: clock.updatedAt ?? clock.createdAt ?? clock.requestedAt,
    );
  }

  ActivityLogEntry _fromSalary(
    SalaryRateChange change, {
    String? forViewerId,
  }) {
    final isEmployee =
        forViewerId != null && change.employeeId == forViewerId;
    final summary = isEmployee
        ? 'Your daily salary rate was updated'
        : 'Daily salary rate updated';
    final actor = change.actorName.trim().isEmpty
        ? 'Admin'
        : change.actorName.trim();
    final detail = isEmployee
        ? '${change.rateChangeLabel} · by $actor'
        : '${change.employeeName.isEmpty ? 'Employee' : change.employeeName}'
            ' · ${change.rateChangeLabel} · by $actor';
    return ActivityLogEntry(
      id: 'salary:${change.id}',
      kind: ActivityLogKind.salaryRate,
      status: 'updated',
      companyId: change.companyId,
      companyDocumentId: change.companyDocumentId,
      companyName: change.companyName,
      subjectName: change.employeeName,
      subjectEmail: change.employeeEmail,
      actorName: change.actorName,
      summary: summary,
      detail: detail,
      occurredAt: change.createdAt ?? _unknownOccurredAt,
    );
  }

  ActivityLogEntry _fromTimeCardProfile(
    TimeCardProfileChange change, {
    String? forViewerId,
  }) {
    final isEmployee =
        forViewerId != null && change.employeeId == forViewerId;
    final isActor = forViewerId != null && change.actorId == forViewerId;
    final summary = isEmployee
        ? 'Your time card settings were updated'
        : isActor
            ? 'You updated an employee time card'
            : 'Employee time card settings updated';
    final actor = change.actorName.trim().isEmpty
        ? 'Admin'
        : change.actorName.trim();
    final detail = isEmployee
        ? '${change.changeSummary} · by $actor'
        : '${change.employeeName.isEmpty ? 'Employee' : change.employeeName}'
            ' · ${change.changeSummary} · by $actor';
    return ActivityLogEntry(
      id: 'profile:${change.id}',
      kind: ActivityLogKind.timeCardSettings,
      status: 'updated',
      companyId: change.companyId,
      companyDocumentId: change.companyDocumentId,
      companyName: change.companyName,
      subjectName: change.employeeName,
      subjectEmail: change.employeeEmail,
      actorName: change.actorName,
      summary: summary,
      detail: detail,
      occurredAt: change.createdAt ?? _unknownOccurredAt,
    );
  }

  ActivityLogEntry _fromAnnouncement(Announcement item) {
    final actor =
        item.actorName.trim().isEmpty ? 'Super Admin' : item.actorName.trim();
    return ActivityLogEntry(
      id: 'announce:${item.id}',
      kind: ActivityLogKind.announcement,
      status: 'sent',
      companyId: item.companyId,
      companyDocumentId: item.companyDocumentId,
      companyName: item.companyName,
      subjectName: item.subject,
      subjectEmail: '',
      actorName: actor,
      summary: item.subject,
      detail: item.message,
      occurredAt: item.createdAt ?? _unknownOccurredAt,
    );
  }
}

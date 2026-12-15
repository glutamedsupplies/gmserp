import '../core/utils/firebase_data.dart';
import 'employee_time_card_profile.dart';
import 'time_entry.dart';

/// One-off schedule override for a specific employee work date.
///
/// Does not change the employee weekly schedule in time card settings.
class EmployeeDayScheduleOverride {
  final String id;
  final String userId;
  final String companyId;
  final String companyDocumentId;
  final String workDate;
  final bool isDayOff;
  final bool isRegularWorkDay;
  final bool isEmergencyLeave;
  final bool isUnpaidLeave;
  final bool isPioneeringLeave;
  final String note;
  final DayShiftSchedule? shift;
  final String setById;
  final String setByName;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const EmployeeDayScheduleOverride({
    required this.id,
    required this.userId,
    required this.companyId,
    required this.companyDocumentId,
    required this.workDate,
    this.isDayOff = true,
    this.isRegularWorkDay = false,
    this.isEmergencyLeave = false,
    this.isUnpaidLeave = false,
    this.isPioneeringLeave = false,
    this.note = '',
    this.shift,
    this.setById = '',
    this.setByName = '',
    this.createdAt,
    this.updatedAt,
  });

  factory EmployeeDayScheduleOverride.fromFirestore({
    required String id,
    required Map<String, dynamic> data,
  }) {
    return EmployeeDayScheduleOverride(
      id: id,
      userId: data['userId']?.toString() ?? '',
      companyId: data['companyId']?.toString() ?? '',
      companyDocumentId: data['companyDocumentId']?.toString() ?? '',
      workDate: data['workDate']?.toString() ?? '',
      isRegularWorkDay: parseFirebaseBool(data['isRegularWorkDay'], false),
      isDayOff: parseFirebaseBool(data['isDayOff'], true),
      isEmergencyLeave: parseFirebaseBool(data['isEmergencyLeave'], false),
      isUnpaidLeave: parseFirebaseBool(data['isUnpaidLeave'], false),
      isPioneeringLeave: parseFirebaseBool(data['isPioneeringLeave'], false),
      note: data['note']?.toString() ?? '',
      shift: data['shift'] is Map
          ? DayShiftSchedule.fromFirestore(data['shift'])
          : null,
      setById: data['setById']?.toString() ?? '',
      setByName: data['setByName']?.toString() ?? '',
      createdAt: parseFirebaseDate(data['createdAt']),
      updatedAt: parseFirebaseDate(data['updatedAt']),
    );
  }

  Map<String, dynamic> toFirestore() {
    return {
      'userId': userId,
      'companyId': companyId,
      'companyDocumentId': companyDocumentId,
      'workDate': workDate,
      'isDayOff': isDayOff,
      'isRegularWorkDay': isRegularWorkDay,
      'isEmergencyLeave': isEmergencyLeave,
      'isUnpaidLeave': isUnpaidLeave,
      'isPioneeringLeave': isPioneeringLeave,
      'note': note,
      if (shift != null) 'shift': shift!.toFirestore(),
      'setById': setById,
      'setByName': setByName,
      'createdAt': createdAt != null
          ? writeFirebaseDate(createdAt!)
          : serverTimestamp(),
      'updatedAt': serverTimestamp(),
    };
  }
}

/// Resolves hours for one date without modifying the stored weekly schedule.
EmployeeWeeklySchedule? scheduleForEmployeeDate({
  required DateTime date,
  required String userId,
  required List<EmployeeDayScheduleOverride> overrides,
  EmployeeWeeklySchedule? weeklySchedule,
}) {
  for (final item in overrides) {
    if (item.userId == userId &&
        item.workDate == formatWorkDate(date) &&
        !item.isDayOff &&
        !item.isEmergencyLeave &&
        !item.isUnpaidLeave &&
        !item.isPioneeringLeave &&
        item.shift != null) {
      return (weeklySchedule ?? const EmployeeWeeklySchedule({})).copyWithDay(
        date.weekday,
        item.shift!,
      );
    }
  }
  return weeklySchedule;
}

bool isForcedEmployeeDayOff({
  required List<EmployeeDayScheduleOverride> overrides,
  required String userId,
  required String workDate,
}) {
  for (final override in overrides) {
    if (override.userId == userId &&
        override.workDate == workDate &&
        override.isDayOff) {
      return true;
    }
  }
  return false;
}

bool isEmployeeEmergencyLeave({
  required List<EmployeeDayScheduleOverride> overrides,
  required String userId,
  required String workDate,
}) => overrides.any(
  (item) =>
      item.userId == userId &&
      item.workDate == workDate &&
      item.isEmergencyLeave,
);

bool isEmployeeUnpaidLeave({
  required List<EmployeeDayScheduleOverride> overrides,
  required String userId,
  required String workDate,
}) => overrides.any(
  (item) =>
      item.userId == userId && item.workDate == workDate && item.isUnpaidLeave,
);

bool isEmployeePioneeringLeave({
  required List<EmployeeDayScheduleOverride> overrides,
  required String userId,
  required String workDate,
}) => overrides.any(
  (item) =>
      item.userId == userId &&
      item.workDate == workDate &&
      item.isPioneeringLeave,
);

List<EmployeeDayScheduleOverride> overridesForUser({
  required List<EmployeeDayScheduleOverride> overrides,
  required String userId,
}) {
  return overrides.where((item) => item.userId == userId).toList();
}

bool isEmployeeRegularWorkDay({
  required List<EmployeeDayScheduleOverride> overrides,
  required String userId,
  required String workDate,
}) => overrides.any(
  (item) =>
      item.userId == userId &&
      item.workDate == workDate &&
      item.isRegularWorkDay,
);

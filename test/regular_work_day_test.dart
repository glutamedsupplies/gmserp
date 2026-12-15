import 'package:flutter_test/flutter_test.dart';
import 'package:new_gmserp/models/employee_day_schedule_override.dart';
import 'package:new_gmserp/models/leave_request.dart';
import 'package:new_gmserp/models/time_card_salary.dart';
import 'package:new_gmserp/models/time_card_table.dart';

void main() {
  const override = EmployeeDayScheduleOverride(
    id: 'override',
    userId: 'u',
    companyId: 'c',
    companyDocumentId: 'c',
    workDate: '2026-08-29',
    isDayOff: false,
    isRegularWorkDay: true,
  );
  const leave = LeaveRequest(
    id: 'leave',
    userId: 'u',
    companyId: 'c',
    companyDocumentId: 'c',
    companyName: 'Company',
    username: 'Employee',
    userEmail: '',
    reason: '',
    startDate: '2026-08-28',
    endDate: '2026-08-30',
    status: 'approved',
  );
  const unpaidLeave = EmployeeDayScheduleOverride(
    id: 'unpaid-leave',
    userId: 'u',
    companyId: 'c',
    companyDocumentId: 'c',
    workDate: '2026-08-26',
    isDayOff: false,
    isUnpaidLeave: true,
  );
  const pioneeringLeave = EmployeeDayScheduleOverride(
    id: 'pioneering-leave',
    userId: 'u',
    companyId: 'c',
    companyDocumentId: 'c',
    workDate: '2026-08-26',
    isDayOff: false,
    isPioneeringLeave: true,
  );
  const emergencyLeave = EmployeeDayScheduleOverride(
    id: 'emergency-leave',
    userId: 'u',
    companyId: 'c',
    companyDocumentId: 'c',
    workDate: '2026-08-27',
    isDayOff: false,
    isEmergencyLeave: true,
    note: 'Emergency',
  );
  final date = DateTime(2026, 8, 29, 9);

  test(
    'regular day replaces leave and weekly day off without adding attendance',
    () {
      expect(
        resolveAttendanceStatus(
          date: date,
          now: DateTime(2026, 8, 30),
          entries: [],
          schedule: TimeCardSchedule.defaults,
          leaves: [leave],
          dayOverrides: [override],
          employeeId: 'u',
        ),
        AttendanceStatus.absent,
      );
      expect(
        clockInBlockReasonFor(
          at: date,
          leaves: [leave],
          dayOverrides: [override],
          employeeId: 'u',
        ),
        isNull,
      );
      expect(
        clockInBlockReasonFor(
          at: DateTime(2026, 8, 29, 7),
          leaves: [leave],
          dayOverrides: [override],
          employeeId: 'u',
        ),
        ClockInBlockReason.tooEarly,
      );
    },
  );

  test(
    'restoring one date preserves other leave dates and employee restrictions',
    () {
      expect(
        totalApprovedLeaveDaysForUser(
          leaves: [leave],
          userId: 'u',
          dayOverrides: [override],
        ),
        2,
      );
      expect(
        clockInBlockReasonFor(
          at: DateTime(2026, 8, 28, 9),
          leaves: [leave],
          dayOverrides: [override],
          employeeId: 'u',
        ),
        ClockInBlockReason.onLeave,
      );
      expect(
        clockInBlockReasonFor(
          at: date,
          dayOverrides: [override],
          employeeId: 'another',
        ),
        ClockInBlockReason.dayOff,
      );
    },
  );

  test(
    'regular day flag survives storage and defaults to false for old records',
    () {
      expect(
        EmployeeDayScheduleOverride.fromFirestore(
          id: override.id,
          data: override.toFirestore(),
        ).isRegularWorkDay,
        isTrue,
      );
      expect(
        EmployeeDayScheduleOverride.fromFirestore(
          id: 'old',
          data: {'isDayOff': true},
        ).isRegularWorkDay,
        isFalse,
      );
    },
  );

  test('manual unpaid leave appears as leave and blocks clock-in', () {
    final workDate = DateTime(2026, 8, 26, 9);
    expect(
      resolveAttendanceStatus(
        date: workDate,
        now: DateTime(2026, 8, 27),
        entries: [],
        schedule: TimeCardSchedule.defaults,
        leaves: const [],
        dayOverrides: [unpaidLeave],
        employeeId: 'u',
      ),
      AttendanceStatus.onLeave,
    );
    expect(
      clockInBlockReasonFor(
        at: workDate,
        dayOverrides: [unpaidLeave],
        employeeId: 'u',
      ),
      ClockInBlockReason.onLeave,
    );
    expect(
      totalApprovedLeaveDaysForUser(
        leaves: const [],
        userId: 'u',
        dayOverrides: [unpaidLeave],
      ),
      1,
    );
  });

  test('unpaid leave flag survives storage and old records default off', () {
    expect(
      EmployeeDayScheduleOverride.fromFirestore(
        id: unpaidLeave.id,
        data: unpaidLeave.toFirestore(),
      ).isUnpaidLeave,
      isTrue,
    );
    expect(
      EmployeeDayScheduleOverride.fromFirestore(
        id: 'old',
        data: {'isDayOff': false},
      ).isUnpaidLeave,
      isFalse,
    );
  });

  test('emergency leave is included in leave-day totals', () {
    expect(
      totalApprovedLeaveDaysForUser(
        leaves: const [],
        userId: 'u',
        dayOverrides: [emergencyLeave],
      ),
      1,
    );
  });

  test('Pioneering Leave is a paid leave day and blocks clock-in', () {
    final workDate = DateTime(2026, 8, 26, 9);
    expect(
      resolveAttendanceStatus(
        date: workDate,
        now: DateTime(2026, 8, 27),
        entries: [],
        schedule: TimeCardSchedule.defaults,
        leaves: const [],
        dayOverrides: [pioneeringLeave],
        employeeId: 'u',
      ),
      AttendanceStatus.pioneeringLeave,
    );
    expect(
      clockInBlockReasonFor(
        at: workDate,
        dayOverrides: [pioneeringLeave],
        employeeId: 'u',
      ),
      ClockInBlockReason.onLeave,
    );
    expect(
      totalApprovedLeaveDaysForUser(
        leaves: const [],
        userId: 'u',
        dayOverrides: [pioneeringLeave],
      ),
      1,
    );
    expect(
      EmployeeDayScheduleOverride.fromFirestore(
        id: pioneeringLeave.id,
        data: pioneeringLeave.toFirestore(),
      ).isPioneeringLeave,
      isTrue,
    );
    expect(
      AttendanceStatus.fromLabel('Pioneering Leave'),
      AttendanceStatus.pioneeringLeave,
    );
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:new_gmserp/models/time_card_table.dart';

void main() {
  String name(String employee, TimeCardPeriodFilter filter, DateTime date) =>
      timeCardPngFileName(
        employeeName: employee,
        filter: filter,
        periodDate: date,
      );

  test('file name carries the employee and the exact date range', () {
    final sept = DateTime(2026, 9, 20);
    expect(
      name('Juan Dela Cruz', TimeCardPeriodFilter.last15Days, sept),
      'time_card_Juan_Dela_Cruz_2026-09-01_to_2026-09-15.png',
    );
    expect(
      name('Juan Dela Cruz', TimeCardPeriodFilter.days16ToEnd, sept),
      'time_card_Juan_Dela_Cruz_2026-09-16_to_2026-09-30.png',
    );
    expect(
      name('All employees', TimeCardPeriodFilter.wholeMonth, DateTime(2026, 2, 3)),
      'time_card_All_employees_2026-02-01_to_2026-02-28.png',
    );
    expect(
      name('Ana', TimeCardPeriodFilter.daily, sept),
      'time_card_Ana_2026-09-20.png',
    );
  });

  test('unsafe characters are stripped from the employee name', () {
    expect(
      name(' Ma. José / O\'Neil: ', TimeCardPeriodFilter.daily, DateTime(2026, 9, 1)),
      'time_card_Ma_Jos_O_Neil_2026-09-01.png',
    );
    expect(
      name('   ', TimeCardPeriodFilter.daily, DateTime(2026, 9, 1)),
      'time_card_employee_2026-09-01.png',
    );
  });
}

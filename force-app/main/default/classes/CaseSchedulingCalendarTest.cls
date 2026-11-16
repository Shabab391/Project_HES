@IsTest
private class CaseSchedulingCalendarTest {
    @IsTest
    static void appendixA3SkipsHolidayAndWeekend() {
        // Fixed dates are the scenario specified in Appendix A.
        Date assignmentDate = Date.newInstance(2026, 12, 23);
        Date holidayDate = Date.newInstance(2026, 12, 24);
        Date fridayDate = Date.newInstance(2026, 12, 25);
        Date saturdayDate = Date.newInstance(2026, 12, 26);
        Date sundayDate = Date.newInstance(2026, 12, 27);
        Date mondayDate = Date.newInstance(2026, 12, 28);

        Test.startTest();

        System.assertEquals(
            true,
            CaseSchedulingCalendar.isWorkingDate(assignmentDate),
            'Wednesday 23 December must be a working day.'
        );
        System.assertEquals(
            false,
            CaseSchedulingCalendar.isWorkingDate(holidayDate),
            'Thursday 24 December must be excluded as a holiday.'
        );
        System.assertEquals(
            true,
            CaseSchedulingCalendar.isWorkingDate(fridayDate),
            'Appendix A treats Friday 25 December as a working day.'
        );
        System.assertEquals(
            false,
            CaseSchedulingCalendar.isWorkingDate(saturdayDate),
            'Saturday must be excluded.'
        );
        System.assertEquals(
            false,
            CaseSchedulingCalendar.isWorkingDate(sundayDate),
            'Sunday must be excluded.'
        );

        List<Date> workingDates =
            CaseSchedulingCalendar.workingDates(
                assignmentDate,
                6
            );

        CaseCapacityPlanner.Plan plan =
            CaseCapacityPlanner.allocate(
                20,
                8,
                workingDates,
                new Map<Date, Decimal>()
            );

        Test.stopTest();

        System.assertEquals(
            new List<Date>{
                assignmentDate,
                fridayDate,
                mondayDate
            },
            workingDates,
            'Only Wednesday, Friday, and Monday should be available.'
        );

        System.assertEquals(true, plan.fullyAllocated);
        System.assertEquals(0, plan.remainingHours);
        System.assertEquals(3, plan.allocations.size());

        System.assertEquals(
            assignmentDate, plan.allocations[0].plannedDate
        );
        System.assertEquals(8, plan.allocations[0].hours);

        System.assertEquals(
            fridayDate, plan.allocations[1].plannedDate
        );
        System.assertEquals(8, plan.allocations[1].hours);

        System.assertEquals(
            mondayDate, plan.allocations[2].plannedDate
        );
        System.assertEquals(4, plan.allocations[2].hours);
    }
}
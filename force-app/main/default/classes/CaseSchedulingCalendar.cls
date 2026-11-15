public with sharing class CaseSchedulingCalendar {
    public class ConfigurationException extends Exception {}

    private static BusinessHours cachedCalendar;
    private static Map<Date, Boolean> workingDateCache =
        new Map<Date, Boolean>();

    public static BusinessHours getCalendar() {
        if (cachedCalendar != null) {
            return cachedCalendar;
        }

        HES_Scheduling_Setting__mdt settings =
            HES_Scheduling_Setting__mdt.getInstance('Default');

        if (settings == null
            || String.isBlank(settings.Business_Hours_Name__c)) {
            throw new ConfigurationException(
                'The scheduling calendar configuration is missing.'
            );
        }

        String calendarName = settings.Business_Hours_Name__c;

        List<BusinessHours> calendars = [
            SELECT Id, Name, TimeZoneSidKey
            FROM BusinessHours
            WHERE Name = :calendarName
                AND IsActive = true
            WITH USER_MODE
            LIMIT 2
        ];

        if (calendars.size() != 1) {
            throw new ConfigurationException(
                'Configure exactly one active matching scheduling calendar.'
            );
        }

        cachedCalendar = calendars[0];
        return cachedCalendar;
    }

    public static Date calendarToday() {
        BusinessHours calendar = getCalendar();

        return Date.valueOf(
            System.now().format('yyyy-MM-dd', calendar.TimeZoneSidKey)
        );
    }

    public static Boolean isWorkingDate(Date candidateDate) {
        if (candidateDate == null) {
            return false;
        }

        if (workingDateCache.containsKey(candidateDate)) {
            return workingDateCache.get(candidateDate);
        }

        BusinessHours calendar = getCalendar();
        Datetime dayStart = localMidnight(
            candidateDate, calendar.TimeZoneSidKey
        );
        Datetime nextDayStart = localMidnight(
            candidateDate.addDays(1), calendar.TimeZoneSidKey
        );

        Long openMilliseconds = BusinessHours.diff(
            String.valueOf(calendar.Id),
            dayStart,
            nextDayStart
        );

        Boolean working = openMilliseconds != null
            && openMilliseconds > 0;

        workingDateCache.put(candidateDate, working);
        return working;
    }

    public static List<Date> workingDates(
        Date startDate,
        Integer calendarDays
    ) {
        List<Date> dates = new List<Date>();

        if (startDate == null || calendarDays == null || calendarDays <= 0) {
            return dates;
        }

        // Load once before the loop. Date checks use the cached calendar.
        getCalendar();

        for (Integer offset = 0; offset < calendarDays; offset++) {
            Date candidate = startDate.addDays(offset);

            if (isWorkingDate(candidate)) {
                dates.add(candidate);
            }
        }

        return dates;
    }

    private static Datetime localMidnight(
        Date localDate,
        String timeZoneId
    ) {
        TimeZone zone = TimeZone.getTimeZone(timeZoneId);
        Datetime wallClock = Datetime.newInstanceGMT(
            localDate,
            Time.newInstance(0, 0, 0, 0)
        );

        Datetime instant = wallClock.addSeconds(
            -zone.getOffset(wallClock) / 1000
        );

        // Recalculate the offset at the actual instant for DST boundaries.
        return wallClock.addSeconds(
            -zone.getOffset(instant) / 1000
        );
    }
}
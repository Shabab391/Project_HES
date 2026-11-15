public with sharing class CaseCapacityPlanner {
    public class PlanningException extends Exception {}

    public class Allocation {
        public Date plannedDate;
        public Decimal hours;

        public Allocation(Date plannedDate, Decimal hours) {
            this.plannedDate = plannedDate;
            this.hours = hours;
        }
    }

    public class Plan {
        public List<Allocation> allocations = new List<Allocation>();
        public Decimal remainingHours = 0;
        public Boolean fullyAllocated = false;
    }

    public static Plan allocate(
        Decimal outstandingHours,
        Decimal dailyCapacity,
        List<Date> workingDates,
        Map<Date, Decimal> reservedHoursByDate
    ) {
        if (outstandingHours == null || outstandingHours < 0) {
            throw new PlanningException(
                'Outstanding hours must be zero or greater.'
            );
        }

        if (dailyCapacity == null || dailyCapacity <= 0) {
            throw new PlanningException(
                'Daily capacity must be greater than zero.'
            );
        }

        if (workingDates == null || reservedHoursByDate == null) {
            throw new PlanningException(
                'Working dates and reserved capacity are required.'
            );
        }

        Plan result = new Plan();
        result.remainingHours = outstandingHours;

        // Sort and remove duplicates without changing the caller's list.
        Set<Date> uniqueDates = new Set<Date>();
        for (Date candidate : workingDates) {
            if (candidate != null) {
                uniqueDates.add(candidate);
            }
        }

        List<Date> orderedDates = new List<Date>(uniqueDates);
        orderedDates.sort();

        for (Date candidate : orderedDates) {
            if (result.remainingHours <= 0) {
                break;
            }

            Decimal reserved = reservedHoursByDate.get(candidate);
            if (reserved == null) {
                reserved = 0;
            }

            if (reserved < 0) {
                throw new PlanningException(
                    'Reserved hours cannot be negative.'
                );
            }

            Decimal available = dailyCapacity - reserved;

            if (available <= 0) {
                continue;
            }

            Decimal allocated = available < result.remainingHours
                ? available
                : result.remainingHours;

            result.allocations.add(
                new Allocation(candidate, allocated)
            );

            // Later Cases use the updated reservations in this same map.
            reservedHoursByDate.put(candidate, reserved + allocated);
            result.remainingHours -= allocated;
        }

        result.fullyAllocated = result.remainingHours == 0;
        return result;
    }
}
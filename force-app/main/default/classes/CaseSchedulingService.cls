public with sharing class CaseSchedulingService {
    public class SchedulingException extends Exception {}

    private static Boolean running = false;
    private static final Integer HORIZON_DAYS = 60;

    public class MaintenanceRequest {
        @InvocableVariable(
            label='Case ID'
            description='Case to check for stale planned work.'
            required=true
        )
        public Id caseId;

        public MaintenanceRequest() {}
    }

    public static Boolean isExecuting() {
        return running;
    }

    public static void scheduleFromTrigger(Set<Id> caseIds) {
        if (running || caseIds == null || caseIds.isEmpty()) {
            return;
        }

        if (!Trigger.isExecuting) {
            throw new SchedulingException(
                'This entry point requires a Case trigger.'
            );
        }

        List<Case> accessibleCases = [
            SELECT Id
            FROM Case
            WHERE Id IN :caseIds
            WITH USER_MODE
        ];

        if (accessibleCases.size() != caseIds.size()) {
            throw new SchedulingException(
                'Scheduling requires access to every affected Case.'
            );
        }

        executeScheduling(caseIds);
    }

    @InvocableMethod(
        label='HES Roll Stale Scheduled Work Forward'
        description='Nightly maintenance for open Cases. Replans stale work using the shared scheduling engine. Requires the HES scheduling maintenance permission.'
    )
    public static void rollStaleWorkForward(
        List<MaintenanceRequest> requests
    ) {
        if (!FeatureManagement.checkPermission(
            'HES_Run_Scheduling_Maintenance'
        )) {
            throw new SchedulingException(
                System.Label.HES_Scheduling_Error
            );
        }

        Set<Id> caseIds = new Set<Id>();

        if (requests != null) {
            for (MaintenanceRequest request : requests) {
                if (request != null && request.caseId != null) {
                    caseIds.add(request.caseId);
                }
            }
        }

        if (caseIds.isEmpty() || running) {
            return;
        }

        Savepoint maintenanceSavepoint = Database.setSavepoint();

        try {
            runScheduling(caseIds, true);
        } catch (Exception maintenanceError) {
            Database.rollback(maintenanceSavepoint);

            System.debug(
                LoggingLevel.ERROR,
                'HES maintenance failure: '
                    + maintenanceError.getTypeName()
                    + ': ' + maintenanceError.getMessage()
            );

            throw new SchedulingException(
                System.Label.HES_Scheduling_Error
            );
        }
    }

    @TestVisible
    private static void executeScheduling(Set<Id> caseIds) {
        runScheduling(caseIds, false);
    }

    private static void runScheduling(
        Set<Id> caseIds,
        Boolean nightly
    ) {
        if (running || caseIds == null || caseIds.isEmpty()) {
            return;
        }

        running = true;

        try {
            Date today = CaseSchedulingCalendar.calendarToday();
            SchedulingStorage storage = new SchedulingStorage();

            Set<Id> selectedIds = nightly
                ? storage.findStaleCases(caseIds, today)
                : caseIds;

            if (selectedIds.isEmpty()) {
                return;
            }

            List<Date> workingDates =
                CaseSchedulingCalendar.workingDates(
                    today, HORIZON_DAYS
                );

            storage.replan(
                selectedIds, today, workingDates, nightly
            );
        } finally {
            running = false;
        }
    }

    private static String capacityKey(
        Id engineerId,
        Date workDate
    ) {
        return String.valueOf(engineerId)
            + ':' + String.valueOf(workDate);
    }

    /*
     * Private elevated automation boundary.
     * Reads complete bookings and maintains scheduling records.
     * It is not exposed as an agent, REST, or UI action.
     */
    private without sharing class SchedulingStorage {
        public Set<Id> findStaleCases(
            Set<Id> candidateIds,
            Date today
        ) {
            List<AggregateResult> staleCases = [
                SELECT Case__c caseId
                FROM Work_Segment__c
                WHERE Case__c IN :candidateIds
                    AND Case__r.IsClosed = false
                    AND Case__r.Is_Junk__c = false
                    AND Capacity__r.Capacity_Date__c < :today
                WITH SYSTEM_MODE
                GROUP BY Case__c
            ];

            Set<Id> ids = new Set<Id>();

            for (AggregateResult row : staleCases) {
                ids.add((Id) row.get('caseId'));
            }

            return ids;
        }

        public void replan(
            Set<Id> caseIds,
            Date today,
            List<Date> workingDates,
            Boolean nightly
        ) {
            Date horizonEnd = today.addDays(HORIZON_DAYS - 1);

            List<Case> casesToPlan = [
                SELECT Id, OwnerId, IsClosed, Is_Junk__c,
                       Estimated_Effort_Hours__c
                FROM Case
                WHERE Id IN :caseIds
                WITH SYSTEM_MODE
                ORDER BY Id
            ];

            Set<Id> engineerIds = new Set<Id>();
            Set<Id> openCaseIds = new Set<Id>();

            for (Case item : casesToPlan) {
                if (!item.IsClosed && !item.Is_Junk__c) {
                    openCaseIds.add(item.Id);

                    if (item.OwnerId.getSObjectType()
                        == User.SObjectType) {
                        engineerIds.add(item.OwnerId);
                    }
                }
            }

            List<User> engineerRecords = [
                SELECT Id, IsActive, Scheduled_Engineer__c,
                       Working_Duration_Hours__c
                FROM User
                WHERE Id IN :engineerIds
                WITH SYSTEM_MODE
            ];

            Map<Id, User> engineers =
                new Map<Id, User>(engineerRecords);

            List<Work_Segment__c> existingCaseSegments = [
                SELECT Id, Case__c, Planned_Hours__c,
                       Capacity__c, Capacity__r.Capacity_Date__c
                FROM Work_Segment__c
                WHERE Case__c IN :caseIds
                WITH SYSTEM_MODE
            ];

            Map<Id, Decimal> historicalHours =
                new Map<Id, Decimal>();
            Map<Id, Date> plannedStarts = new Map<Id, Date>();
            Map<Id, Date> plannedFinishes = new Map<Id, Date>();

            Set<Id> removedSegmentIds = new Set<Id>();
            List<Work_Segment__c> segmentsToDelete =
                new List<Work_Segment__c>();

            for (Work_Segment__c segment : existingCaseSegments) {
                if (!openCaseIds.contains(segment.Case__c)) {
                    continue;
                }

                Date segmentDate =
                    segment.Capacity__r.Capacity_Date__c;

                if (segmentDate == null) {
                    throw new SchedulingException(
                        'A Work Segment has no Capacity Date.'
                    );
                }

                Boolean replaceSegment =
                    segmentDate > today
                    || (nightly && segmentDate < today);

                if (replaceSegment) {
                    segmentsToDelete.add(segment);
                    removedSegmentIds.add(segment.Id);
                } else {
                    Decimal hours =
                        segment.Planned_Hours__c == null
                        ? 0 : segment.Planned_Hours__c;

                    if (hours < 0) {
                        throw new SchedulingException(
                            'A historical segment has negative hours.'
                        );
                    }

                    Decimal previous =
                        historicalHours.get(segment.Case__c);

                    historicalHours.put(
                        segment.Case__c,
                        (previous == null ? 0 : previous) + hours
                    );

                    Date firstDate =
                        plannedStarts.get(segment.Case__c);
                    Date lastDate =
                        plannedFinishes.get(segment.Case__c);

                    if (firstDate == null || segmentDate < firstDate) {
                        plannedStarts.put(
                            segment.Case__c, segmentDate
                        );
                    }

                    if (lastDate == null || segmentDate > lastDate) {
                        plannedFinishes.put(
                            segment.Case__c, segmentDate
                        );
                    }
                }
            }

            List<Capacity__c> existingCapacities = [
                SELECT Id, Engineer__c, Capacity_Date__c
                FROM Capacity__c
                WHERE Engineer__c IN :engineerIds
                    AND Capacity_Date__c >= :today
                    AND Capacity_Date__c <= :horizonEnd
                WITH SYSTEM_MODE
                FOR UPDATE
            ];

            Map<String, Capacity__c> capacitiesByKey =
                new Map<String, Capacity__c>();

            for (Capacity__c capacity : existingCapacities) {
                String key = capacityKey(
                    capacity.Engineer__c, capacity.Capacity_Date__c
                );

                if (capacitiesByKey.containsKey(key)) {
                    throw new SchedulingException(
                        'Duplicate Capacity records exist '
                        + 'for an engineer/date.'
                    );
                }

                capacitiesByKey.put(key, capacity);
            }

            List<Work_Segment__c> bookings = [
                SELECT Id, Planned_Hours__c,
                       Capacity__r.Engineer__c,
                       Capacity__r.Capacity_Date__c
                FROM Work_Segment__c
                WHERE Capacity__r.Engineer__c IN :engineerIds
                    AND Capacity__r.Capacity_Date__c >= :today
                    AND Capacity__r.Capacity_Date__c <= :horizonEnd
                WITH SYSTEM_MODE
            ];

            Map<Id, Map<Date, Decimal>> reservations =
                new Map<Id, Map<Date, Decimal>>();

            for (Id engineerId : engineerIds) {
                reservations.put(
                    engineerId, new Map<Date, Decimal>()
                );
            }

            for (Work_Segment__c booking : bookings) {
                if (removedSegmentIds.contains(booking.Id)) {
                    continue;
                }

                Decimal hours = booking.Planned_Hours__c == null
                    ? 0 : booking.Planned_Hours__c;

                if (hours < 0) {
                    throw new SchedulingException(
                        'A booking contains negative planned hours.'
                    );
                }

                Map<Date, Decimal> daily = reservations.get(
                    booking.Capacity__r.Engineer__c
                );
                Date bookedDate =
                    booking.Capacity__r.Capacity_Date__c;
                Decimal previous = daily.get(bookedDate);

                daily.put(
                    bookedDate,
                    (previous == null ? 0 : previous) + hours
                );
            }

            Map<Id, CaseCapacityPlanner.Plan> plans =
                new Map<Id, CaseCapacityPlanner.Plan>();
            List<Case> caseUpdates = new List<Case>();
            List<Capacity__c> capacitiesToInsert =
                new List<Capacity__c>();

            for (Case item : casesToPlan) {
                if (!openCaseIds.contains(item.Id)) {
                    continue;
                }

                User engineer = engineers.get(item.OwnerId);
                Decimal history = historicalHours.get(item.Id);
                history = history == null ? 0 : history;

                Case change = new Case(
                    Id = item.Id,
                    Scheduling_Status__c = 'Unscheduled',
                    Needs_Replanning__c = true,
                    Planned_Start_Date__c =
                        plannedStarts.get(item.Id),
                    Planned_Finish_Date__c =
                        plannedFinishes.get(item.Id)
                );

                Boolean eligible =
                    engineer != null
                    && engineer.IsActive
                    && engineer.Scheduled_Engineer__c
                    && engineer.Working_Duration_Hours__c != null
                    && engineer.Working_Duration_Hours__c > 0
                    && item.Estimated_Effort_Hours__c != null
                    && item.Estimated_Effort_Hours__c > 0;

                if (!eligible) {
                    caseUpdates.add(change);
                    continue;
                }

                Decimal outstanding =
                    item.Estimated_Effort_Hours__c - history;

                if (outstanding < 0) {
                    change.Scheduling_Status__c = 'Unplaceable';
                    caseUpdates.add(change);
                    continue;
                }

                CaseCapacityPlanner.Plan plan =
                    CaseCapacityPlanner.allocate(
                        outstanding,
                        engineer.Working_Duration_Hours__c,
                        workingDates,
                        reservations.get(engineer.Id)
                    );

                plans.put(item.Id, plan);

                for (CaseCapacityPlanner.Allocation allocation :
                    plan.allocations) {
                    String key = capacityKey(
                        engineer.Id, allocation.plannedDate
                    );

                    if (!capacitiesByKey.containsKey(key)) {
                        Capacity__c capacity = new Capacity__c(
                            Engineer__c = engineer.Id,
                            Capacity_Date__c =
                                allocation.plannedDate,
                            Engineer_Date_Key__c = key
                        );
                        capacitiesByKey.put(key, capacity);
                        capacitiesToInsert.add(capacity);
                    }

                    if (change.Planned_Start_Date__c == null
                        || allocation.plannedDate
                            < change.Planned_Start_Date__c) {
                        change.Planned_Start_Date__c =
                            allocation.plannedDate;
                    }

                    if (change.Planned_Finish_Date__c == null
                        || allocation.plannedDate
                            > change.Planned_Finish_Date__c) {
                        change.Planned_Finish_Date__c =
                            allocation.plannedDate;
                    }
                }

                change.Scheduling_Status__c = plan.fullyAllocated
                    ? 'Scheduled' : 'Unplaceable';

                // Nightly processing deliberately leaves a review flag.
                change.Needs_Replanning__c =
                    nightly || !plan.fullyAllocated;

                caseUpdates.add(change);
            }

            Integer newSegmentCount = 0;
            for (CaseCapacityPlanner.Plan plan : plans.values()) {
                newSegmentCount += plan.allocations.size();
            }

            Integer requiredRows =
                segmentsToDelete.size()
                + capacitiesToInsert.size()
                + newSegmentCount
                + caseUpdates.size();

            if (Limits.getDmlRows() + requiredRows
                > Limits.getLimitDmlRows()) {
                throw new SchedulingException(
                    'This scheduling request exceeds '
                    + 'the transaction row limit.'
                );
            }

            if (!segmentsToDelete.isEmpty()) {
                delete as system segmentsToDelete;
            }

            if (!capacitiesToInsert.isEmpty()) {
                insert as system capacitiesToInsert;
            }

            List<Work_Segment__c> segmentsToInsert =
                new List<Work_Segment__c>();

            for (Case item : casesToPlan) {
                CaseCapacityPlanner.Plan plan = plans.get(item.Id);

                if (plan == null) {
                    continue;
                }

                for (CaseCapacityPlanner.Allocation allocation :
                    plan.allocations) {
                    Capacity__c capacity = capacitiesByKey.get(
                        capacityKey(
                            item.OwnerId, allocation.plannedDate
                        )
                    );

                    segmentsToInsert.add(new Work_Segment__c(
                        Case__c = item.Id,
                        Capacity__c = capacity.Id,
                        Planned_Hours__c = allocation.hours
                    ));
                }
            }

            if (!segmentsToInsert.isEmpty()) {
                insert as system segmentsToInsert;
            }

            if (!caseUpdates.isEmpty()) {
                update as system caseUpdates;
            }
        }
    }
}
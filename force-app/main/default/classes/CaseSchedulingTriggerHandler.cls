public with sharing class CaseSchedulingTriggerHandler {
    public static void afterUpdate(
        List<Case> updatedCases,
        Map<Id, Case> previousCases
    ) {
        if (CaseSchedulingService.isExecuting()) {
            return;
        }

        Schema.RecordTypeInfo technicalType =
            Schema.SObjectType.Case
                .getRecordTypeInfosByDeveloperName()
                .get('Technical');

        if (technicalType == null) {
            return;
        }

        Id technicalRecordTypeId = technicalType.getRecordTypeId();
        Set<Id> casesToSchedule = new Set<Id>();

        for (Case currentCase : updatedCases) {
            Case previousCase = previousCases.get(currentCase.Id);

            if (previousCase == null
                || currentCase.RecordTypeId != technicalRecordTypeId
                || currentCase.IsClosed
                || currentCase.Is_Junk__c) {
                continue;
            }

            // Reopening alone must not initiate scheduling.
            if (previousCase.IsClosed) {
                continue;
            }

            Boolean nowOwnedByUser =
                currentCase.OwnerId.getSObjectType() == User.SObjectType;

            if (!nowOwnedByUser) {
                continue;
            }

            Boolean ownerChanged =
                currentCase.OwnerId != previousCase.OwnerId;

            Boolean effortChanged =
                currentCase.Estimated_Effort_Hours__c
                    != previousCase.Estimated_Effort_Hours__c;

            Boolean hasSchedulingState =
                previousCase.Scheduling_Status__c == 'Scheduled'
                || previousCase.Scheduling_Status__c == 'Unplaceable'
                || previousCase.Needs_Replanning__c == true;

            if (ownerChanged || (effortChanged && hasSchedulingState)) {
                casesToSchedule.add(currentCase.Id);
            }
        }

        if (casesToSchedule.isEmpty()) {
            return;
        }

        Savepoint schedulingSavepoint = Database.setSavepoint();

        try {
            CaseSchedulingService.scheduleFromTrigger(casesToSchedule);
        } catch (Exception schedulingError) {
            Database.rollback(schedulingSavepoint);

            // Internal diagnostic; never expose the exception to users.
            System.debug(
                LoggingLevel.ERROR,
                'HES scheduling failure: '
                    + schedulingError.getTypeName()
                    + ': '
                    + schedulingError.getMessage()
            );

            for (Case currentCase : updatedCases) {
                if (casesToSchedule.contains(currentCase.Id)) {
                    currentCase.addError(
                        System.Label.HES_Scheduling_Error
                    );
                }
            }
        }
    }
}
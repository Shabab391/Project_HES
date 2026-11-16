@IsTest
private class CaseSchedulingLifecycleTest {
    @TestSetup
    static void setupData() {
        String token = String.valueOf(DateTime.now().getTime());

        User engineer = new User(
            FirstName = 'CAP Lifecycle',
            LastName = 'Test Engineer',
            Alias = 'cleng',
            Email = 'cap-lifecycle@example.invalid',
            Username = 'cl.' + UserInfo.getOrganizationId()
                + '.' + token + '@example.invalid',
            CommunityNickname = 'cl' + token,
            ProfileId = UserInfo.getProfileId(),
            TimeZoneSidKey = 'Europe/Amsterdam',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            Scheduled_Engineer__c = true,
            Working_Duration_Hours__c = 8
        );

        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert as system engineer;
        }
    }

    private static Case createTechnicalCase() {
        User engineer = [
            SELECT Id
            FROM User
            WHERE Alias = 'cleng'
                AND LastName = 'Test Engineer'
            LIMIT 1
        ];

        Id technicalTypeId = Schema.SObjectType.Case
            .getRecordTypeInfosByDeveloperName()
            .get('Technical')
            .getRecordTypeId();

        Case item = new Case(
            Subject = 'CAP closure and reopening integration test',
            Description = 'Temporary service lifecycle test.',
            RecordTypeId = technicalTypeId,
            Status = 'New',
            Origin = 'Phone',
            Type = 'Equipment Fault',
            OwnerId = engineer.Id,
            Estimated_Effort_Hours__c = 11
        );

        insert as system item;
        return item;
    }

    private static List<Work_Segment__c> segments(Id caseId) {
        return [
            SELECT Id, Planned_Hours__c,
                   Capacity__r.Capacity_Date__c
            FROM Work_Segment__c
            WHERE Case__c = :caseId
            ORDER BY Capacity__r.Capacity_Date__c
        ];
    }

    private static String closedStatus() {
        return [
            SELECT MasterLabel
            FROM CaseStatus
            WHERE IsClosed = true
            ORDER BY SortOrder
            LIMIT 1
        ].MasterLabel;
    }

    private static String closureReason() {
        for (Schema.PicklistEntry entry :
            Case.Closure_Reason__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                return entry.getValue();
            }
        }

        System.assert(false, 'An active Closure Reason is required.');
        return null;
    }

    private static void closeCase(Id caseId) {
        Case change = new Case(
            Id = caseId,
            Status = closedStatus(),
            Closure_Reason__c = closureReason()
        );
        update as system change;
    }

    @IsTest
    static void closureKeepsHistoryAndDeletesOnlyFutureWork() {
        Case item = createTechnicalCase();
        Date today = CaseSchedulingCalendar.calendarToday();

        Test.startTest();

        CaseSchedulingService.executeScheduling(
            new Set<Id>{ item.Id }
        );

        Map<Id, Decimal> expectedHistory = new Map<Id, Decimal>();
        Set<Id> expectedFutureDeletions = new Set<Id>();

        List<Work_Segment__c> originalSegments = segments(item.Id);
        System.assertEquals(2, originalSegments.size());

        for (Work_Segment__c segment : originalSegments) {
            if (segment.Capacity__r.Capacity_Date__c <= today) {
                expectedHistory.put(
                    segment.Id, segment.Planned_Hours__c
                );
            } else {
                expectedFutureDeletions.add(segment.Id);
            }
        }

        closeCase(item.Id);

        Test.stopTest();

        List<Work_Segment__c> remaining = segments(item.Id);
        Set<Id> remainingIds = new Set<Id>();
        Decimal remainingHours = 0;
        Decimal expectedHours = 0;

        for (Decimal hours : expectedHistory.values()) {
            expectedHours += hours;
        }

        for (Work_Segment__c segment : remaining) {
            remainingIds.add(segment.Id);
            remainingHours += segment.Planned_Hours__c;

            System.assert(
                segment.Capacity__r.Capacity_Date__c <= today,
                'A closed Case must have no future segments.'
            );
            System.assertEquals(
                expectedHistory.get(segment.Id),
                segment.Planned_Hours__c,
                'Retained historical hours must not change.'
            );
            System.assert(
                !expectedFutureDeletions.contains(segment.Id)
            );
        }

        System.assertEquals(
            expectedHistory.keySet(), remainingIds,
            'Keep exactly the original historical records.'
        );
        System.assertEquals(expectedHours, remainingHours);

        Case saved = [
            SELECT IsClosed, Total_Planned_Hours__c
            FROM Case
            WHERE Id = :item.Id
        ];

        System.assertEquals(true, saved.IsClosed);
        System.assertEquals(
            expectedHours, saved.Total_Planned_Hours__c
        );
    }

    @IsTest
    static void reopeningFlagsReplanningWithoutCreatingSegments() {
        Case item = createTechnicalCase();

        CaseSchedulingService.executeScheduling(
            new Set<Id>{ item.Id }
        );
        closeCase(item.Id);

        Map<Id, Decimal> recordsBeforeReopening =
            new Map<Id, Decimal>();

        for (Work_Segment__c segment : segments(item.Id)) {
            recordsBeforeReopening.put(
                segment.Id, segment.Planned_Hours__c
            );
        }

        Test.startTest();

        Case reopen = new Case(
            Id = item.Id,
            Status = 'Working'
        );
        update as system reopen;

        Test.stopTest();

        Map<Id, Decimal> recordsAfterReopening =
            new Map<Id, Decimal>();

        for (Work_Segment__c segment : segments(item.Id)) {
            recordsAfterReopening.put(
                segment.Id, segment.Planned_Hours__c
            );
        }

        System.assertEquals(
            recordsBeforeReopening,
            recordsAfterReopening,
            'Reopening alone must not rebuild the schedule.'
        );

        Case saved = [
            SELECT IsClosed, Scheduling_Status__c,
                   Needs_Replanning__c
            FROM Case
            WHERE Id = :item.Id
        ];

        System.assertEquals(false, saved.IsClosed);
        System.assertEquals(
            'Unscheduled', saved.Scheduling_Status__c
        );
        System.assertEquals(true, saved.Needs_Replanning__c);
    }
}
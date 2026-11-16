@IsTest
private class CaseSchedulingServiceTest {
    @TestSetup
    static void setupData() {
        String token = UserInfo.getOrganizationId()
            + '.' + DateTime.now().getTime();

        List<User> engineers = new List<User>();

        for (Integer i = 0; i < 2; i++) {
            engineers.add(new User(
                FirstName = 'CAP',
                LastName = 'Test Engineer',
                Alias = i == 0 ? 'capeng' : 'capeng2',
                Email = 'cap-engineer@example.invalid',
                Username = 'cap.' + token + '.' + i
                    + '@example.invalid',
                CommunityNickname = 'cap' + DateTime.now().getTime()
                    + String.valueOf(i),
                ProfileId = UserInfo.getProfileId(),
                TimeZoneSidKey = 'Europe/Amsterdam',
                LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'en_US',
                Scheduled_Engineer__c = true,
                Working_Duration_Hours__c = i == 0 ? 8 : 6
            ));
        }

        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert as system engineers;

            CustomPermission assignPermission = [
                SELECT Id
                FROM CustomPermission
                WHERE DeveloperName = 'HES_Assign_Cases'
                LIMIT 1
            ];

            PermissionSet testPermissions = new PermissionSet(
                Name = 'CAP_Test_Assignment',
                Label = 'CAP Test Assignment'
            );
            insert as system testPermissions;

            SetupEntityAccess permissionGrant = new SetupEntityAccess(
                ParentId = testPermissions.Id,
                SetupEntityId = assignPermission.Id
            );
            insert as system permissionGrant;

            PermissionSetAssignment actorAssignment =
                new PermissionSetAssignment(
                    AssigneeId = UserInfo.getUserId(),
                    PermissionSetId = testPermissions.Id
                );
            insert as system actorAssignment;
        }
    }

    private static User getEngineer() {
        return getEngineerByAlias('capeng');
    }

    private static User getEngineerByAlias(String engineerAlias) {
        return [
            SELECT Id, Scheduled_Engineer__c,
                   Working_Duration_Hours__c
            FROM User
            WHERE Alias = :engineerAlias
                AND LastName = 'Test Engineer'
            LIMIT 1
        ];
    }

    private static Id technicalTypeId() {
        return Schema.SObjectType.Case
            .getRecordTypeInfosByDeveloperName()
            .get('Technical')
            .getRecordTypeId();
    }

    private static Case createCase(Id ownerId, Decimal hours) {
        Case item = new Case(
            Subject = 'CAP automated scheduling test',
            Description = 'Temporary scheduling test data.',
            RecordTypeId = technicalTypeId(),
            Status = 'New',
            Origin = 'Phone',
            Type = 'Equipment Fault',
            OwnerId = ownerId,
            Estimated_Effort_Hours__c = hours
        );
        insert as system item;
        return item;
    }

    private static List<Work_Segment__c> segments(Id caseId) {
        return [
            SELECT Id, Planned_Hours__c,
                   Capacity__r.Capacity_Date__c,
                   Capacity__r.Engineer__c
            FROM Work_Segment__c
            WHERE Case__c = :caseId
            ORDER BY Capacity__r.Capacity_Date__c
        ];
    }

    private static Case readCase(Id caseId) {
        return [
            SELECT Scheduling_Status__c, Total_Planned_Hours__c,
                   Planned_Start_Date__c, Planned_Finish_Date__c
            FROM Case
            WHERE Id = :caseId
        ];
    }

    private static Set<Id> segmentIds(Id caseId) {
        Set<Id> ids = new Set<Id>();
        for (Work_Segment__c segment : segments(caseId)) {
            ids.add(segment.Id);
        }
        return ids;
    }

    private static Case createQueuedTechnicalCase(Decimal hours) {
        Group queue = new Group(
            Name = 'CAP Test Queue',
            DeveloperName = 'CAP_Test_Queue',
            Type = 'Queue'
        );

        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert as system queue;

            QueueSobject queueObject = new QueueSobject(
                QueueId = queue.Id,
                SobjectType = 'Case'
            );
            insert as system queueObject;
        }

        return createCase(queue.Id, hours);
    }

    @IsTest
    static void fillsAndSpillsElevenHours() {
        User engineer = getEngineer();
        Case item = createCase(engineer.Id, 11);

        List<Date> workDates =
            CaseSchedulingCalendar.workingDates(
                CaseSchedulingCalendar.calendarToday(), 60
            );

        System.assert(workDates.size() >= 2);

        Test.startTest();
        CaseSchedulingService.executeScheduling(
            new Set<Id>{ item.Id }
        );
        Test.stopTest();

        List<Work_Segment__c> output = segments(item.Id);
        System.assertEquals(2, output.size());
        System.assertEquals(8, output[0].Planned_Hours__c);
        System.assertEquals(3, output[1].Planned_Hours__c);
        System.assertEquals(
            workDates[0], output[0].Capacity__r.Capacity_Date__c
        );
        System.assertEquals(
            workDates[1], output[1].Capacity__r.Capacity_Date__c
        );

        Case saved = readCase(item.Id);
        System.assertEquals('Scheduled', saved.Scheduling_Status__c);
        System.assertEquals(11, saved.Total_Planned_Hours__c);
        System.assertEquals(workDates[0], saved.Planned_Start_Date__c);
        System.assertEquals(workDates[1], saved.Planned_Finish_Date__c);
    }

    @IsTest
    static void respectsAnotherCasesBooking() {
        User engineer = getEngineer();
        Case existingCase = createCase(engineer.Id, 5);
        Case incomingCase = createCase(engineer.Id, 11);

        List<Date> workDates =
            CaseSchedulingCalendar.workingDates(
                CaseSchedulingCalendar.calendarToday(), 60
            );

        Capacity__c capacity = new Capacity__c(
            Engineer__c = engineer.Id,
            Capacity_Date__c = workDates[0],
            Engineer_Date_Key__c =
                engineer.Id + ':' + String.valueOf(workDates[0])
        );
        insert as system capacity;

        Work_Segment__c existingSegment = new Work_Segment__c(
            Case__c = existingCase.Id,
            Capacity__c = capacity.Id,
            Planned_Hours__c = 5
        );
        insert as system existingSegment;

        Test.startTest();
        CaseSchedulingService.executeScheduling(
            new Set<Id>{ incomingCase.Id }
        );
        Test.stopTest();

        List<Work_Segment__c> output = segments(incomingCase.Id);
        System.assertEquals(2, output.size());
        System.assertEquals(3, output[0].Planned_Hours__c);
        System.assertEquals(8, output[1].Planned_Hours__c);
        System.assertEquals(
            workDates[0], output[0].Capacity__r.Capacity_Date__c
        );
        System.assertEquals(
            workDates[1], output[1].Capacity__r.Capacity_Date__c
        );

        List<Work_Segment__c> preserved = segments(existingCase.Id);
        System.assertEquals(1, preserved.size());
        System.assertEquals(existingSegment.Id, preserved[0].Id);
        System.assertEquals(5, preserved[0].Planned_Hours__c);
    }

    @IsTest
    static void skipsUnscheduledEngineer() {
        User engineer = getEngineer();
        engineer.Scheduled_Engineer__c = false;

        System.runAs(new User(Id = UserInfo.getUserId())) {
            update as system engineer;
        }

        Case item = createCase(engineer.Id, 11);

        Test.startTest();
        CaseSchedulingService.executeScheduling(
            new Set<Id>{ item.Id }
        );
        Test.stopTest();

        System.assertEquals(0, segments(item.Id).size());
        System.assertEquals(
            'Unscheduled', readCase(item.Id).Scheduling_Status__c
        );
    }

    @IsTest
    static void retainsPartialPlanWithinHorizon() {
        Case item = createCase(getEngineer().Id, 600);
        Date today = CaseSchedulingCalendar.calendarToday();
        List<Date> workDates =
            CaseSchedulingCalendar.workingDates(today, 60);

        Test.startTest();
        CaseSchedulingService.executeScheduling(
            new Set<Id>{ item.Id }
        );
        Test.stopTest();

        List<Work_Segment__c> output = segments(item.Id);
        Decimal total = 0;

        for (Work_Segment__c segment : output) {
            total += segment.Planned_Hours__c;
            System.assert(
                segment.Capacity__r.Capacity_Date__c >= today
            );
            System.assert(
                segment.Capacity__r.Capacity_Date__c
                    <= today.addDays(59)
            );
        }

        System.assertEquals(workDates.size(), output.size());
        System.assertEquals(workDates.size() * 8, total);
        System.assert(total < 600);

        Case saved = readCase(item.Id);
        System.assertEquals('Unplaceable', saved.Scheduling_Status__c);
        System.assertEquals(total, saved.Total_Planned_Hours__c);
    }

    @IsTest
    static void queueAssignmentTriggersScheduling() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            System.assert(
                FeatureManagement.checkPermission('HES_Assign_Cases')
            );

            Case item = createQueuedTechnicalCase(11);
            System.assertEquals(0, segments(item.Id).size());

            Test.startTest();
            item.OwnerId = getEngineer().Id;
            update as system item;
            Test.stopTest();

            Case saved = readCase(item.Id);
            System.assertEquals(
                'Scheduled', saved.Scheduling_Status__c
            );
            System.assertEquals(11, saved.Total_Planned_Hours__c);
            System.assertEquals(2, segments(item.Id).size());
        }
    }

    @IsTest
    static void unrelatedEditDoesNotRebuildSchedule() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            System.assert(
                FeatureManagement.checkPermission('HES_Assign_Cases')
            );

            Case item = createQueuedTechnicalCase(11);
            item.OwnerId = getEngineer().Id;
            update as system item;

            Set<Id> originalIds = segmentIds(item.Id);
            System.assertEquals(2, originalIds.size());

            Test.startTest();
            item.Subject = 'Corrected subject only';
            update as system item;
            Test.stopTest();

            System.assertEquals(
                originalIds, segmentIds(item.Id),
                'An unrelated edit must preserve the exact segments.'
            );
        }
    }

    @IsTest
    static void effortChangesExtendAndShortenSchedule() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            System.assert(
                FeatureManagement.checkPermission('HES_Assign_Cases')
            );

            Case item = createQueuedTechnicalCase(11);
            item.OwnerId = getEngineer().Id;
            update as system item;

            Test.startTest();

            item.Estimated_Effort_Hours__c = 17;
            update as system item;

            Case increased = readCase(item.Id);
            System.assertEquals(
                'Scheduled', increased.Scheduling_Status__c
            );
            System.assertEquals(17, increased.Total_Planned_Hours__c);

            item.Estimated_Effort_Hours__c = 9;
            update as system item;

            Test.stopTest();

            Case reduced = readCase(item.Id);
            System.assertEquals(
                'Scheduled', reduced.Scheduling_Status__c
            );
            System.assertEquals(9, reduced.Total_Planned_Hours__c);
        }
    }

    @IsTest
    static void shorterWorkingDayAllocatesSixThenFive() {
        User engineer = getEngineerByAlias('capeng2');
        Case item = createCase(engineer.Id, 11);

        List<Date> workDates =
            CaseSchedulingCalendar.workingDates(
                CaseSchedulingCalendar.calendarToday(), 60
            );

        Test.startTest();
        CaseSchedulingService.executeScheduling(
            new Set<Id>{ item.Id }
        );
        Test.stopTest();

        List<Work_Segment__c> output = segments(item.Id);
        System.assertEquals(2, output.size());
        System.assertEquals(6, output[0].Planned_Hours__c);
        System.assertEquals(5, output[1].Planned_Hours__c);
        System.assertEquals(
            workDates[0], output[0].Capacity__r.Capacity_Date__c
        );
        System.assertEquals(
            workDates[1], output[1].Capacity__r.Capacity_Date__c
        );
        System.assertEquals(
            11, readCase(item.Id).Total_Planned_Hours__c
        );
    }

    @IsTest
    static void reassignmentPreservesHistoryAndOtherCases() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            System.assert(
                FeatureManagement.checkPermission('HES_Assign_Cases')
            );

            User firstEngineer = getEngineer();
            User secondEngineer = getEngineerByAlias('capeng2');

            Case otherCase = createCase(firstEngineer.Id, 5);
            CaseSchedulingService.executeScheduling(
                new Set<Id>{ otherCase.Id }
            );
            Set<Id> otherOriginalIds = segmentIds(otherCase.Id);

            Case item = createQueuedTechnicalCase(11);
            item.OwnerId = firstEngineer.Id;
            update as system item;

            Date today = CaseSchedulingCalendar.calendarToday();
            Map<Id, Decimal> historicalRecords =
                new Map<Id, Decimal>();
            Decimal historicalTotal = 0;

            for (Work_Segment__c segment : segments(item.Id)) {
                if (segment.Capacity__r.Capacity_Date__c <= today) {
                    historicalRecords.put(
                        segment.Id, segment.Planned_Hours__c
                    );
                    historicalTotal += segment.Planned_Hours__c;
                }
            }

            Test.startTest();
            item.OwnerId = secondEngineer.Id;
            update as system item;
            Test.stopTest();

            Decimal newEngineerHours = 0;
            Set<Id> preservedHistoryIds = new Set<Id>();

            for (Work_Segment__c segment : segments(item.Id)) {
                if (historicalRecords.containsKey(segment.Id)) {
                    preservedHistoryIds.add(segment.Id);
                    System.assertEquals(
                        firstEngineer.Id,
                        segment.Capacity__r.Engineer__c
                    );
                    System.assertEquals(
                        historicalRecords.get(segment.Id),
                        segment.Planned_Hours__c
                    );
                } else {
                    System.assertEquals(
                        secondEngineer.Id,
                        segment.Capacity__r.Engineer__c
                    );
                    System.assert(
                        segment.Capacity__r.Capacity_Date__c >= today
                    );
                    System.assert(segment.Planned_Hours__c <= 6);
                    newEngineerHours += segment.Planned_Hours__c;
                }
            }

            System.assertEquals(
                historicalRecords.keySet(), preservedHistoryIds,
                'Every historical segment must remain unchanged.'
            );
            System.assertEquals(
                11 - historicalTotal, newEngineerHours,
                'Only outstanding hours move to the new engineer.'
            );
            System.assertEquals(
                otherOriginalIds, segmentIds(otherCase.Id),
                'Another Case must remain untouched.'
            );

            Case saved = readCase(item.Id);
            System.assertEquals(
                'Scheduled', saved.Scheduling_Status__c
            );
            System.assertEquals(11, saved.Total_Planned_Hours__c);
        }
    }
}
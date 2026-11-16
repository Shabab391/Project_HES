@IsTest
private class CaseSchedulingNightlyBulkTest {
    @TestSetup
    static void setupData() {
        String token = String.valueOf(DateTime.now().getTime());

        User engineer = new User(
            FirstName = 'CAP Nightly Bulk',
            LastName = 'Test Engineer',
            Alias = 'cnbeng',
            Email = 'cap-nightly@example.invalid',
            Username = 'cnb.' + UserInfo.getOrganizationId()
                + '.' + token + '@example.invalid',
            CommunityNickname = 'cnb' + token,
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

            CustomPermission maintenancePermission = [
                SELECT Id
                FROM CustomPermission
                WHERE DeveloperName = 'HES_Run_Scheduling_Maintenance'
                LIMIT 1
            ];

            PermissionSet testPermissions = new PermissionSet(
                Name = 'CAP_Nightly_Bulk_Test',
                Label = 'CAP Nightly Bulk Test'
            );
            insert as system testPermissions;

            SetupEntityAccess permissionGrant = new SetupEntityAccess(
                ParentId = testPermissions.Id,
                SetupEntityId = maintenancePermission.Id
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

    @IsTest
    static void rollsThreeHundredStaleSegmentsTogether() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            System.assert(
                FeatureManagement.checkPermission(
                    'HES_Run_Scheduling_Maintenance'
                )
            );

            User engineer = [
                SELECT Id
                FROM User
                WHERE Alias = 'cnbeng'
                    AND LastName = 'Test Engineer'
                LIMIT 1
            ];

            Id technicalTypeId = Schema.SObjectType.Case
                .getRecordTypeInfosByDeveloperName()
                .get('Technical')
                .getRecordTypeId();

            Date today = CaseSchedulingCalendar.calendarToday();

            List<Date> workingDates =
                CaseSchedulingCalendar.workingDates(today, 60);

            System.assert(
                workingDates.size() * 8 >= 300,
                'This fixture needs at least 300 available hours '
                    + 'within the configured horizon.'
            );

            List<Case> testCases = new List<Case>();

            for (Integer i = 0; i < 100; i++) {
                testCases.add(new Case(
                    Subject = 'CAP nightly backlog ' + i,
                    Description = 'Temporary stale-work backlog test.',
                    RecordTypeId = technicalTypeId,
                    Status = 'New',
                    Origin = 'Phone',
                    Type = 'Equipment Fault',
                    OwnerId = engineer.Id,
                    Estimated_Effort_Hours__c = 3
                ));
            }
            insert as system testCases;

            Set<Id> caseIds = new Map<Id, Case>(
                testCases
            ).keySet();

            List<Capacity__c> pastCapacities =
                new List<Capacity__c>();

            for (Integer offset = 1; offset <= 3; offset++) {
                Date pastDate = today.addDays(-offset);

                pastCapacities.add(new Capacity__c(
                    Engineer__c = engineer.Id,
                    Capacity_Date__c = pastDate,
                    Engineer_Date_Key__c =
                        engineer.Id + ':' + String.valueOf(pastDate)
                ));
            }
            insert as system pastCapacities;

            List<Work_Segment__c> staleSegments =
                new List<Work_Segment__c>();

            List<CaseSchedulingService.MaintenanceRequest> requests =
                new List<CaseSchedulingService.MaintenanceRequest>();

            for (Case item : testCases) {
                CaseSchedulingService.MaintenanceRequest input =
                    new CaseSchedulingService.MaintenanceRequest();
                input.caseId = item.Id;
                requests.add(input);

                for (Capacity__c pastCapacity : pastCapacities) {
                    staleSegments.add(new Work_Segment__c(
                        Case__c = item.Id,
                        Capacity__c = pastCapacity.Id,
                        Planned_Hours__c = 1
                    ));
                }
            }
            insert as system staleSegments;

            System.assertEquals(300, staleSegments.size());

            Test.startTest();

            // One invocation processes 100 Cases and 300 stale segments.
            CaseSchedulingService.rollStaleWorkForward(requests);

            Test.stopTest();

            List<Case> savedCases = [
                SELECT Id, Scheduling_Status__c,
                       Total_Planned_Hours__c,
                       Needs_Replanning__c,
                       Planned_Start_Date__c,
                       Planned_Finish_Date__c
                FROM Case
                WHERE Id IN :caseIds
            ];

            System.assertEquals(100, savedCases.size());

            Decimal totalPlanned = 0;

            for (Case item : savedCases) {
                System.assertEquals(
                    'Scheduled',
                    item.Scheduling_Status__c
                );
                System.assertEquals(3, item.Total_Planned_Hours__c);
                System.assertEquals(true, item.Needs_Replanning__c);

                System.assertNotEquals(
                    null, item.Planned_Start_Date__c
                );
                System.assertNotEquals(
                    null, item.Planned_Finish_Date__c
                );
                System.assert(item.Planned_Start_Date__c >= today);
                System.assert(
                    item.Planned_Finish_Date__c <= today.addDays(59)
                );

                totalPlanned += item.Total_Planned_Hours__c;
            }

            System.assertEquals(300, totalPlanned);

            Integer staleCount = [
                SELECT COUNT()
                FROM Work_Segment__c
                WHERE Case__c IN :caseIds
                    AND Capacity__r.Capacity_Date__c < :today
            ];

            System.assertEquals(
                0, staleCount,
                'Every stale segment must have been rolled forward.'
            );

            List<AggregateResult> dailyBookings = [
                SELECT Capacity__r.Capacity_Date__c workDate,
                       SUM(Planned_Hours__c) hours
                FROM Work_Segment__c
                WHERE Case__c IN :caseIds
                GROUP BY Capacity__r.Capacity_Date__c
            ];

            for (AggregateResult booking : dailyBookings) {
                Date workDate = (Date) booking.get('workDate');
                Decimal hours = (Decimal) booking.get('hours');

                System.assert(
                    hours > 0 && hours <= 8,
                    'Nightly maintenance must not overbook the engineer.'
                );
                System.assert(
                    CaseSchedulingCalendar.isWorkingDate(workDate)
                );
                System.assert(workDate >= today);
                System.assert(workDate <= today.addDays(59));
            }

            Set<Id> originalSegmentIds =
                new Map<Id, Work_Segment__c>(staleSegments).keySet();

            Integer survivingOriginals = [
                SELECT COUNT()
                FROM Work_Segment__c
                WHERE Id IN :originalSegmentIds
            ];

            System.assertEquals(
                0, survivingOriginals,
                'Original stale records must be removed.'
            );

            Set<Id> originalCapacityIds =
                new Map<Id, Capacity__c>(pastCapacities).keySet();

            Integer preservedCapacities = [
                SELECT COUNT()
                FROM Capacity__c
                WHERE Id IN :originalCapacityIds
            ];

            System.assertEquals(
                3, preservedCapacities,
                'Maintenance removes segments, not Capacity records.'
            );
        }
    }
}
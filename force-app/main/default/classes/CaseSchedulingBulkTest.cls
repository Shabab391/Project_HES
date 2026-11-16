@IsTest
private class CaseSchedulingBulkTest {
    @TestSetup
    static void setupData() {
        String token = UserInfo.getOrganizationId()
            + '.' + DateTime.now().getTime();

        List<User> engineers = new List<User>();

        for (Integer i = 0; i < 20; i++) {
            engineers.add(new User(
                FirstName = 'CAP Bulk',
                LastName = 'Engineer',
                Alias = 'cb' + i,
                Email = 'cap-bulk@example.invalid',
                Username = 'capbulk.' + token + '.' + i
                    + '@example.invalid',
                CommunityNickname = 'cb'
                    + DateTime.now().getTime()
                    + String.valueOf(i),
                ProfileId = UserInfo.getProfileId(),
                TimeZoneSidKey = 'Europe/Amsterdam',
                LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'en_US',
                Scheduled_Engineer__c = true,
                Working_Duration_Hours__c = 8
            ));
        }

        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert as system engineers;

            Group queue = new Group(
                Name = 'CAP Bulk Queue',
                DeveloperName = 'CAP_Bulk_Queue',
                Type = 'Queue'
            );
            insert as system queue;

            QueueSobject queueObject = new QueueSobject(
                QueueId = queue.Id,
                SobjectType = 'Case'
            );
            insert as system queueObject;

            CustomPermission assignPermission = [
                SELECT Id
                FROM CustomPermission
                WHERE DeveloperName = 'HES_Assign_Cases'
                LIMIT 1
            ];

            PermissionSet testPermissions = new PermissionSet(
                Name = 'CAP_Bulk_Test_Assignment',
                Label = 'CAP Bulk Test Assignment'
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

    @IsTest
    static void schedulesTwoHundredCasesWithoutOverbooking() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            System.assert(
                FeatureManagement.checkPermission('HES_Assign_Cases')
            );

            List<User> engineers = [
                SELECT Id
                FROM User
                WHERE FirstName = 'CAP Bulk'
                    AND LastName = 'Engineer'
                ORDER BY Id
            ];
            System.assertEquals(20, engineers.size());

            Group queue = [
                SELECT Id
                FROM Group
                WHERE DeveloperName = 'CAP_Bulk_Queue'
                    AND Type = 'Queue'
                LIMIT 1
            ];

            Id technicalTypeId = Schema.SObjectType.Case
                .getRecordTypeInfosByDeveloperName()
                .get('Technical')
                .getRecordTypeId();

            List<Case> casesToAssign = new List<Case>();

            for (Integer i = 0; i < 200; i++) {
                casesToAssign.add(new Case(
                    Subject = 'CAP bulk assignment ' + i,
                    Description = 'Temporary bulk scheduling test.',
                    RecordTypeId = technicalTypeId,
                    Status = 'New',
                    Origin = 'Phone',
                    Type = 'Equipment Fault',
                    OwnerId = queue.Id,
                    Estimated_Effort_Hours__c = 11
                ));
            }

            insert as system casesToAssign;

            Set<Id> caseIds = new Map<Id, Case>(
                casesToAssign
            ).keySet();

            for (Integer i = 0; i < casesToAssign.size(); i++) {
                casesToAssign[i].OwnerId =
                    engineers[Math.mod(i, 20)].Id;
            }

            Test.startTest();

            // One DML statement assigns all 200 Cases.
            update as system casesToAssign;

            Test.stopTest();

            List<Case> savedCases = [
                SELECT Id, Scheduling_Status__c,
                       Estimated_Effort_Hours__c,
                       Total_Planned_Hours__c,
                       Planned_Start_Date__c,
                       Planned_Finish_Date__c
                FROM Case
                WHERE Id IN :caseIds
            ];

            System.assertEquals(200, savedCases.size());

            Decimal totalPlanned = 0;

            for (Case item : savedCases) {
                System.assertEquals(
                    'Scheduled',
                    item.Scheduling_Status__c,
                    'Every Case should fit within the horizon.'
                );
                System.assertEquals(
                    11,
                    item.Total_Planned_Hours__c,
                    'Each Case must have exactly 11 hours planned.'
                );
                System.assertNotEquals(
                    null, item.Planned_Start_Date__c
                );
                System.assertNotEquals(
                    null, item.Planned_Finish_Date__c
                );

                totalPlanned += item.Total_Planned_Hours__c;
            }

            System.assertEquals(2200, totalPlanned);

            List<AggregateResult> dailyBookings = [
                SELECT Capacity__r.Engineer__c engineer,
                       Capacity__r.Capacity_Date__c workDate,
                       SUM(Planned_Hours__c) hours
                FROM Work_Segment__c
                WHERE Case__c IN :caseIds
                GROUP BY Capacity__r.Engineer__c,
                         Capacity__r.Capacity_Date__c
            ];

            Date today = CaseSchedulingCalendar.calendarToday();

            for (AggregateResult booking : dailyBookings) {
                Decimal hours = (Decimal) booking.get('hours');
                Date workDate = (Date) booking.get('workDate');

                System.assert(
                    hours > 0 && hours <= 8,
                    'An engineer/date must never exceed 8 hours.'
                );
                System.assert(workDate >= today);
                System.assert(workDate <= today.addDays(59));
                System.assert(
                    CaseSchedulingCalendar.isWorkingDate(workDate),
                    'Bookings must fall on configured working dates.'
                );
            }

            List<AggregateResult> engineerTotals = [
                SELECT Capacity__r.Engineer__c engineer,
                       SUM(Planned_Hours__c) hours
                FROM Work_Segment__c
                WHERE Case__c IN :caseIds
                GROUP BY Capacity__r.Engineer__c
            ];

            System.assertEquals(20, engineerTotals.size());

            for (AggregateResult total : engineerTotals) {
                System.assertEquals(
                    110,
                    (Decimal) total.get('hours'),
                    'Each engineer receives ten 11-hour Cases.'
                );
            }
        }
    }
}
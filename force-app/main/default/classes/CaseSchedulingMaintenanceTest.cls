@IsTest
private class CaseSchedulingMaintenanceTest {
    @TestSetup
    static void setupData() {
        String token = String.valueOf(DateTime.now().getTime());

        User engineer = new User(
            FirstName = 'CAP Maintenance',
            LastName = 'Test Engineer',
            Alias = 'cmeng',
            Email = 'cap-maintenance@example.invalid',
            Username = 'cm.' + UserInfo.getOrganizationId()
                + '.' + token + '@example.invalid',
            CommunityNickname = 'cm' + token,
            ProfileId = UserInfo.getProfileId(),
            TimeZoneSidKey = 'Europe/Amsterdam',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            Scheduled_Engineer__c = true,
            Working_Duration_Hours__c = 8
        );

        Profile minimalProfile = [
            SELECT Id
            FROM Profile
            WHERE Name = 'HES Minimum Access'
            LIMIT 1
        ];

        User unauthorizedUser = new User(
            FirstName = 'CAP Maintenance',
            LastName = 'Denied User',
            Alias = 'cmdeny',
            Email = 'cap-denied@example.invalid',
            Username = 'cmdeny.' + UserInfo.getOrganizationId()
                + '.' + token + '@example.invalid',
            CommunityNickname = 'cmd' + token,
            ProfileId = minimalProfile.Id,
            TimeZoneSidKey = 'Europe/Amsterdam',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );

        System.runAs(new User(Id = UserInfo.getUserId())) {
            List<User> testUsers = new List<User>{
                engineer, unauthorizedUser
            };
            insert as system testUsers;

            CustomPermission maintenancePermission = [
                SELECT Id
                FROM CustomPermission
                WHERE DeveloperName = 'HES_Run_Scheduling_Maintenance'
                LIMIT 1
            ];

            PermissionSet testPermissions = new PermissionSet(
                Name = 'CAP_Maintenance_Test',
                Label = 'CAP Maintenance Test'
            );
            insert as system testPermissions;

            SetupEntityAccess grant = new SetupEntityAccess(
                ParentId = testPermissions.Id,
                SetupEntityId = maintenancePermission.Id
            );
            insert as system grant;

            PermissionSetAssignment assignment =
                new PermissionSetAssignment(
                    AssigneeId = UserInfo.getUserId(),
                    PermissionSetId = testPermissions.Id
                );
            insert as system assignment;
        }
    }

    private static User getEngineer() {
        return [
            SELECT Id
            FROM User
            WHERE Alias = 'cmeng'
                AND LastName = 'Test Engineer'
            LIMIT 1
        ];
    }

    private static Case createCase(Decimal hours) {
        Case item = new Case(
            Subject = 'CAP nightly maintenance test',
            Description = 'Temporary nightly maintenance test.',
            Status = 'New',
            Origin = 'Phone',
            Type = 'Equipment Fault',
            OwnerId = getEngineer().Id,
            Estimated_Effort_Hours__c = hours
        );
        insert as system item;
        return item;
    }

    private static Capacity__c capacity(Id engineerId, Date workDate) {
        return new Capacity__c(
            Engineer__c = engineerId,
            Capacity_Date__c = workDate,
            Engineer_Date_Key__c =
                engineerId + ':' + String.valueOf(workDate)
        );
    }

    private static CaseSchedulingService.MaintenanceRequest request(
        Id caseId
    ) {
        CaseSchedulingService.MaintenanceRequest input =
            new CaseSchedulingService.MaintenanceRequest();
        input.caseId = caseId;
        return input;
    }

    @IsTest
    static void rollsStaleWorkAndPreservesToday() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            System.assert(
                FeatureManagement.checkPermission(
                    'HES_Run_Scheduling_Maintenance'
                )
            );

            User engineer = getEngineer();
            Case item = createCase(11);
            Date today = CaseSchedulingCalendar.calendarToday();

            List<Date> workDates =
                CaseSchedulingCalendar.workingDates(today, 60);
            Date futureDate = workDates[1];

            List<Capacity__c> capacities = new List<Capacity__c>{
                capacity(engineer.Id, today.addDays(-1)),
                capacity(engineer.Id, today),
                capacity(engineer.Id, futureDate)
            };
            insert as system capacities;

            List<Work_Segment__c> originalSegments =
                new List<Work_Segment__c>{
                    new Work_Segment__c(
                        Case__c = item.Id,
                        Capacity__c = capacities[0].Id,
                        Planned_Hours__c = 3
                    ),
                    new Work_Segment__c(
                        Case__c = item.Id,
                        Capacity__c = capacities[1].Id,
                        Planned_Hours__c = 2
                    ),
                    new Work_Segment__c(
                        Case__c = item.Id,
                        Capacity__c = capacities[2].Id,
                        Planned_Hours__c = 6
                    )
                };
            insert as system originalSegments;

            Test.startTest();
            CaseSchedulingService.rollStaleWorkForward(
                new List<CaseSchedulingService.MaintenanceRequest>{
                    request(item.Id)
                }
            );
            Test.stopTest();

            List<Work_Segment__c> savedSegments = [
                SELECT Id, Planned_Hours__c,
                       Capacity__r.Capacity_Date__c
                FROM Work_Segment__c
                WHERE Case__c = :item.Id
            ];

            Set<Id> remainingIds = new Set<Id>();
            Decimal total = 0;

            for (Work_Segment__c segment : savedSegments) {
                remainingIds.add(segment.Id);
                total += segment.Planned_Hours__c;

                System.assert(
                    segment.Capacity__r.Capacity_Date__c >= today,
                    'No stale segment should remain.'
                );

                if (segment.Id == originalSegments[1].Id) {
                    System.assertEquals(
                        2, segment.Planned_Hours__c,
                        'Today must remain unchanged.'
                    );
                } else {
                    System.assert(
                        CaseSchedulingCalendar.isWorkingDate(
                            segment.Capacity__r.Capacity_Date__c
                        )
                    );
                }
            }

            System.assertEquals(11, total);
            System.assert(!remainingIds.contains(originalSegments[0].Id));
            System.assert(remainingIds.contains(originalSegments[1].Id));
            System.assert(!remainingIds.contains(originalSegments[2].Id));

            Case saved = [
                SELECT Scheduling_Status__c, Needs_Replanning__c,
                       Total_Planned_Hours__c
                FROM Case
                WHERE Id = :item.Id
            ];

            System.assertEquals('Scheduled', saved.Scheduling_Status__c);
            System.assertEquals(true, saved.Needs_Replanning__c);
            System.assertEquals(11, saved.Total_Planned_Hours__c);
        }
    }

    @IsTest
    static void leavesCaseWithoutStaleWorkUnchanged() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            User engineer = getEngineer();
            Case item = createCase(3);

            Date workDate = CaseSchedulingCalendar.workingDates(
                CaseSchedulingCalendar.calendarToday(), 60
            )[0];

            Capacity__c availableDay = capacity(
                engineer.Id, workDate
            );
            insert as system availableDay;

            Work_Segment__c original = new Work_Segment__c(
                Case__c = item.Id,
                Capacity__c = availableDay.Id,
                Planned_Hours__c = 3
            );
            insert as system original;

            Test.startTest();
            CaseSchedulingService.rollStaleWorkForward(
                new List<CaseSchedulingService.MaintenanceRequest>{
                    request(item.Id)
                }
            );
            Test.stopTest();

            List<Work_Segment__c> saved = [
                SELECT Id, Planned_Hours__c
                FROM Work_Segment__c
                WHERE Case__c = :item.Id
            ];

            System.assertEquals(1, saved.size());
            System.assertEquals(original.Id, saved[0].Id);
            System.assertEquals(3, saved[0].Planned_Hours__c);

            Case unchanged = [
                SELECT Needs_Replanning__c
                FROM Case
                WHERE Id = :item.Id
            ];
            System.assertEquals(false, unchanged.Needs_Replanning__c);
        }
    }

    @IsTest
    static void rejectsUnauthorizedCaller() {
        User deniedUser = [
            SELECT Id
            FROM User
            WHERE Alias = 'cmdeny'
                AND LastName = 'Denied User'
            LIMIT 1
        ];

        System.runAs(deniedUser) {
            System.assertEquals(
                false,
                FeatureManagement.checkPermission(
                    'HES_Run_Scheduling_Maintenance'
                )
            );

            Boolean rejected = false;

            Test.startTest();
            try {
                CaseSchedulingService.rollStaleWorkForward(
                    new List<CaseSchedulingService.MaintenanceRequest>()
                );
            } catch (CaseSchedulingService.SchedulingException error) {
                rejected = true;
                System.assertEquals(
                    System.Label.HES_Scheduling_Error,
                    error.getMessage()
                );
            }
            Test.stopTest();

            System.assert(
                rejected,
                'A caller without maintenance permission must be rejected.'
            );
        }
    }
}
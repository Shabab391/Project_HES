@IsTest
private class HESCoverageLookupActionTest {
    private static String serviceLevel() {
        for (Schema.PicklistEntry entry :
            Coverage_Plan__c.Service_Level__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                return entry.getValue();
            }
        }
        System.assert(false, 'An active Service Level value is required.');
        return null;
    }

    @TestSetup
    static void setupData() {
        Account customer = new Account(Name = 'AI06 Test Customer');
        insert customer;

        Date today = Date.today();
        List<Coverage_Plan__c> plans = new List<Coverage_Plan__c>{
            makePlan(customer.Id, 'Active Plan', 'Active',
                today.addDays(-10), today.addDays(10)),
            makePlan(customer.Id, 'Expired Plan', 'Active',
                today.addDays(-20), today.addDays(-1)),
            makePlan(customer.Id, 'Draft Plan', 'Draft',
                today.addDays(-10), today.addDays(10)),
            makePlan(customer.Id, 'Cancelled Plan', 'Cancelled',
                today.addDays(-10), today.addDays(10)),
            makePlan(customer.Id, 'Future Plan', 'Active',
                today.addDays(1), today.addDays(20)),
            makePlan(customer.Id, 'Boundary Plan', 'Active',
                today, today)
        };
        insert plans;

        List<String> serials = new List<String>{
            'AI06-ACTIVE', 'AI06-EXPIRED', 'AI06-DRAFT',
            'AI06-CANCELLED', 'AI06-FUTURE', 'AI06-BOUNDARY'
        };

        List<Equipment__c> units = new List<Equipment__c>();
        for (Integer i = 0; i < plans.size(); i++) {
            units.add(new Equipment__c(
                Customer__c = customer.Id,
                Serial_Number__c = serials[i],
                Current_Coverage_Plan__c = plans[i].Id
            ));
        }

        units.add(new Equipment__c(
            Customer__c = customer.Id,
            Serial_Number__c = 'AI06-NO-PLAN'
        ));
        insert units;
    }

    private static Coverage_Plan__c makePlan(
        Id accountId, String planName, String status,
        Date startDate, Date endDate
    ) {
        return new Coverage_Plan__c(
            Name = planName,
            Customer__c = accountId,
            Status__c = status,
            Service_Level__c = serviceLevel(),
            Start_Date__c = startDate,
            End_Date__c = endDate
        );
    }

    private static HESCoverageLookupAction.Request request(String serial) {
        HESCoverageLookupAction.Request input =
            new HESCoverageLookupAction.Request();
        input.serialNumber = serial;
        return input;
    }

    @IsTest
    static void coverageScenarios() {
        List<HESCoverageLookupAction.Request> inputs =
            new List<HESCoverageLookupAction.Request>{
                request('AI06-ACTIVE'),
                request('AI06-EXPIRED'),
                request('AI06-DRAFT'),
                request('AI06-CANCELLED'),
                request('AI06-FUTURE'),
                request('AI06-BOUNDARY'),
                request('AI06-NO-PLAN')
            };

        Test.startTest();
        List<HESCoverageLookupAction.Result> outputs =
            HESCoverageLookupAction.checkCoverage(inputs);
        Test.stopTest();

        List<String> expected = new List<String>{
            'Covered', 'Expired', 'Not Covered', 'Not Covered',
            'Not Covered', 'Covered', 'Not Covered'
        };

        System.assertEquals(expected.size(), outputs.size());
        for (Integer i = 0; i < expected.size(); i++) {
            System.assertEquals(true, outputs[i].coverageVerified);
            System.assertEquals(
                expected[i], outputs[i].coveragePosition,
                'Unexpected result for ' + inputs[i].serialNumber
            );
        }

        System.assertEquals(
            Date.today().addDays(-1), outputs[1].endDate
        );
        System.assertEquals(null, outputs[6].startDate);
        System.assertEquals(null, outputs[6].endDate);
    }

    @IsTest
    static void unavailableAndEmptyInputs() {
        Test.startTest();
        List<HESCoverageLookupAction.Result> outputs =
            HESCoverageLookupAction.checkCoverage(
                new List<HESCoverageLookupAction.Request>{
                    request('AI06-DOES-NOT-EXIST'),
                    request(' '),
                    null
                }
            );

        System.assertEquals(
            0, HESCoverageLookupAction.checkCoverage(null).size()
        );
        System.assertEquals(
            0,
            HESCoverageLookupAction.checkCoverage(
                new List<HESCoverageLookupAction.Request>()
            ).size()
        );
        Test.stopTest();

        System.assertEquals(3, outputs.size());
        for (HESCoverageLookupAction.Result output : outputs) {
            System.assertEquals(false, output.coverageVerified);
            System.assertEquals('Unavailable', output.coveragePosition);
            System.assertEquals(null, output.startDate);
            System.assertEquals(null, output.endDate);
        }
    }

    @IsTest
    static void handlesTwoHundredRequestsWithThreeQueries() {
        List<HESCoverageLookupAction.Request> inputs =
            new List<HESCoverageLookupAction.Request>();

        for (Integer i = 0; i < 200; i++) {
            inputs.add(request(
                Math.mod(i, 2) == 0
                    ? 'AI06-ACTIVE'
                    : 'AI06-EXPIRED'
            ));
        }

        Test.startTest();
        Integer queriesBefore = Limits.getQueries();
        List<HESCoverageLookupAction.Result> outputs =
            HESCoverageLookupAction.checkCoverage(inputs);
        Integer queriesUsed = Limits.getQueries() - queriesBefore;
        Test.stopTest();

        System.assertEquals(200, outputs.size());
        System.assertEquals(3, queriesUsed);

        for (Integer i = 0; i < outputs.size(); i++) {
            System.assertEquals(
                Math.mod(i, 2) == 0 ? 'Covered' : 'Expired',
                outputs[i].coveragePosition
            );
        }
    }
        @IsTest
    static void deniesCoverageWhenCustomerAccountIsInaccessible() {
        Profile minimalProfile = [
            SELECT Id
            FROM Profile
            WHERE Name = 'HES Minimum Access'
            LIMIT 1
        ];

        String uniqueToken =
            UserInfo.getOrganizationId() + '.' +
            String.valueOf(DateTime.now().getTime());

        User restrictedUser = new User(
            FirstName = 'Coverage',
            LastName = 'Security Test',
            Alias = 'covtest',
            Email = 'coverage-test@example.invalid',
            Username = 'coverage.' + uniqueToken + '@example.invalid',
            CommunityNickname = 'cov' + DateTime.now().getTime(),
            ProfileId = minimalProfile.Id,
            TimeZoneSidKey = 'Asia/Dhaka',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );

        // Setup records are temporary and isolated from real users.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert restrictedUser;

            PermissionSet testPermissions = new PermissionSet(
                Name = 'HES_Coverage_Unit_Test',
                Label = 'HES Coverage Unit Test'
            );
            insert testPermissions;

            List<ObjectPermissions> objectGrants =
                new List<ObjectPermissions>();

            for (String objectName : new List<String>{
                'Account', 'Equipment__c', 'Coverage_Plan__c'
            }) {
                objectGrants.add(new ObjectPermissions(
                    ParentId = testPermissions.Id,
                    SobjectType = objectName,
                    PermissionsRead = true,
                    PermissionsCreate = false,
                    PermissionsEdit = false,
                    PermissionsDelete = false,
                    PermissionsViewAllRecords = false,
                    PermissionsModifyAllRecords = false
                ));
            }
            insert objectGrants;

            Map<String, List<String>> requiredFields =
                new Map<String, List<String>>{
                    'Equipment__c' => new List<String>{
                        'Serial_Number__c',
                        'Customer__c',
                        'Current_Coverage_Plan__c'
                    },
                    'Coverage_Plan__c' => new List<String>{
                        'Customer__c',
                        'Status__c',
                        'Start_Date__c',
                        'End_Date__c'
                    }
                };

            List<FieldPermissions> fieldGrants =
                new List<FieldPermissions>();

            for (String objectName : requiredFields.keySet()) {
                Map<String, Schema.SObjectField> fields =
                    Schema.getGlobalDescribe()
                        .get(objectName).getDescribe().fields.getMap();

                for (String fieldName : requiredFields.get(objectName)) {
                    // Required fields don't have configurable FLS.
                    if (fields.get(fieldName)
                        .getDescribe().isPermissionable()) {
                        fieldGrants.add(new FieldPermissions(
                            ParentId = testPermissions.Id,
                            SobjectType = objectName,
                            Field = objectName + '.' + fieldName,
                            PermissionsRead = true,
                            PermissionsEdit = false
                        ));
                    }
                }
            }
            insert fieldGrants;

            insert new PermissionSetAssignment(
                AssigneeId = restrictedUser.Id,
                PermissionSetId = testPermissions.Id
            );
        }

        Equipment__c unit = [
            SELECT Id, Customer__c, Current_Coverage_Plan__c
            FROM Equipment__c
            WHERE Serial_Number__c = 'AI06-ACTIVE'
            LIMIT 1
        ];

        // Share the unit and plan, but deliberately NOT the Account.
        insert new Equipment__Share(
            ParentId = unit.Id,
            UserOrGroupId = restrictedUser.Id,
            AccessLevel = 'Read',
            RowCause = 'Manual'
        );

        insert new Coverage_Plan__Share(
            ParentId = unit.Current_Coverage_Plan__c,
            UserOrGroupId = restrictedUser.Id,
            AccessLevel = 'Read',
            RowCause = 'Manual'
        );

        System.runAs(restrictedUser) {
            List<Account> visibleAccounts = [
                SELECT Id
                FROM Account
                WHERE Id = :unit.Customer__c
                WITH USER_MODE
            ];
            System.assertEquals(
                0, visibleAccounts.size(),
                'Test requires the customer Account to be inaccessible.'
            );

            List<Equipment__c> visibleUnits = [
                SELECT Id
                FROM Equipment__c
                WHERE Id = :unit.Id
                WITH USER_MODE
            ];
            System.assertEquals(
                1, visibleUnits.size(),
                'Equipment must be readable to test the Account access gate.'
            );

            List<Coverage_Plan__c> visiblePlans = [
                SELECT Id
                FROM Coverage_Plan__c
                WHERE Id = :unit.Current_Coverage_Plan__c
                WITH USER_MODE
            ];
            System.assertEquals(1, visiblePlans.size());

            Test.startTest();
            List<HESCoverageLookupAction.Result> outputs =
                HESCoverageLookupAction.checkCoverage(
                    new List<HESCoverageLookupAction.Request>{
                        request('AI06-ACTIVE')
                    }
                );
            Test.stopTest();

            System.assertEquals(1, outputs.size());
            System.assertEquals(false, outputs[0].coverageVerified);
            System.assertEquals(
                'Unavailable', outputs[0].coveragePosition
            );
            System.assertEquals(null, outputs[0].startDate);
            System.assertEquals(null, outputs[0].endDate);
        }
    }
}
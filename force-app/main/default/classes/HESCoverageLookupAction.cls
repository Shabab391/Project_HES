public with sharing class HESCoverageLookupAction {
    public class Request {
        @InvocableVariable(
            label='Equipment Serial Number'
            description='Exact equipment serial number, not its record name.'
            required=true
        )
        public String serialNumber;

        public Request() {}
    }

    public class Result {
        @InvocableVariable(label='Coverage Verified')
        public Boolean coverageVerified;

        @InvocableVariable(label='Coverage Position')
        public String coveragePosition;

        @InvocableVariable(label='Coverage Start Date')
        public Date startDate;

        @InvocableVariable(label='Coverage End Date')
        public Date endDate;

        @InvocableVariable(label='Explanation')
        public String explanation;

        public Result() {
            coverageVerified = false;
            coveragePosition = 'Unavailable';
            explanation =
                'Coverage could not be verified for an accessible matching unit.';
        }
    }

    @InvocableMethod(
        label='HES Check Equipment Coverage'
        description='Check coverage by exact equipment serial number. Returns Covered, Expired, or Not Covered and plan dates for accessible records. Does not modify records or confirm individual repair eligibility.'
    )
    public static List<Result> checkCoverage(List<Request> requests) {
        List<Result> results = new List<Result>();
        Set<String> serials = new Set<String>();

        if (requests == null) {
            return results;
        }

        for (Request item : requests) {
            results.add(new Result());

            if (item != null && !String.isBlank(item.serialNumber)) {
                serials.add(item.serialNumber.trim());
            }
        }

        if (serials.isEmpty()) {
            return results;
        }

        try {
            Map<String, Equipment__c> equipmentBySerial =
                new Map<String, Equipment__c>();
            Set<Id> accountIds = new Set<Id>();
            Set<Id> planIds = new Set<Id>();

            for (Equipment__c equipment : [
                SELECT Id, Serial_Number__c, Customer__c,
                       Current_Coverage_Plan__c
                FROM Equipment__c
                WHERE Serial_Number__c IN :serials
                WITH USER_MODE
            ]) {
                equipmentBySerial.put(
                    equipment.Serial_Number__c.trim().toLowerCase(),
                    equipment
                );

                if (equipment.Customer__c != null) {
                    accountIds.add(equipment.Customer__c);
                }
                if (equipment.Current_Coverage_Plan__c != null) {
                    planIds.add(equipment.Current_Coverage_Plan__c);
                }
            }

            Map<Id, Account> accessibleAccounts = new Map<Id, Account>([
                SELECT Id
                FROM Account
                WHERE Id IN :accountIds
                WITH USER_MODE
            ]);

            Map<Id, Coverage_Plan__c> accessiblePlans =
                new Map<Id, Coverage_Plan__c>([
                    SELECT Id, Customer__c, Status__c,
                           Start_Date__c, End_Date__c
                    FROM Coverage_Plan__c
                    WHERE Id IN :planIds
                    WITH USER_MODE
                ]);

            Date today = Date.today();

            for (Integer i = 0; i < requests.size(); i++) {
                Request item = requests[i];

                if (item == null || String.isBlank(item.serialNumber)) {
                    continue;
                }

                Equipment__c equipment = equipmentBySerial.get(
                    item.serialNumber.trim().toLowerCase()
                );

                // Never disclose coverage without customer Account access.
                if (equipment == null
                    || !accessibleAccounts.containsKey(equipment.Customer__c)) {
                    continue;
                }

                Result output = results[i];

                if (equipment.Current_Coverage_Plan__c == null) {
                    output.coverageVerified = true;
                    output.coveragePosition = 'Not Covered';
                    output.explanation =
                        'No current Coverage Plan is linked to this Equipment.';
                    continue;
                }

                Coverage_Plan__c plan = accessiblePlans.get(
                    equipment.Current_Coverage_Plan__c
                );

                // Missing/inaccessible or mismatched plans remain Unavailable.
                if (plan == null || plan.Customer__c != equipment.Customer__c) {
                    continue;
                }

                output.coverageVerified = true;
                output.coveragePosition = 'Not Covered';
                output.startDate = plan.Start_Date__c;
                output.endDate = plan.End_Date__c;

                if (plan.Status__c != 'Active') {
                    output.explanation =
                        'The linked plan is ' + plan.Status__c + ', not Active.';
                } else if (plan.Start_Date__c == null
                    || plan.End_Date__c == null
                    || plan.Start_Date__c > plan.End_Date__c) {
                    output.explanation =
                        'The plan does not have a valid coverage date range.';
                } else if (today > plan.End_Date__c) {
                    output.coveragePosition = 'Expired';
                    output.explanation = 'The Active plan has ended.';
                } else if (today < plan.Start_Date__c) {
                    output.explanation = 'The Active plan has not started yet.';
                } else {
                    output.coveragePosition = 'Covered';
                    output.explanation =
                        'The plan is Active and today is within its dates. '
                        + 'Individual repair eligibility depends on plan terms.';
                }
            }
        } catch (QueryException queryError) {
            // Fail closed without exposing permission or record details.
            return results;
        }

        return results;
    }
}
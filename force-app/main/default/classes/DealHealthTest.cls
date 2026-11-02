@IsTest
private class DealHealthTest {
    @IsTest
    static void verifiesAgeThreshold() {
        List<Integer> ages = new List<Integer>{0, 89, 90, 95};
        List<Opportunity> opportunities = new List<Opportunity>();

        for (Integer age : ages) {
            opportunities.add(new Opportunity(
                Name = 'Health Test ' + age,
                StageName = 'Qualification',
                CloseDate = Date.today().addDays(30)
            ));
        }

        insert opportunities;

        for (Integer i = 0; i < opportunities.size(); i++) {
            Test.setCreatedDate(
                opportunities[i].Id,
                Datetime.newInstance(
                    Date.today().addDays(-ages[i]),
                    Time.newInstance(0, 0, 0, 0)
                )
            );
        }

        Map<Id, Opportunity> results = new Map<Id, Opportunity>([
            SELECT Id, Deal_Health__c
            FROM Opportunity
            WHERE Id IN :opportunities
        ]);

        for (Integer i = 0; i < opportunities.size(); i++) {
            String expected = ages[i] >= 90 ? 'At Risk' : 'Healthy';

            Assert.areEqual(
                expected,
                results.get(opportunities[i].Id).Deal_Health__c,
                'Incorrect health at age ' + ages[i]
            );
        }
    }
}
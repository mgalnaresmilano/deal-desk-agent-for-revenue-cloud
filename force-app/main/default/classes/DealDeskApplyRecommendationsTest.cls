@IsTest
private class DealDeskApplyRecommendationsTest {

    private static void applyLineDiscount(Id quoteId, Decimal pct) {
        List<QuoteLineItem> qlis = [SELECT Id FROM QuoteLineItem WHERE QuoteId = :quoteId];
        for (QuoteLineItem qli : qlis) {
            qli.Discount = pct;
        }
        update qlis;
    }

    @TestSetup
    static void setup() {
        Account acc = new Account(Name = 'Apply Test Account');
        insert acc;
        Opportunity opp = new Opportunity(
            Name = 'Apply Test Opp',
            AccountId = acc.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;

        Id stdPbId = Test.getStandardPricebookId();
        List<Product2> products = new List<Product2>{
            new Product2(Name = 'Welcome Pack',          IsActive = true, ProductCode = 'AP-001'),
            new Product2(Name = 'Premium Polo Shirt',    IsActive = true, ProductCode = 'AP-002'),
            new Product2(Name = 'Travel Backpack',       IsActive = true, ProductCode = 'AP-003'),
            new Product2(Name = 'Coffee Mug',            IsActive = true, ProductCode = 'AP-004')
        };
        insert products;

        List<PricebookEntry> pbes = new List<PricebookEntry>();
        Decimal[] prices = new Decimal[]{ 10.00, 3.49, 4.99, 3.99 };
        for (Integer i = 0; i < products.size(); i++) {
            pbes.add(new PricebookEntry(
                Pricebook2Id = stdPbId,
                Product2Id = products[i].Id,
                UnitPrice = prices[i],
                IsActive = true
            ));
        }
        insert pbes;

        Quote q = new Quote(
            Name = 'Apply Test Quote',
            OpportunityId = opp.Id,
            Pricebook2Id = stdPbId,
            Status = 'Draft'
        );
        insert q;

        List<QuoteLineItem> qlis = new List<QuoteLineItem>();
        Decimal[] quantities = new Decimal[]{ 5, 300, 300, 300 };
        for (Integer i = 0; i < products.size(); i++) {
            qlis.add(new QuoteLineItem(
                QuoteId = q.Id,
                PricebookEntryId = pbes[i].Id,
                Quantity = quantities[i],
                UnitPrice = pbes[i].UnitPrice,
                Discount = 0
            ));
        }
        insert qlis;
    }

    @IsTest
    static void testApplyRecommendations() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Apply Test Quote' LIMIT 1];
        applyLineDiscount(q.Id, 1.5);

        DealDeskAnalyzer.ActionRequest analyzeReq = new DealDeskAnalyzer.ActionRequest();
        analyzeReq.quoteId = q.Id;
        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ analyzeReq });

        List<DealDesk_Recommendation__c> recsBefore = [
            SELECT Id, Applied__c FROM DealDesk_Recommendation__c WHERE Quote__c = :q.Id
        ];
        System.assert(!recsBefore.isEmpty(), 'Recommendations should exist before apply');

        DealDeskApplyRecommendations.ActionRequest applyReq = new DealDeskApplyRecommendations.ActionRequest();
        applyReq.quoteId = q.Id;

        Test.startTest();
        List<DealDeskApplyRecommendations.ActionResult> results =
            DealDeskApplyRecommendations.applyRecommendations(
                new List<DealDeskApplyRecommendations.ActionRequest>{ applyReq }
            );
        Test.stopTest();

        System.assertEquals(1, results.size());
        System.assert(results[0].confirmationMessage.contains('successfully applied'),
            'Should confirm successful apply');
        System.assert(results[0].confirmationMessage.contains('Applied recommended discounts to'),
            'Should report number of lines applied');

        List<DealDesk_Recommendation__c> recsAfter = [
            SELECT Id, Applied__c FROM DealDesk_Recommendation__c
            WHERE Quote__c = :q.Id AND Applied__c = true
        ];
        System.assertEquals(recsBefore.size(), recsAfter.size(),
            'All recommendations should be marked as applied');
    }

    @IsTest
    static void testApplyRecommendationsNoId() {
        Test.startTest();
        List<DealDeskApplyRecommendations.ActionResult> results =
            DealDeskApplyRecommendations.applyRecommendations(
                new List<DealDeskApplyRecommendations.ActionRequest>()
            );
        Test.stopTest();

        System.assertEquals(1, results.size());
        System.assert(results[0].confirmationMessage.contains('Error'),
            'Should return error for empty input');
    }

    @IsTest
    static void testApplyRecommendationsNoPending() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Apply Test Quote' LIMIT 1];

        DealDeskApplyRecommendations.ActionRequest req = new DealDeskApplyRecommendations.ActionRequest();
        req.quoteId = q.Id;

        Test.startTest();
        List<DealDeskApplyRecommendations.ActionResult> results =
            DealDeskApplyRecommendations.applyRecommendations(
                new List<DealDeskApplyRecommendations.ActionRequest>{ req }
            );
        Test.stopTest();

        System.assertEquals(1, results.size());
        System.assert(results[0].confirmationMessage.contains('No pending recommendations'),
            'Should indicate no pending recs');
    }
}

/**
 * Tests for the Deal Desk Analyzer. Test data uses generic English names
 * that match the keywords shipped in DealDesk_Category__mdt records, so
 * the assertions hold against a fresh deployment of this package.
 */
@IsTest
private class DealDeskAnalyzerTest {

    private static void applyLineDiscount(Id quoteId, Decimal pct) {
        List<QuoteLineItem> qlis = [SELECT Id FROM QuoteLineItem WHERE QuoteId = :quoteId];
        for (QuoteLineItem qli : qlis) {
            qli.Discount = pct;
        }
        update qlis;
    }

    @TestSetup
    static void setup() {
        Account acc = new Account(Name = 'Deal Desk Test Account');
        insert acc;

        Opportunity opp = new Opportunity(
            Name = 'Deal Desk Test Opp',
            AccountId = acc.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;

        Id stdPbId = Test.getStandardPricebookId();

        // Generic catalog covering the default DealDesk_Category keywords:
        // Bundle (welcome pack), Apparel (polo), Bags (backpack),
        // Drinkware (mug), Bags (bag), Writing (pen).
        List<Product2> products = new List<Product2>{
            new Product2(Name = 'Welcome Pack',          IsActive = true, ProductCode = 'PACK-001'),
            new Product2(Name = 'Premium Polo Shirt',    IsActive = true, ProductCode = 'POLO-001'),
            new Product2(Name = 'Travel Backpack Pro',   IsActive = true, ProductCode = 'BAG-001'),
            new Product2(Name = 'Coffee Mug Classic',    IsActive = true, ProductCode = 'MUG-001'),
            new Product2(Name = 'Tote Bag Eco',          IsActive = true, ProductCode = 'BAG-002'),
            new Product2(Name = 'Notebook Pen Set',      IsActive = true, ProductCode = 'PEN-001')
        };
        insert products;

        List<PricebookEntry> pbes = new List<PricebookEntry>();
        Decimal[] prices = new Decimal[]{ 10.00, 3.49, 4.99, 3.99, 0.89, 0.49 };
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
            Name = 'Deal Desk Test Quote',
            OpportunityId = opp.Id,
            Pricebook2Id = stdPbId,
            Status = 'Draft'
        );
        insert q;

        List<QuoteLineItem> qlis = new List<QuoteLineItem>();
        Decimal[] quantities = new Decimal[]{ 2, 300, 300, 300, 300, 300 };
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
    static void testAnalyzeQuoteWithLineDiscount() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Deal Desk Test Quote' LIMIT 1];
        applyLineDiscount(q.Id, 1.5);

        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = q.Id;

        Test.startTest();
        List<DealDeskAnalyzer.ActionResult> results = DealDeskAnalyzer.analyzeQuote(
            new List<DealDeskAnalyzer.ActionRequest>{ req }
        );
        Test.stopTest();

        System.assertEquals(1, results.size(), 'Should return exactly one result');
        String analysis = results[0].analysisResult;
        System.assert(analysis.contains('Summary of Revenue Metrics'),
            'Should contain summary header');
        System.assert(analysis.contains('Sub-category breakdown'),
            'Should include sub-category breakdown');
        System.assert(analysis.contains('Commission Impact'),
            'Should contain commission section');
        System.assert(analysis.contains('Deal Desk Recommendations'),
            'Should mention the related list');
        System.assert(analysis.contains('Would you like me to apply'),
            'Should ask to apply');

        List<DealDesk_Recommendation__c> recs = [
            SELECT Id, Category__c, Sub_Category__c, Strategy__c, Reason__c,
                   Current_Discount__c, Recommended_Discount__c,
                   Net_Increase__c, Applied__c, Product_Name__c
            FROM DealDesk_Recommendation__c
            WHERE Quote__c = :q.Id
        ];
        System.assert(!recs.isEmpty(), 'Should have created recommendations');
        Integer maxRecs = Integer.valueOf(DealDeskConfig.getPolicy().Max_Recommendations__c);
        System.assert(recs.size() <= maxRecs,
            'Should never exceed Max_Recommendations__c policy value');

        Set<String> strategies = new Set<String>();
        for (DealDesk_Recommendation__c rec : recs) {
            System.assertEquals(false, rec.Applied__c,
                'Recommendations should not be applied yet');
            System.assert(String.isNotBlank(rec.Strategy__c),
                'Every recommendation must carry a Strategy');
            System.assert(String.isNotBlank(rec.Reason__c),
                'Every recommendation must carry a Reason');
            System.assert(String.isNotBlank(rec.Sub_Category__c),
                'Every recommendation must have a Sub Category');
            strategies.add(rec.Strategy__c);
        }
        System.assert(strategies.size() >= 2,
            'Multi-strategy engine should produce at least 2 different strategies');

        Quote updatedQuote = [
            SELECT DealDesk_OneTime_Comments__c, DealDesk_Commission_Comments__c
            FROM Quote WHERE Id = :q.Id
        ];
        System.assert(String.isNotBlank(updatedQuote.DealDesk_OneTime_Comments__c),
            'OneTime comments should be populated');
        System.assert(updatedQuote.DealDesk_OneTime_Comments__c.contains('Sub-category mix'),
            'OneTime comments should include the sub-category breakdown');
        System.assert(String.isNotBlank(updatedQuote.DealDesk_Commission_Comments__c),
            'Commission comments should be populated');
    }

    @IsTest
    static void testAnalyzeQuoteAlwaysHasRecommendations() {
        // Even without any line discount the analyzer must create
        // recommendations: Bundle Optimization triggers on Welcome Pack,
        // Margin Protection triggers on the low-ticket Tote Bag.
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Deal Desk Test Quote' LIMIT 1];
        applyLineDiscount(q.Id, 0.5);

        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = q.Id;

        Test.startTest();
        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ req });
        Test.stopTest();

        Integer recCount = [SELECT COUNT() FROM DealDesk_Recommendation__c WHERE Quote__c = :q.Id];
        System.assert(recCount > 0,
            'The analyzer must create recommendations even with a low discount '
            + '(Bundle Optimization on Welcome Pack, Margin Protection on Tote Bag, etc.).');
    }

    @IsTest
    static void testAnalyzeQuoteNoId() {
        Test.startTest();
        List<DealDeskAnalyzer.ActionResult> results = DealDeskAnalyzer.analyzeQuote(
            new List<DealDeskAnalyzer.ActionRequest>()
        );
        Test.stopTest();

        System.assertEquals(1, results.size());
        System.assert(results[0].analysisResult.contains('Error'),
            'Should return error for empty input');
    }

    @IsTest
    static void testAnalyzeQuoteWithNoLines() {
        Account acc = new Account(Name = 'Empty Quote Account');
        insert acc;
        Opportunity opp = new Opportunity(
            Name = 'Empty Quote Opp',
            AccountId = acc.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;
        Quote q = new Quote(
            Name = 'Empty Quote',
            OpportunityId = opp.Id,
            Pricebook2Id = Test.getStandardPricebookId(),
            Status = 'Draft'
        );
        insert q;

        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = q.Id;

        Test.startTest();
        List<DealDeskAnalyzer.ActionResult> results = DealDeskAnalyzer.analyzeQuote(
            new List<DealDeskAnalyzer.ActionRequest>{ req }
        );
        Test.stopTest();

        System.assert(results[0].analysisResult.contains('No quote line items'),
            'Should report empty quote');
    }

    @IsTest
    static void testReanalyzeClearsOldRecommendations() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Deal Desk Test Quote' LIMIT 1];
        applyLineDiscount(q.Id, 1.5);

        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = q.Id;

        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ req });
        Integer firstRunCount = [SELECT COUNT() FROM DealDesk_Recommendation__c WHERE Quote__c = :q.Id];

        Test.startTest();
        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ req });
        Test.stopTest();

        Integer secondRunCount = [SELECT COUNT() FROM DealDesk_Recommendation__c WHERE Quote__c = :q.Id];
        System.assertEquals(firstRunCount, secondRunCount,
            'Re-analysis should replace old recommendations, not duplicate');
    }
}

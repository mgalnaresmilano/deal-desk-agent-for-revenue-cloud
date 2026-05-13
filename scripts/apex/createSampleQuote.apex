// ----------------------------------------------------------------------------
// Helper for manual end-to-end testing of the Deal Desk Agent.
// Creates a sample Account, Opportunity, Quote and 5 QuoteLineItems that
// match the keywords shipped with the default DealDesk_Category__mdt records,
// so the analyzer triggers a meaningful mix of strategies.
//
// Run with: sf apex run -f scripts/apex/createSampleQuote.apex --target-org <alias>
// ----------------------------------------------------------------------------

Account acc = new Account(Name = 'Deal Desk Demo Account ' + DateTime.now().getTime());
insert acc;

Opportunity opp = new Opportunity(
    Name = 'Deal Desk Demo Opp',
    AccountId = acc.Id,
    StageName = 'Prospecting',
    CloseDate = Date.today().addDays(30)
);
insert opp;

Id stdPbId = [SELECT Id FROM Pricebook2 WHERE IsStandard = true LIMIT 1].Id;

List<Product2> products = new List<Product2>{
    new Product2(Name = 'Welcome Pack',          IsActive = true, ProductCode = 'DEMO-PACK'),
    new Product2(Name = 'Premium Polo Shirt',    IsActive = true, ProductCode = 'DEMO-POLO'),
    new Product2(Name = 'Travel Backpack Pro',   IsActive = true, ProductCode = 'DEMO-BAG'),
    new Product2(Name = 'Coffee Mug Classic',    IsActive = true, ProductCode = 'DEMO-MUG'),
    new Product2(Name = 'Tote Bag Eco',          IsActive = true, ProductCode = 'DEMO-TOTE')
};
insert products;

List<PricebookEntry> pbes = new List<PricebookEntry>();
Decimal[] prices = new Decimal[]{ 49.00, 24.90, 65.00, 9.50, 0.79 };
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
    Name = 'Deal Desk Demo Quote',
    OpportunityId = opp.Id,
    Pricebook2Id = stdPbId,
    Status = 'Draft'
);
insert q;

List<QuoteLineItem> qlis = new List<QuoteLineItem>();
Decimal[] quantities = new Decimal[]{ 5, 300, 200, 500, 800 };
Decimal[] discounts  = new Decimal[]{ 5.0, 8.5, 3.0, 12.0, 4.0 };
for (Integer i = 0; i < products.size(); i++) {
    qlis.add(new QuoteLineItem(
        QuoteId = q.Id,
        PricebookEntryId = pbes[i].Id,
        Quantity = quantities[i],
        UnitPrice = prices[i],
        Discount = discounts[i]
    ));
}
insert qlis;

System.debug('Sample Quote ready: ' + q.Id);
System.debug('Use this Quote Id when prompting the Deal Desk Agent. Example:');
System.debug('  "Score the quote ' + q.Id + ' for Deal Desk."');

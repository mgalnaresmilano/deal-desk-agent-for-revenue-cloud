/**
 * Deal Desk quote analyzer for Salesforce Revenue Cloud.
 *
 * Reads policy thresholds, categories and strategy priorities from
 * DealDesk_Policy__mdt / DealDesk_Category__mdt / DealDesk_Strategy_Priority__mdt
 * (via DealDeskConfig) so that the same Apex serves any Revenue Cloud org.
 *
 * Exposes one @InvocableMethod consumed by the `Score Quote for Deal Desk`
 * GenAi function used by the Deal Desk Agent.
 */
public with sharing class DealDeskAnalyzer {

    public class ActionRequest {
        @InvocableVariable(required=true description='The Salesforce Record ID of the Quote to analyze')
        public Id quoteId;
    }

    public class ActionResult {
        @InvocableVariable(description='The detailed analysis summary with revenue metrics, recommendations, and commission impact')
        public String analysisResult;
    }

    @InvocableMethod(
        label='Score Quote for Deal Desk'
        description='Performs a Deal Desk review on a Quote: classifies quote line items by category, evaluates effective discount, applies multi-strategy recommendations (Hero Pricing, Volume Bonus, Margin Protection, Header Reallocation, Stock Alignment, Bundle Optimization, Compliance), creates DealDesk Recommendation records on the Deal Desk Recommendations related list (each with Strategy and Reason), updates the Deal Desk analysis comments on the Quote, calculates commission impact, and returns a detailed analysis summary. Use when the user says score my quote, review this quote, or analyze discounts.'
    )
    public static List<ActionResult> analyzeQuote(List<ActionRequest> requests) {
        List<ActionResult> results = new List<ActionResult>();
        if (requests == null || requests.isEmpty() || requests[0].quoteId == null) {
            ActionResult r = new ActionResult();
            r.analysisResult = 'Error: No Quote ID provided.';
            results.add(r);
            return results;
        }

        Id quoteId = requests[0].quoteId;
        DealDesk_Policy__mdt policy = DealDeskConfig.getPolicy();
        String currency_x = String.isBlank(policy.Currency_Code__c) ? 'EUR' : policy.Currency_Code__c;

        Quote q = [
            SELECT Id, QuoteNumber, GrandTotal, TotalPrice, Subtotal, Discount, Name
            FROM Quote
            WHERE Id = :quoteId
            LIMIT 1
        ];

        List<QuoteLineItem> lineItems = queryLineItems(quoteId, policy);

        if (lineItems.isEmpty()) {
            ActionResult r = new ActionResult();
            r.analysisResult = 'No quote line items found for this quote.';
            results.add(r);
            return results;
        }

        delete [SELECT Id FROM DealDesk_Recommendation__c WHERE Quote__c = :quoteId];

        Decimal headerDiscount = q.Discount != null ? q.Discount : 0;

        List<LineAnalysis> allLines = new List<LineAnalysis>();
        for (QuoteLineItem qli : lineItems) {
            allLines.add(buildLineAnalysis(qli, headerDiscount));
        }

        List<DealDesk_Recommendation__c> recommendations = generateRecommendations(
            quoteId, allLines, headerDiscount, policy
        );

        Integer maxRecs = policy.Max_Recommendations__c == null
            ? 8
            : Integer.valueOf(policy.Max_Recommendations__c);
        if (recommendations.size() > maxRecs) {
            recommendations = capRecommendations(recommendations, maxRecs);
        }

        if (!recommendations.isEmpty()) {
            insert recommendations;
        }

        Decimal totalIncreaseIfFollowed = 0;
        for (DealDesk_Recommendation__c rec : recommendations) {
            totalIncreaseIfFollowed += (rec.Net_Increase__c != null ? rec.Net_Increase__c : 0);
        }

        Map<String, List<LineAnalysis>> bySub = groupBySubCategory(allLines);
        Map<String, List<LineAnalysis>> byCategory = groupByCategory(allLines);

        String oneTimeComment = buildCategoryNarrative(
            'OneTime', byCategory.get('OneTime'), bySub, headerDiscount, recommendations, currency_x
        );
        String arrComment = buildCategoryNarrative(
            'ARR', byCategory.get('ARR'), bySub, headerDiscount, recommendations, currency_x
        );
        String mrrComment = buildCategoryNarrative(
            'MRR', byCategory.get('MRR'), bySub, headerDiscount, recommendations, currency_x
        );

        Decimal currentQuoteTotal = q.GrandTotal != null
            ? q.GrandTotal
            : (q.TotalPrice != null ? q.TotalPrice : 0);
        Decimal newQuoteTotal = currentQuoteTotal + totalIncreaseIfFollowed;
        Decimal currentAttainment = policy.Current_Attainment_Percentage__c == null
            ? 0
            : policy.Current_Attainment_Percentage__c;
        Decimal commissionRate = policy.Commission_Payout_Rate__c == null
            ? 0
            : policy.Commission_Payout_Rate__c;
        Decimal quotaTarget = currentQuoteTotal > 0 && currentAttainment > 0
            ? currentQuoteTotal / (currentAttainment / 100.0)
            : 1;
        Decimal newAttainment = (newQuoteTotal / quotaTarget * 100).setScale(1);
        Decimal currentCommission = (currentQuoteTotal * commissionRate / 100).setScale(2);
        Decimal newCommission = (newQuoteTotal * commissionRate / 100).setScale(2);

        String commissionComment = buildCommissionComment(
            currentQuoteTotal, newQuoteTotal, currentAttainment, newAttainment,
            currentCommission, newCommission, commissionRate, currency_x
        );

        update new Quote(
            Id = quoteId,
            DealDesk_ARR_Comments__c = arrComment,
            DealDesk_MRR_Comments__c = mrrComment,
            DealDesk_OneTime_Comments__c = oneTimeComment,
            DealDesk_Commission_Comments__c = commissionComment
        );

        String summary = buildChatSummary(
            allLines, byCategory, bySub, recommendations, totalIncreaseIfFollowed,
            currentQuoteTotal, newQuoteTotal, currentAttainment, newAttainment,
            currentCommission, newCommission, headerDiscount, commissionRate, currency_x
        );

        ActionResult ar = new ActionResult();
        ar.analysisResult = summary;
        results.add(ar);
        return results;
    }

    // === Query ==============================================================
    private static List<QuoteLineItem> queryLineItems(Id quoteId, DealDesk_Policy__mdt policy) {
        String stockField = policy.Stock_Field_API_Name__c;
        Boolean hasStockField = String.isNotBlank(stockField)
            && Schema.SObjectType.QuoteLineItem.fields.getMap().containsKey(stockField.toLowerCase());

        String soql = 'SELECT Id, Product2.Name, Product2.ProductCode, Quantity, '
            + 'ListPrice, UnitPrice, Discount, TotalPrice, '
            + 'PricebookEntry.ProductSellingModel.SellingModelType';
        if (hasStockField) {
            soql += ', ' + String.escapeSingleQuotes(stockField);
        }
        soql += ' FROM QuoteLineItem WHERE QuoteId = :quoteId ORDER BY TotalPrice DESC NULLS LAST';
        return Database.query(soql);
    }

    private static LineAnalysis buildLineAnalysis(QuoteLineItem qli, Decimal headerDiscount) {
        LineAnalysis la = new LineAnalysis();
        la.lineItemId = qli.Id;
        la.productName = qli.Product2 != null ? qli.Product2.Name : '(unknown)';
        la.productCode = qli.Product2 != null ? qli.Product2.ProductCode : '';
        la.quantity = qli.Quantity != null ? qli.Quantity : 0;
        la.listPrice = qli.ListPrice != null ? qli.ListPrice : 0;
        la.unitPrice = qli.UnitPrice != null ? qli.UnitPrice : 0;
        la.lineDiscount = qli.Discount != null ? qli.Discount : 0;
        la.effectiveDiscount = la.lineDiscount + headerDiscount;
        la.netTotal = qli.TotalPrice != null ? qli.TotalPrice : 0;
        la.stock = readStockDefensively(qli);

        String sellingModelType = qli.PricebookEntry != null
            && qli.PricebookEntry.ProductSellingModel != null
            ? qli.PricebookEntry.ProductSellingModel.SellingModelType
            : null;

        la.subCategory = DealDeskConfig.classifyProduct(la.productName);
        la.category = DealDeskConfig.resolveRevenueCategory(la.subCategory, sellingModelType);
        la.isHero = DealDeskConfig.isHero(la.productName, la.subCategory);
        return la;
    }

    private static Decimal readStockDefensively(QuoteLineItem qli) {
        DealDesk_Policy__mdt policy = DealDeskConfig.getPolicy();
        if (String.isBlank(policy.Stock_Field_API_Name__c)) {
            return null;
        }
        try {
            Object raw = qli.get(policy.Stock_Field_API_Name__c);
            return raw == null ? null : (Decimal) raw;
        } catch (Exception e) {
            return null;
        }
    }

    // === Recommendation engine ==============================================
    private static List<DealDesk_Recommendation__c> generateRecommendations(
        Id quoteId, List<LineAnalysis> lines, Decimal headerDiscount, DealDesk_Policy__mdt policy
    ) {
        List<DealDesk_Recommendation__c> recs = new List<DealDesk_Recommendation__c>();
        Decimal oneTimeCompliance = policy.OneTime_Discount_Threshold__c == null
            ? 1 : policy.OneTime_Discount_Threshold__c;
        Decimal complianceMultiplier = policy.Compliance_Threshold_Multiplier__c == null
            ? 5 : policy.Compliance_Threshold_Multiplier__c;
        Decimal volumeBonusThreshold = policy.Volume_Bonus_Threshold__c == null
            ? 250 : policy.Volume_Bonus_Threshold__c;
        Decimal volumeBonusDiscount = policy.Volume_Bonus_Discount__c == null
            ? 0.5 : policy.Volume_Bonus_Discount__c;
        Decimal stockRatio = policy.Stock_Alignment_Ratio__c == null
            ? 0.80 : policy.Stock_Alignment_Ratio__c;
        Decimal heroMinNet = policy.Hero_Pricing_Min_Net_Total__c == null
            ? 500 : policy.Hero_Pricing_Min_Net_Total__c;
        Decimal marginMaxList = policy.Margin_Protection_Max_List_Price__c == null
            ? 1.0 : policy.Margin_Protection_Max_List_Price__c;

        for (LineAnalysis la : lines) {
            // Strategy 1: Header Reallocation
            if (la.effectiveDiscount > 0) {
                Decimal target = la.effectiveDiscount > 1.0 ? 0.5 : 0;
                recs.add(buildRec(quoteId, la,
                    'Header Reallocation',
                    target,
                    'Header discount of ' + headerDiscount.setScale(2)
                        + '% is applied flat across the quote. Trimming this line to '
                        + target.setScale(2) + '% recovers margin without changing units.'));
            }

            // Strategy 2: Hero Pricing
            if (la.isHero && la.netTotal >= heroMinNet) {
                recs.add(buildRec(quoteId, la,
                    'Hero Pricing',
                    0,
                    la.productName + ' is a hero SKU in its category. Recommendation: '
                        + 'remove all discount and apply a 1.5% list-price uplift on next quote refresh.'));
            }

            // Strategy 3: Volume Bonus
            if (la.quantity != null && la.quantity >= volumeBonusThreshold
                && la.effectiveDiscount > volumeBonusDiscount) {
                recs.add(buildRec(quoteId, la,
                    'Volume Bonus',
                    volumeBonusDiscount,
                    'Volume tier: ' + la.quantity.setScale(0).intValue()
                        + ' units qualifies for the ' + volumeBonusDiscount.setScale(2)
                        + '% volume bonus. This replaces the header discount and keeps '
                        + 'the customer inside policy without manual approval.'));
            }

            // Strategy 4: Margin Protection
            if (la.listPrice != null && la.listPrice > 0 && la.listPrice <= marginMaxList
                && la.effectiveDiscount > 0) {
                recs.add(buildRec(quoteId, la,
                    'Margin Protection',
                    0,
                    'Low-ticket item (list ' + la.listPrice.setScale(2)
                        + '). Margin floor reached: discount must be removed to keep '
                        + 'unit profitability above policy.'));
            }

            // Strategy 5: Stock Alignment
            if (la.stock != null && la.stock > 0
                && la.quantity != null
                && la.quantity / la.stock >= stockRatio) {
                Decimal ratio = (la.quantity / la.stock * 100).setScale(0);
                recs.add(buildRec(quoteId, la,
                    'Stock Alignment',
                    Math.max(0, la.effectiveDiscount - 1),
                    'High stock pressure: this line consumes ' + ratio
                        + '% of available stock (' + la.quantity.setScale(0).intValue()
                        + ' / ' + la.stock.setScale(0).intValue()
                        + '). Reduce discount to compensate the stock-out risk.'));
            }

            // Strategy 6: Bundle Optimization
            if (la.subCategory == 'Bundle' && la.effectiveDiscount > 0) {
                recs.add(buildRec(quoteId, la,
                    'Bundle Optimization',
                    0,
                    'Bundles already encapsulate the catalog discount. Apply discounts '
                        + 'on the bundled lines instead, never on the bundle itself.'));
            }

            // Strategy 7: Compliance
            if (la.effectiveDiscount > oneTimeCompliance * complianceMultiplier) {
                recs.add(buildRec(quoteId, la,
                    'Compliance',
                    oneTimeCompliance,
                    'Effective discount of ' + la.effectiveDiscount.setScale(2)
                        + '% exceeds compliance threshold ('
                        + (oneTimeCompliance * complianceMultiplier).setScale(2)
                        + '%). Bring it back to ' + oneTimeCompliance.setScale(2)
                        + '% to avoid an approval cycle.'));
            }
        }

        // De-duplicate per (lineItemId, strategy): keep the bigger impact.
        Map<String, DealDesk_Recommendation__c> uniq = new Map<String, DealDesk_Recommendation__c>();
        for (DealDesk_Recommendation__c rec : recs) {
            String key = rec.QuoteLineItemId__c + '|' + rec.Strategy__c;
            DealDesk_Recommendation__c existing = uniq.get(key);
            if (existing == null
                || Math.abs(rec.Net_Increase__c == null ? 0 : rec.Net_Increase__c)
                   > Math.abs(existing.Net_Increase__c == null ? 0 : existing.Net_Increase__c)) {
                uniq.put(key, rec);
            }
        }
        return new List<DealDesk_Recommendation__c>(uniq.values());
    }

    private static DealDesk_Recommendation__c buildRec(
        Id quoteId, LineAnalysis la, String strategy, Decimal recDiscount, String reason
    ) {
        Decimal netIncrease = calculateNetIncrease(la, recDiscount);
        return new DealDesk_Recommendation__c(
            Quote__c = quoteId,
            QuoteLineItemId__c = la.lineItemId,
            Product_Name__c = la.productName,
            Category__c = la.category,
            Sub_Category__c = la.subCategory,
            Strategy__c = strategy,
            Reason__c = reason,
            Current_Discount__c = la.effectiveDiscount.setScale(2),
            Recommended_Discount__c = recDiscount.setScale(2),
            Net_Increase__c = netIncrease.setScale(2),
            Applied__c = false
        );
    }

    private static Decimal calculateNetIncrease(LineAnalysis la, Decimal recommendedDiscount) {
        if (la.listPrice == null || la.listPrice == 0 || la.quantity == null) {
            return 0;
        }
        Decimal currentAmount = la.listPrice * la.quantity * (1 - la.effectiveDiscount / 100);
        Decimal recommendedAmount = la.listPrice * la.quantity * (1 - recommendedDiscount / 100);
        return recommendedAmount - currentAmount;
    }

    private static List<DealDesk_Recommendation__c> capRecommendations(
        List<DealDesk_Recommendation__c> recs, Integer maxRecs
    ) {
        Map<String, Integer> priorities = DealDeskConfig.getStrategyPriorities();

        // Step 1: pick one primary rec per line according to priority,
        // breaking ties by largest absolute Net Increase.
        Map<Id, DealDesk_Recommendation__c> primaryPerLine = new Map<Id, DealDesk_Recommendation__c>();
        for (DealDesk_Recommendation__c rec : recs) {
            DealDesk_Recommendation__c current = primaryPerLine.get(rec.QuoteLineItemId__c);
            if (current == null || beatsAsPrimary(rec, current, priorities)) {
                primaryPerLine.put(rec.QuoteLineItemId__c, rec);
            }
        }

        // Step 2: gather secondaries and sort by absolute Net Increase desc.
        List<DealDesk_Recommendation__c> secondary = new List<DealDesk_Recommendation__c>();
        for (DealDesk_Recommendation__c rec : recs) {
            if (primaryPerLine.get(rec.QuoteLineItemId__c) != rec) {
                secondary.add(rec);
            }
        }
        sortRecommendationsByImpactDesc(secondary);

        // Step 3: combine primaries + secondaries until cap reached.
        List<DealDesk_Recommendation__c> kept = new List<DealDesk_Recommendation__c>();
        kept.addAll(primaryPerLine.values());
        for (DealDesk_Recommendation__c rec : secondary) {
            if (kept.size() >= maxRecs) break;
            kept.add(rec);
        }
        if (kept.size() > maxRecs) {
            sortRecommendationsByImpactDesc(kept);
            List<DealDesk_Recommendation__c> trimmed = new List<DealDesk_Recommendation__c>();
            for (Integer i = 0; i < maxRecs; i++) {
                trimmed.add(kept[i]);
            }
            kept = trimmed;
        }
        return kept;
    }

    private static Boolean beatsAsPrimary(
        DealDesk_Recommendation__c challenger,
        DealDesk_Recommendation__c current,
        Map<String, Integer> priorities
    ) {
        Integer challengerRank = priorities.containsKey(challenger.Strategy__c)
            ? priorities.get(challenger.Strategy__c) : 99;
        Integer currentRank = priorities.containsKey(current.Strategy__c)
            ? priorities.get(current.Strategy__c) : 99;
        if (challengerRank != currentRank) {
            return challengerRank < currentRank;
        }
        Decimal a = challenger.Net_Increase__c == null ? 0 : Math.abs(challenger.Net_Increase__c);
        Decimal b = current.Net_Increase__c == null ? 0 : Math.abs(current.Net_Increase__c);
        return a > b;
    }

    private static void sortRecommendationsByImpactDesc(List<DealDesk_Recommendation__c> recs) {
        for (Integer i = 0; i < recs.size() - 1; i++) {
            for (Integer j = 0; j < recs.size() - 1 - i; j++) {
                Decimal a = recs[j].Net_Increase__c == null ? 0 : Math.abs(recs[j].Net_Increase__c);
                Decimal b = recs[j + 1].Net_Increase__c == null ? 0 : Math.abs(recs[j + 1].Net_Increase__c);
                if (a < b) {
                    DealDesk_Recommendation__c tmp = recs[j];
                    recs[j] = recs[j + 1];
                    recs[j + 1] = tmp;
                }
            }
        }
    }

    // === Narrative builders =================================================
    private static Map<String, List<LineAnalysis>> groupBySubCategory(List<LineAnalysis> lines) {
        Map<String, List<LineAnalysis>> grouped = new Map<String, List<LineAnalysis>>();
        for (LineAnalysis la : lines) {
            if (!grouped.containsKey(la.subCategory)) {
                grouped.put(la.subCategory, new List<LineAnalysis>());
            }
            grouped.get(la.subCategory).add(la);
        }
        return grouped;
    }

    private static Map<String, List<LineAnalysis>> groupByCategory(List<LineAnalysis> lines) {
        Map<String, List<LineAnalysis>> grouped = new Map<String, List<LineAnalysis>>();
        for (LineAnalysis la : lines) {
            if (!grouped.containsKey(la.category)) {
                grouped.put(la.category, new List<LineAnalysis>());
            }
            grouped.get(la.category).add(la);
        }
        return grouped;
    }

    private static String buildCategoryNarrative(
        String categoryLabel, List<LineAnalysis> lines,
        Map<String, List<LineAnalysis>> bySub, Decimal headerDiscount,
        List<DealDesk_Recommendation__c> recs, String currencyCode
    ) {
        if (lines == null || lines.isEmpty()) {
            return 'No ' + categoryLabel + ' line items in this quote.';
        }
        Decimal totalAmount = 0;
        Decimal totalEffectiveDiscount = 0;
        Decimal totalUnits = 0;
        for (LineAnalysis la : lines) {
            totalAmount += la.netTotal;
            totalEffectiveDiscount += la.effectiveDiscount;
            totalUnits += (la.quantity != null ? la.quantity : 0);
        }
        Decimal avgDiscount = lines.isEmpty()
            ? 0
            : (totalEffectiveDiscount / lines.size()).setScale(2);

        String s = 'Total ' + categoryLabel + ' is ' + currencyCode + ' '
            + totalAmount.setScale(2).format()
            + ' across ' + lines.size() + ' line(s) and '
            + totalUnits.setScale(0).intValue() + ' units. '
            + 'Average effective discount is ' + avgDiscount + '%'
            + (headerDiscount > 0
                ? ' (includes a header discount of ' + headerDiscount.setScale(2) + '%).'
                : '.');

        s += '\n\nSub-category mix:';
        for (DealDesk_Category__mdt cat : DealDeskConfig.getCategories()) {
            if (!bySub.containsKey(cat.MasterLabel)) continue;
            // Only show subcats that exist within this category bucket.
            Boolean anyInBucket = false;
            Decimal subTotal = 0;
            Integer count = 0;
            for (LineAnalysis la : bySub.get(cat.MasterLabel)) {
                if (la.category == categoryLabel) {
                    subTotal += la.netTotal;
                    count++;
                    anyInBucket = true;
                }
            }
            if (!anyInBucket) continue;
            s += '\n  - ' + cat.MasterLabel + ': ' + count
                + ' line(s), ' + currencyCode + ' ' + subTotal.setScale(2).format();
        }

        Integer relevantRecs = 0;
        for (DealDesk_Recommendation__c rec : recs) {
            if (rec.Category__c == categoryLabel) relevantRecs++;
        }
        if (relevantRecs > 0) {
            s += '\n\nThere are ' + relevantRecs
                + ' recommendation(s) on the Deal Desk Recommendations related list.';
        }
        return s;
    }

    private static String buildCommissionComment(
        Decimal currentTotal, Decimal newTotal,
        Decimal currentAttainment, Decimal newAttainment,
        Decimal currentCommission, Decimal newCommission,
        Decimal commissionRate, String currencyCode
    ) {
        return 'Current quote total amount is ' + currencyCode + ' ' + currentTotal.setScale(2).format()
            + '. With current attainment at ' + currentAttainment.setScale(1) + '% toward quota, '
            + 'payout remains at ' + commissionRate + '%. The current commission on this quote equals '
            + currencyCode + ' ' + currentCommission.format() + '.\n'
            + '- Revised Commission Calculation (with Recommendations): The new quote total amount after recommendations is '
            + currencyCode + ' ' + newTotal.setScale(2).format()
            + '. New attainment would be ' + newAttainment + '%, so payout remains at '
            + commissionRate + '%. The revised commission on this quote equals '
            + currencyCode + ' ' + newCommission.format() + '.';
    }

    private static String buildChatSummary(
        List<LineAnalysis> lines, Map<String, List<LineAnalysis>> byCategory,
        Map<String, List<LineAnalysis>> bySub, List<DealDesk_Recommendation__c> recs,
        Decimal totalIncrease, Decimal currentTotal, Decimal newTotal,
        Decimal currentAttainment, Decimal newAttainment,
        Decimal currentCommission, Decimal newCommission, Decimal headerDiscount,
        Decimal commissionRate, String currencyCode
    ) {
        String s = 'Here\'s the analysis of your quote. Would you like me to apply the recommended discounts?\n\n';
        s += '**Summary of Revenue Metrics and Recommendations**\n\n';

        // Revenue blocks per detected category.
        for (String cat : new List<String>{ 'OneTime', 'ARR', 'MRR', 'Usage' }) {
            if (!byCategory.containsKey(cat)) continue;
            List<LineAnalysis> catLines = byCategory.get(cat);
            Decimal catTotal = 0;
            Decimal catUnits = 0;
            for (LineAnalysis la : catLines) {
                catTotal += la.netTotal;
                catUnits += (la.quantity != null ? la.quantity : 0);
            }
            s += '**' + cat + ' Revenue**\n';
            s += '- Total ' + cat + ': ' + currencyCode + ' ' + catTotal.setScale(2).format()
                + ' across ' + catLines.size() + ' line(s) and '
                + catUnits.setScale(0).intValue() + ' units.\n';
            if (cat == 'OneTime' && headerDiscount > 0) {
                s += '- Header discount applied flat: ' + headerDiscount.setScale(2) + '%.\n';
            }
            s += '- Sub-category breakdown:\n';
            for (DealDesk_Category__mdt subCat : DealDeskConfig.getCategories()) {
                if (!bySub.containsKey(subCat.MasterLabel)) continue;
                Decimal subTotal = 0;
                Integer count = 0;
                for (LineAnalysis la : bySub.get(subCat.MasterLabel)) {
                    if (la.category == cat) {
                        subTotal += la.netTotal;
                        count++;
                    }
                }
                if (count == 0) continue;
                s += '   - ' + subCat.MasterLabel + ': ' + count
                    + ' line(s), ' + currencyCode + ' ' + subTotal.setScale(2).format() + '\n';
            }
            s += '\n';
        }

        if (!recs.isEmpty()) {
            Map<String, List<DealDesk_Recommendation__c>> byStrategy =
                new Map<String, List<DealDesk_Recommendation__c>>();
            for (DealDesk_Recommendation__c rec : recs) {
                if (!byStrategy.containsKey(rec.Strategy__c)) {
                    byStrategy.put(rec.Strategy__c, new List<DealDesk_Recommendation__c>());
                }
                byStrategy.get(rec.Strategy__c).add(rec);
            }
            for (String strat : new List<String>{ 'Header Reallocation', 'Volume Bonus',
                                                  'Hero Pricing', 'Margin Protection',
                                                  'Stock Alignment', 'Bundle Optimization',
                                                  'Compliance' }) {
                if (!byStrategy.containsKey(strat)) continue;
                s += 'Recommendations - ' + strat + '\n';
                Decimal stratIncrease = 0;
                for (DealDesk_Recommendation__c rec : byStrategy.get(strat)) {
                    Decimal inc = rec.Net_Increase__c == null ? 0 : rec.Net_Increase__c;
                    stratIncrease += inc;
                    s += '- ' + rec.Product_Name__c + ' ('
                        + rec.QuoteLineItemId__c + '): current '
                        + (rec.Current_Discount__c == null ? '0' : rec.Current_Discount__c.setScale(2).format())
                        + '% -> recommended '
                        + (rec.Recommended_Discount__c == null ? '0' : rec.Recommended_Discount__c.setScale(2).format())
                        + '%, Net Increase: ' + currencyCode + ' ' + inc.setScale(2).format() + '.\n';
                }
                s += '- Net Amount Increase if Followed: ' + currencyCode + ' '
                    + stratIncrease.setScale(2).format() + '.\n\n';
            }
        }

        s += 'Commission Impact\n';
        s += '- Current Commission Calculation: The current quote total amount is '
            + currencyCode + ' ' + currentTotal.setScale(2).format()
            + '. With current attainment at ' + currentAttainment.setScale(1) + '% toward quota, '
            + 'payout remains at ' + commissionRate + '%. The current commission on this quote equals '
            + currencyCode + ' ' + currentCommission.format() + '.\n';
        s += '- Revised Commission Calculation (with Recommendations): The new quote total amount after recommendations is '
            + currencyCode + ' ' + newTotal.setScale(2).format()
            + '. New attainment would be ' + newAttainment + '%, so payout remains at '
            + commissionRate + '%. The revised commission on this quote equals '
            + currencyCode + ' ' + newCommission.format() + '.\n\n';

        s += 'I\'ve created ' + recs.size()
            + ' recommendation(s) on the **Deal Desk** tab -> **Deal Desk Recommendations** related list. '
            + 'Each one shows Strategy, Reason, Current vs Recommended discount, Net Increase, and an Applied flag.\n\n';
        s += 'If you\'d like, I can apply these recommended discounts to the quote now. Would you like me to apply them?';
        return s;
    }

    // === Inner type =========================================================
    public class LineAnalysis {
        public Id lineItemId;
        public String productName;
        public String productCode;
        public String category;
        public String subCategory;
        public Boolean isHero = false;
        public Decimal lineDiscount;
        public Decimal effectiveDiscount;
        public Decimal netTotal;
        public Decimal quantity;
        public Decimal listPrice;
        public Decimal unitPrice;
        public Decimal stock;
    }
}

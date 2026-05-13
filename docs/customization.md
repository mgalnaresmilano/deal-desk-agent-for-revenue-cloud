# Customization

Everything that used to be hardcoded in the original Makito demo Apex now
lives in three Custom Metadata Types. Edit the records under
[../force-app/main/default/customMetadata/](../force-app/main/default/customMetadata/)
and redeploy with:

```bash
sf project deploy start --source-dir force-app --target-org <YOUR_ALIAS>
```

No Apex changes required.

## 1. Tune the policy

Edit
[`DealDesk_Policy.Default.md-meta.xml`](../force-app/main/default/customMetadata/DealDesk_Policy.Default.md-meta.xml).

| Field | Default | What it controls |
|---|---:|---|
| `Currency_Code__c` | `EUR` | Currency code prepended to all numeric values returned to the agent |
| `ARR_Discount_Threshold__c` | `25.0` | % above which an ARR line trips the policy |
| `MRR_Discount_Threshold__c` | `20.0` | % above which an MRR line trips the policy |
| `OneTime_Discount_Threshold__c` | `1.0` | OneTime baseline discount |
| `ARR_Recommended_Discount__c` | `12.0` | Recommended ARR discount when the policy is tripped |
| `MRR_Recommended_Discount__c` | `10.0` | Recommended MRR discount when the policy is tripped |
| `OneTime_Recommended_Discount__c` | `0.5` | Recommended OneTime discount |
| `Volume_Bonus_Threshold__c` | `250` | Quantity that unlocks the Volume Bonus strategy |
| `Volume_Bonus_Discount__c` | `0.5` | Discount applied by Volume Bonus |
| `Stock_Alignment_Ratio__c` | `0.80` | If `Quantity / stock` is above this, Stock Alignment kicks in |
| `Stock_Field_API_Name__c` | _(blank)_ | API name of the stock field on QuoteLineItem (e.g. `Stock_Quantity__c`). Leave blank to disable Stock Alignment |
| `Commission_Payout_Rate__c` | `7.2` | Commission percentage used in the chat summary |
| `Current_Attainment_Percentage__c` | `48.0` | Sales rep attainment percentage used to compute new attainment |
| `Max_Recommendations__c` | `8` | Cap on recommendations per quote |
| `Hero_Pricing_Min_Net_Total__c` | `500` | Minimum line `TotalPrice` for Hero Pricing to fire |
| `Margin_Protection_Max_List_Price__c` | `1.00` | Max list price for Margin Protection to fire |
| `Compliance_Threshold_Multiplier__c` | `5` | Compliance fires when discount > `OneTime_Threshold * Multiplier` |

> The analyzer falls back to the same defaults if no `Default` record is
> deployed yet, so the agent never crashes on a fresh org.

## 2. Add a new product category

Add a new `DealDesk_Category.<MyCategory>.md-meta.xml`. Example:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<CustomMetadata xmlns="http://soap.sforce.com/2006/04/metadata" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
    <label>SaaS Modules</label>
    <protected>false</protected>
    <values>
        <field>Display_Order__c</field>
        <value xsi:type="xsd:double">8.0</value>
    </values>
    <values>
        <field>Hero_Keywords__c</field>
        <value xsi:type="xsd:string">enterprise,premium</value>
    </values>
    <values>
        <field>Is_Hero_Category__c</field>
        <value xsi:type="xsd:boolean">true</value>
    </values>
    <values>
        <field>Keywords__c</field>
        <value xsi:type="xsd:string">module,saas,license,seat,subscription</value>
    </values>
    <values>
        <field>Selling_Model_Category__c</field>
        <value xsi:type="xsd:string">ARR</value>
    </values>
</CustomMetadata>
```

- `Keywords__c` is a CSV (case-insensitive) matched against the
  `Product2.Name`. The first category that matches wins.
- `Hero_Keywords__c` lets you mark a subset of products as hero SKUs even
  when `Is_Hero_Category__c` is false.
- `Selling_Model_Category__c` decides the revenue bucket (`OneTime` / `ARR` /
  `MRR` / `Usage`). Use `Auto` to let `PricebookEntry.ProductSellingModel.SellingModelType`
  drive the mapping.

If you add a brand-new sub-category that is not in the
`DealDesk_Recommendation__c.Sub_Category__c` picklist, also add the value
to the picklist (the Sub Category picklist is unrestricted, so it accepts
any value, but adding it explicitly keeps reports clean).

## 3. Reorder or disable strategies

Edit the `DealDesk_Strategy_Priority.<Name>.md-meta.xml` records:

```xml
<values>
    <field>Active__c</field>
    <value xsi:type="xsd:boolean">false</value>
</values>
<values>
    <field>Priority__c</field>
    <value xsi:type="xsd:double">3.0</value>
</values>
```

`DealDeskApplyRecommendations` only loads strategies where `Active__c =
true`. Deactivating a strategy here does NOT prevent the analyzer from
creating recommendation records of that type — it just means they will not
be selected as primary when applying. To skip a strategy entirely, also
remove it from `DealDeskAnalyzer.generateRecommendations()`.

## 4. Override the policy at runtime (advanced)

`DealDeskConfig` exposes `@TestVisible` setters
(`overridePolicy`, `overrideCategories`, `overridePriorities`) that you can
use from a test class or from a custom invocable that wants per-account
behavior. Production callers should not rely on this — adjust the CMT
records instead.

## 5. Use a different Quote analysis surface

The 4 LongTextArea fields on `Quote` (`DealDesk_*_Comments__c`) are
purely cosmetic. If you do not want to land them on Quote, comment out
the `update new Quote(...)` block in `DealDeskAnalyzer.analyzeQuote()` and
remove the 4 `field-meta.xml` files plus their references in the two
permission sets.

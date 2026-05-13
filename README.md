# Deal Desk Agent for Revenue Cloud

A reusable Salesforce DX project that ships a complete **Agentforce Deal Desk
agent** for Salesforce Revenue Cloud. It analyzes Quotes, classifies line
items by configurable category, runs a 7-strategy discount recommendation
engine, calculates commission impact, and applies the recommended discounts
to the Quote with a single chat command.

> Drop the `force-app/` folder into any Revenue Cloud + Agentforce-enabled
> org with `sf project deploy start` and the agent is ready to use.
> Tune thresholds, currencies, categories and keywords through Custom
> Metadata Type records — no Apex changes required.

## What you get

| Artifact | Purpose |
|---|---|
| `DealDeskAnalyzer.cls` (Apex) | `@InvocableMethod` `Score Quote for Deal Desk` |
| `DealDeskApplyRecommendations.cls` (Apex) | `@InvocableMethod` `Apply Deal Desk Recommendations` |
| `DealDeskConfig.cls` (Apex) | Cached fachada over the 3 CMT types |
| `DealDesk_Recommendation__c` | Master-Detail child of `Quote` (12 fields) |
| `DealDesk_*_Comments__c` on `Quote` | 4 LongTextArea fields with the analysis narrative |
| `DealDesk_Policy__mdt` | Thresholds, currency, commission rate, max recs |
| `DealDesk_Category__mdt` | 8 seeded categories + keywords (extensible) |
| `DealDesk_Strategy_Priority__mdt` | Priority order of the 7 strategies |
| `Deal_Desk_Agent.genAiPlugin` | The Agentforce topic |
| 2 `genAiFunction` | Bind the Apex actions to the plugin |
| 2 Permission Sets | `Deal_Desk_Agent` (full CRUD), `DealDesk_Recommendations_Access` (FLS only) |

## Strategies shipped

The recommendation engine runs all of these per quote line and picks the
best one per line by configurable priority:

| # | Strategy | Trigger |
|---|---|---|
| 1 | Volume Bonus | Quantity above policy threshold (default 250 units) |
| 2 | Header Reallocation | Header-level discount can be trimmed back to a safe target |
| 3 | Compliance | Effective discount exceeds policy threshold (default `OneTime_Threshold * Multiplier`) |
| 4 | Stock Alignment | Quantity consumes too high a share of available stock (optional, requires `Stock_Field_API_Name__c`) |
| 5 | Margin Protection | Low-ticket items (default ≤ 1.00 list) cannot tolerate any discount |
| 6 | Hero Pricing | Premium hero SKUs ≥ policy `Hero_Pricing_Min_Net_Total__c` should remove discount and uplift list price |
| 7 | Bundle Optimization | Bundles already encapsulate discount; flatten the bundle line itself |

## Prerequisites

- Salesforce org with **Revenue Cloud** licenses provisioned
  (Quote / QuoteLineItem with `PricebookEntry.ProductSellingModel`).
- **Agentforce / Einstein GPT** enabled (`Setup → Einstein → Generative AI` and
  `Setup → Agents`).
- Salesforce CLI (`sf`) v2.x installed.
- API version **66.0** (Spring '26) or higher.

## Install

```bash
git clone https://github.com/mgalnaresmilano/deal-desk-agent-for-revenue-cloud.git
cd deal-desk-agent-for-revenue-cloud
sf project deploy start --source-dir force-app --target-org <YOUR_ALIAS>
sf org assign permset --name Deal_Desk_Agent --target-org <YOUR_ALIAS>
sf org assign permset --name DealDesk_Recommendations_Access --target-org <YOUR_ALIAS>
```

Then add the topic from `Deal_Desk_Agent.genAiPlugin` to a new or existing
Agentforce agent — see [docs/agent-setup.md](docs/agent-setup.md).

## Try it

1. Run the helper to provision a sample Quote:

   ```bash
   sf apex run -f scripts/apex/createSampleQuote.apex --target-org <YOUR_ALIAS>
   ```

   Note the printed Quote Id.

2. Open Agentforce in the org and prompt:

   > Score the quote `<QUOTE_ID>` for Deal Desk.

3. After reviewing the response, ask:

   > Apply the recommended discounts to that quote.

The chat will report how many lines were updated; the
**Deal Desk Recommendations** related list on the Quote shows the records
flipping from `Pending` to `Applied`.

## Customization

Everything that used to be hardcoded lives now in CMT records under
[force-app/main/default/customMetadata/](force-app/main/default/customMetadata/).
See [docs/customization.md](docs/customization.md) for recipes on:

- Tuning the policy thresholds, commission rate or currency.
- Adding a new product category and its keywords.
- Reordering / disabling strategies.
- Pointing the Stock Alignment strategy to your own stock field on
  `QuoteLineItem`.

## Architecture

See [docs/architecture.md](docs/architecture.md) for the runtime flow,
the data model, and a sequence diagram of the Score → Recommend → Apply
loop.

## License

[MIT](LICENSE).

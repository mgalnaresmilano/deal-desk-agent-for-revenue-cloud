# Agent Setup

Once you have deployed the metadata in `force-app/` and assigned the
permission sets, you still need to wire the `Deal_Desk_Agent` plugin into
an actual Agentforce agent. There are two paths.

## Option A: Add the topic to an existing agent

1. Open `Setup → Agentforce Studio → Agents` and select the agent that
   should gain Deal Desk skills.
2. Click `New Topic → From Plugin → Deal_Desk_Agent`.
3. Confirm the topic shows the two actions:
   - `Score Quote for Deal Desk`
   - `Apply Deal Desk Recommendations`
4. Activate the agent version.
5. Make sure the Agentforce running user has both
   `Deal_Desk_Agent` and `DealDesk_Recommendations_Access` permission sets
   assigned (in addition to the Agentforce default permissions).

## Option B: Build a dedicated Deal Desk agent

1. `Setup → Agentforce Studio → Agents → New Agent`.
2. Name: `Deal Desk Agent`. Type: `Service Agent` or `Internal Copilot`.
3. Add the topic from `Deal_Desk_Agent` plugin.
4. Optional: tweak the persona / tone in the agent header (the topic
   instructions in this repo cover the Deal Desk workflow specifically).
5. Activate and assign to the right users.

## Verify in Agentforce

Open Agentforce in the org (Lightning topbar -> Einstein bot icon) and
prompt:

> Score the quote `<QUOTE_ID>` for Deal Desk.

You should see the structured response with:

- Revenue per category (OneTime / ARR / MRR / Usage)
- Sub-category breakdown
- Recommendations grouped by Strategy
- Commission Impact (current vs revised)

Then:

> Apply the recommended discounts.

The agent must reply with `Applied recommended discounts to N of M lines.`
and the **Deal Desk Recommendations** related list on the Quote should
now show those records as `Applied`.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `INVALID_FIELD: No such column DealDesk_ARR_Comments__c on Quote` | Quote fields not deployed | Re-run `sf project deploy start --source-dir force-app/main/default/objects/Quote` |
| Agent does not see the actions | Topic not activated, or running user missing perm set | Activate agent version, assign `Deal_Desk_Agent` perm set to the running user |
| `FIELD_INTEGRITY_EXCEPTION on QuoteLineItem.Discount` | Other automation is writing `UnitPrice` in the same DML | The apply class only updates `Discount`; check Flows / triggers in your org for conflicts |
| Empty `Volume Bonus` strategy | Quantities below `Volume_Bonus_Threshold__c` | Lower the threshold in `DealDesk_Policy.Default.md-meta.xml` |
| `Stock Alignment` never fires | `Stock_Field_API_Name__c` is blank or the field does not exist on QuoteLineItem | Set the policy field to your stock field API name |

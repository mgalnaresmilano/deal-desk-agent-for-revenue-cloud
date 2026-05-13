# Architecture

## Component overview

```mermaid
flowchart LR
    User["Sales rep / Agentforce user"] --> Plugin["Deal_Desk_Agent.genAiPlugin"]
    Plugin --> ScoreFn["Score_Quote_Deal_Desk genAiFunction"]
    Plugin --> ApplyFn["Apply_Deal_Desk_Recommendations genAiFunction"]
    ScoreFn --> Analyzer["DealDeskAnalyzer.cls"]
    ApplyFn --> Apply["DealDeskApplyRecommendations.cls"]
    Analyzer --> Config["DealDeskConfig.cls"]
    Apply --> Config
    Config --> Policy["DealDesk_Policy__mdt"]
    Config --> Category["DealDesk_Category__mdt"]
    Config --> Strategy["DealDesk_Strategy_Priority__mdt"]
    Analyzer --> Quote[("Quote + DealDesk_*_Comments__c")]
    Analyzer --> QLI[("QuoteLineItem")]
    Analyzer --> Rec[("DealDesk_Recommendation__c (M-D Quote)")]
    Apply --> QLI
    Apply --> Rec
```

## Data model

```mermaid
classDiagram
    class Quote {
        +Discount
        +GrandTotal
        +TotalPrice
        +DealDesk_ARR_Comments__c
        +DealDesk_MRR_Comments__c
        +DealDesk_OneTime_Comments__c
        +DealDesk_Commission_Comments__c
    }
    class QuoteLineItem {
        +Quantity
        +ListPrice
        +UnitPrice
        +Discount
        +TotalPrice
        +PricebookEntry.ProductSellingModel.SellingModelType
    }
    class DealDesk_Recommendation__c {
        +Quote__c (M-D)
        +QuoteLineItemId__c
        +Product_Name__c
        +Category__c
        +Sub_Category__c
        +Strategy__c
        +Reason__c
        +Current_Discount__c
        +Recommended_Discount__c
        +Net_Increase__c
        +Applied__c
        +Status__c (formula)
    }
    Quote "1" --> "*" QuoteLineItem
    Quote "1" --> "*" DealDesk_Recommendation__c
    QuoteLineItem "1" -.-> "*" DealDesk_Recommendation__c : QuoteLineItemId__c
```

## Score sequence

```mermaid
sequenceDiagram
    participant U as User
    participant A as Agentforce
    participant Score as Score_Quote_Deal_Desk
    participant Analyzer as DealDeskAnalyzer
    participant Cfg as DealDeskConfig
    participant DB as Salesforce DB

    U->>A: "Score quote 0Q0xxx for Deal Desk"
    A->>Score: invoke(quoteId)
    Score->>Analyzer: analyzeQuote(quoteId)
    Analyzer->>Cfg: getPolicy() / getCategories() / getStrategyPriorities()
    Cfg-->>Analyzer: cached CMT records
    Analyzer->>DB: SELECT Quote, QuoteLineItem
    Analyzer->>DB: DELETE existing DealDesk_Recommendation__c
    Analyzer->>Analyzer: classify + run 7 strategies
    Analyzer->>Analyzer: dedupe + cap to Max_Recommendations
    Analyzer->>DB: INSERT DealDesk_Recommendation__c
    Analyzer->>DB: UPDATE Quote.DealDesk_*_Comments__c
    Analyzer-->>Score: chat summary
    Score-->>A: chat summary
    A-->>U: render summary + ask "apply?"
```

## Apply sequence

```mermaid
sequenceDiagram
    participant U as User
    participant A as Agentforce
    participant Apply as Apply_Deal_Desk_Recommendations
    participant Cls as DealDeskApplyRecommendations
    participant Cfg as DealDeskConfig
    participant DB as Salesforce DB

    U->>A: "Yes, apply them."
    A->>Apply: invoke(quoteId)
    Apply->>Cls: applyRecommendations(quoteId)
    Cls->>DB: SELECT DealDesk_Recommendation__c (Applied=false)
    Cls->>Cfg: getStrategyPriorities()
    Cfg-->>Cls: priority map
    Cls->>Cls: pick best rec per line by priority
    Cls->>DB: UPDATE QuoteLineItem (Discount only)
    Cls->>DB: UPDATE DealDesk_Recommendation__c (Applied=true)
    Cls-->>Apply: confirmation message
    Apply-->>A: confirmation
    A-->>U: "Applied N of M lines."
```

## Why CMT (and not Custom Settings)

Custom Metadata Types ship the runtime configuration as **deployable
metadata**, so the same `force-app/` works in any org out of the box. They
can be queried in `with sharing` Apex without consuming SOQL governor limits
inside the cached path (`DealDeskConfig` issues at most 3 queries per
transaction, and only the first time they are used).

## RLM-specific contract

`DealDeskApplyRecommendations` only writes the `Discount` field on
`QuoteLineItem`. Updating `Discount` and `UnitPrice` (or `TotalPrice`) in
the same DML triggers `FIELD_INTEGRITY_EXCEPTION` in Revenue Cloud or
silently zeroes both fields. The Pricing Engine recomputes the rest of the
waterfall (Subtotal, GrandTotal) on the next view of the quote when Instant
Pricing fires.

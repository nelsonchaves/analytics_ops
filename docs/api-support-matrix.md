# API support matrix

This matrix describes Analytics Ops 0.3.0—not every method Google exposes.

| State | Meaning |
| --- | --- |
| Managed | Read and safely create/update within the stated limit |
| Audited | Read-only |
| Experimental | Explicitly declared, but Alpha behavior is isolated and may change |
| Manual | Reported as an operator checklist |
| Unsupported | Deliberately outside the public contract |

| Capability | State | Exact 0.3.0 behavior |
| --- | --- | --- |
| Account/property discovery | Audited | Lists accessible summaries without requiring configuration |
| Data-stream discovery | Audited | Lists web, Android, and iOS streams without requiring configuration |
| Web stream default URI | Managed | Updates an existing web stream |
| Stream create/delete | Unsupported | Missing streams become findings |
| Data retention | Managed | Reads and updates supported periods/reset behavior |
| Key events | Managed | Reads and creates missing events; no delete |
| Custom dimensions | Managed | Reads, creates, and updates display name/description; user ads flag where supported |
| Custom metrics | Managed | Reads and creates with explicit currency-data classification; updates display name/description |
| Standard Data API reports | Audited | Immutable definitions and normalized results |
| Realtime Data API reports | Audited | Immutable definitions and normalized results |
| Saved/custom report recipes | Audited | Strict YAML or bounded CLI definitions; property metadata and compatibility checked before execution |
| Report metadata/compatibility | Audited | Property-aware field search and Google's `checkCompatibility` result |
| Paginated CSV export | Audited | Streaming, atomic mode-0600 export with spreadsheet protection and a 1,000,000-row hard cap |
| Batched overview | Audited | Five bounded standard reports through one `batchRunReports` call |
| Friendly report aliases | Audited | `traffic` and `landing-pages` resolve to stable canonical recipes |
| Date overrides and comparison | Audited | Bounded complete-day or absolute ranges, with an equal preceding period |
| Analytics health | Audited | Deterministic traffic, event, acquisition, quota, and configuration-drift checks |
| Multi-property portfolio | Audited | Totals, arbitrary reports, and health across named profiles/connections; bounded concurrency and isolated failures |
| Local MCP tools | Audited | 21 read-only discovery, audit, reporting, health, governance, portfolio, BigQuery, and funnel tools |
| MCP mutation | Unsupported | No plan, apply, create, update, delete, or archive tool exists |
| Enhanced Measurement | Experimental | Read-only per-web-stream governance audit plus validated declaration; no mutation |
| Google Signals | Experimental | Validated declaration and finding only; no mutation |
| Consent coverage | Manual | Must be verified in tagging/consent systems |
| Ads-personalization regions | Manual | Not inferred from similarly named API fields |
| Stream data redaction | Experimental | Reads email/query redaction settings and audits explicit expectations; no mutation |
| Reporting identity/attribution | Experimental | Read-only normalized snapshot; identity can be audited |
| Channel groups/calculated metrics | Experimental | Lists resources and audits expected display names; no mutation |
| Event create/edit rules | Experimental | Lists rules under each web stream and audits expected names; no mutation |
| BigQuery links | Experimental | Lists existing links and can require at least one; no create/update/delete |
| Change history | Experimental | Bounded account/property request; omits actor email and full before/after resources |
| Data Access report | Experimental | Aggregate `accessDateHour` and Data API token usage only; requires GA4 Administrator |
| GA4 BigQuery export queries | Experimental | Optional official client, fixed SELECT recipes, dry run, mandatory byte cap, bounded results |
| Ordered funnels | Experimental | Optional aggregate BigQuery sequence over 2–10 configured event steps; no user identifiers returned |
| User-provided data setting | Unsupported | Not read or changed |
| Audiences and expanded datasets | Unsupported | Alpha, outside 0.3.0 |
| Google Ads, AdSense, DV360, SA360 links | Unsupported | Not read or changed |
| Access bindings | Unsupported | Not read or changed |
| BigQuery arbitrary SQL | Unsupported | No public Ruby, CLI, or MCP arbitrary-SQL input |
| Measurement Protocol secrets/events | Unsupported | Never managed |
| Account/property/stream deletion | Unsupported | No destructive path |

Google marks some Admin API capabilities as Alpha and warns that Alpha
contracts may break. Analytics Ops never labels a capability managed merely
because a generated class exists. The supported operations above have
executable protobuf-coercion contract specs against the pinned official Ruby
clients. Optional BigQuery support is labeled experimental for a different
reason: it has a separate dependency, permissions, export prerequisite, and
query cost even though every template is read-only and capped.

References:

- [Google Analytics Admin API overview](https://developers.google.com/analytics/devguides/config/admin/v1)
- [Google Analytics Data API](https://developers.google.com/analytics/devguides/reporting/data/v1)
- [Google Analytics Admin API changelog](https://developers.google.com/analytics/devguides/config/admin/v1/changelog)

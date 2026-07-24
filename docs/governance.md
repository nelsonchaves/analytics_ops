# Governance checks

Governance commands read broader GA4 administration settings. They are
experimental because Google exposes several of these resources through its
Alpha Admin API. They do not change GA4.

Normal reporting does not require this feature.

## Governance audit

```bash
analytics-ops governance
analytics-ops governance --json
```

The snapshot includes:

- Enhanced Measurement and data-redaction settings for each web stream
- reporting identity and attribution settings
- channel groups and calculated metrics
- event create and edit rules for each web stream
- existing BigQuery links

Add only the expectations you care about:

```yaml
profiles:
  production:
    property_id: "123456789"

    governance:
      experimental: true
      enhanced_measurement_required: true
      email_redaction_required: true
      query_parameter_redaction_required: true
      reporting_identity: blended
      bigquery_link_required: true
      expected_channel_groups:
        - Primary channel group
      expected_calculated_metrics:
        - Average order value
      expected_event_create_rules:
        - purchase_completed
      expected_event_edit_rules:
        - Normalize campaign
```

`experimental: true` is required so Alpha behavior is never enabled by
accident. Exit status `2` means a configured expectation did not match.

## Change history

```bash
analytics-ops changes
```

Google requires the `analytics.edit` OAuth scope to read change history even
though this command performs no write. Analytics Ops requests that scope only
for this command and guarded `apply`.

The result is deliberately de-identified. It returns the time, actor type,
changed resource, and action. It omits user email addresses and full
before/after resource bodies. Up to 100 recent events from the previous 30
days are requested.

## Aggregate Data API access

```bash
analytics-ops access
```

This requests only `accessDateHour` and
`dataApiQuotaPropertyTokensConsumed`. Those aggregate fields work with
ordinary GA4 properties and do not request user email or IP address.

Google limits Data Access reports to GA4 Administrators. A Viewer or Editor
service account may therefore receive a permission error for this one command.
Normal reports, health, audit, and governance do not need Administrator.

## Safety and limitations

- These commands never create, update, delete, or reorder resources.
- Event rules are read from each web stream, not from the property root.
- Alpha methods can change or disappear in a future Google client.
- A failed capability stops the governance snapshot instead of pretending the
  missing data is compliant.
- `apply` does not manage any of these experimental settings.

Official references:

- [Admin API overview](https://developers.google.com/analytics/devguides/config/admin/v1)
- [Change history](https://developers.google.com/analytics/devguides/config/admin/v1/rest/v1alpha/accounts/searchChangeHistoryEvents)
- [Data Access reports](https://developers.google.com/analytics/devguides/config/admin/v1/access-api)

# Configuration

Analytics Ops reads strict, versioned YAML. The file describes desired GA4
state; it never contains credentials.

For the normal first run, let setup create the file after you choose a
property:

```bash
analytics-ops setup --service-account /absolute/path/to/service-account.json
```

Setup writes only a quoted property ID under the selected profile. It reuses a
matching profile, safely appends a missing profile, and fills the untouched
Rails-generator placeholder. It will not overwrite an existing profile that
targets another property.

```bash
analytics-ops setup --profile client_b --connection client_b
```

## Smallest valid file

```yaml
version: 1

profiles:
  production:
    property_id: "123456789"
```

Numeric identifiers must stay quoted. `property_id` is a GA4 property ID,
not account ID `100000001`, stream ID `987654321`, or measurement ID
`G-EXAMPLE1`.

Use it with:

```bash
analytics-ops doctor
analytics-ops audit
```

The default path is `config/analytics_ops.yml`; the default profile is
`production`. Change them with `--config` and `--profile`.

## Managed-settings example

All identifiers below are fake:

```yaml
version: 1

profiles:
  production:
    property_id: "${GA4_PROPERTY_ID}"

    streams:
      web:
        stream_id: "${GA4_STREAM_ID}"
        default_uri: "https://www.example.test"

        # Accepted only as an explicit experimental declaration.
        # Version 0.3.0 reports a finding and does not apply this setting.
        enhanced_measurement:
          enabled: true
          experimental: true

    retention:
      event_data: 14_months
      user_data: 14_months
      reset_on_new_activity: false

    key_events:
      - calculation_completed

    custom_dimensions:
      - parameter_name: calculator_slug
        display_name: Calculator slug
        description: Published calculator identifier
        scope: event

      - parameter_name: customer_segment
        display_name: Customer segment
        description: Broad non-sensitive segment
        scope: user
        disallow_ads_personalization: true

    custom_metrics:
      - parameter_name: estimate_total
        display_name: Estimate total
        description: Non-sensitive calculated estimate
        scope: event
        measurement_unit: currency
        # Google requires currency metrics to be classified explicitly.
        restricted_metric_types:
          - revenue_data

    # Checklist findings only; Analytics Ops does not claim to manage these.
    manual_requirements:
      - email_redaction_enabled
      - consent_mode_reviewed

    # Explicit declaration only in 0.3.0; never silently applied.
    google_signals:
      state: disabled
      experimental: true
```

## Managed fields

### Streams

`streams` is keyed by a local readable name. Each entry requires a numeric
`stream_id`. For a web stream, `default_uri` may be an absolute HTTP or
HTTPS URI without embedded credentials. Analytics Ops can update an existing
web stream URI; it does not automatically create or delete streams.
Two local stream names cannot target the same `stream_id`; that ambiguity is
rejected while loading configuration.

### Retention

All three fields are required when `retention` is present:

- `event_data`: `2_months`, `14_months`, `26_months`, `38_months`, or
  `50_months`
- `user_data`: `2_months` or `14_months`
- `reset_on_new_activity`: `true` or `false`

The 26-, 38-, and 50-month event periods are available only to Analytics 360
properties. Google does not allow those periods for user data, so Analytics
Ops rejects them locally. An API rejection for an ineligible event period is
returned as a typed error; the gem never substitutes a different period.

### Key events

`key_events` is a unique list of event names. Missing events are created with
`once_per_event` counting. Existing key events are not deleted or renamed.

### Custom dimensions

Required fields are `parameter_name`, `display_name`, and `scope`.
Supported scopes are `event`, `user`, and `item`.
`disallow_ads_personalization` is valid only for user-scoped dimensions.
Display names must start with a letter and contain only letters, numbers,
spaces, and underscores, matching Google's create/update contract.

Identity is `scope + parameter_name`; display name and description are
mutable. Immutable conflicts are findings, not automatic replacement.

### Custom metrics

Required fields are `parameter_name`, `display_name`, and
`scope: event`. Units are:

`standard`, `currency`, `feet`, `meters`, `kilometers`, `miles`,
`milliseconds`, `seconds`, `minutes`, and `hours`.

A `currency` metric also requires `restricted_metric_types` containing
`cost_data`, `revenue_data`, or both. This classification controls restricted
data access in Google Analytics, so Analytics Ops never guesses it. The field
must be omitted or empty for non-currency metrics.

Identity is `parameter_name`. Scope, unit, and restricted-data classification
are treated as immutable; Analytics Ops will not archive and recreate a
conflicting metric.

## Optional reporting and organization fields

These fields improve reporting but do not create an ordinary mutation plan.

### Labels

Labels help identify profiles in a multi-property portfolio:

```yaml
labels:
  client: Example client
  brand: Example store
  region: North America
```

A profile can contain up to 16 short label pairs. Labels are local and are
never written to Google.

### Saved reports

Save a reusable Data API definition:

```yaml
reports:
  purchases_by_country:
    dimensions: [country, eventName]
    metrics: [eventCount, totalUsers]
    dimension_filter:
      field: eventName
      match_type: exact
      value: purchase
    order_bys:
      - metric: eventCount
        desc: true
    limit: 500
```

`kind` defaults to `standard`. Standard reports default to the previous 28
complete days. A realtime recipe uses `kind: realtime` and cannot contain date
ranges or offsets.

Definitions can contain nested boolean filters, in-list and null filters,
numeric comparisons, up to four date ranges, and up to ten order clauses.
Runtime validation is stricter than YAML shape alone: filters and ordering
must reference selected fields. See [Reports](reports.md).

### Health policy

```yaml
health:
  expected_events: [page_view, purchase]
  minimum_sessions: 100
  traffic_drop_percent: 40
  key_event_drop_percent: 30
  unassigned_percent: 10
  not_set_percent: 10
```

Every field is optional. See [Analytics health](health.md) for defaults and
meaning.

## Optional experimental read features

Experimental sections require the literal acknowledgement
`experimental: true`. They never become ordinary plan operations.

### Governance

```yaml
governance:
  experimental: true
  enhanced_measurement_required: true
  email_redaction_required: true
  reporting_identity: blended
  bigquery_link_required: true
  expected_channel_groups:
    - Primary channel group
```

The governance command reads Alpha Admin resources and checks only the
expectations present here. See [Governance checks](governance.md).

### BigQuery and funnels

```yaml
bigquery:
  experimental: true
  project_id: example-analytics-project
  dataset: analytics_123456789
  location: US
  maximum_bytes_billed: 1000000000

funnels:
  checkout:
    experimental: true
    steps:
      - name: Viewed product
        event_name: view_item
      - name: Purchased
        event_name: purchase
```

BigQuery is an optional dependency and every query is cost-capped. Funnel
names are local. Each funnel has 2 through 10 unique, ordered steps. See
[BigQuery reports and funnels](bigquery.md).

## Environment variables

Only the literal form `${UPPER_CASE_NAME}` is expanded, and interpolation
happens after safe YAML parsing:

```bash
export GA4_PROPERTY_ID=123456789
export GA4_STREAM_ID=987654321
analytics-ops doctor
```

Missing or malformed variables fail validation. There is no ERB, command
execution, YAML alias support, or Ruby-object deserialization.

## Strict safety rules

- The file is limited to 1 MiB.
- YAML nesting is bounded and duplicate mapping keys are rejected.
- Unknown fields fail closed.
- Secret-shaped fields and credential-shaped values fail closed.
- Numeric identifiers must be YAML strings.
- User-visible strings reject control characters.
- Duplicate resource identities fail validation.
- Configuration loading never contacts Google.

The machine-readable contract is
[configuration-schema-v1.json](configuration-schema-v1.json). Print the same
schema from the installed gem with:

```bash
analytics-ops schema --format json
```

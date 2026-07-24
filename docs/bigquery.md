# Optional BigQuery reports and funnels

You do not need BigQuery for normal Analytics Ops reports, overview, health,
audit, or AI access.

Use this optional feature only when you need GA4's exported event-level data,
such as a true ordered funnel. The output remains aggregate or deliberately
limited; Analytics Ops does not expose user identifiers.

## What you need

1. Link the GA4 property to BigQuery and wait for export tables named
   `events_YYYYMMDD`.
2. Enable the BigQuery API in the Google Cloud project that will run queries.
3. Give the service account:
   - permission to create query jobs in the configured billing project
   - read access to the GA4 export dataset
4. Add the optional official Ruby client to your application:

```ruby
gem "google-cloud-bigquery", "~> 1.64", group: :development
```

```bash
bundle install
```

The service account does not need Cloud Owner or Editor. Use narrow BigQuery
job-user and dataset-viewer permissions.

## Cost-capped configuration

All identifiers here are fake:

```yaml
profiles:
  production:
    property_id: "123456789"

    bigquery:
      experimental: true
      project_id: example-analytics-project
      dataset: analytics_123456789
      location: US
      maximum_bytes_billed: 1000000000
```

`maximum_bytes_billed` is mandatory. The value above is one billion bytes.
Choose a limit that matches your cost policy.

## Fixed raw-data recipes

Analytics Ops accepts names, not arbitrary SQL:

```bash
analytics-ops raw event_counts --last 7
analytics-ops raw daily_events --last 30
analytics-ops raw page_views --last 7 --csv
analytics-ops raw event_sample --last 1 --limit 100 --json
```

Available recipes:

| Recipe | Result |
| --- | --- |
| `event_counts` | Event names and counts |
| `daily_events` | Total events by export date |
| `page_views` | Page URLs with query strings removed and view counts |
| `event_sample` | A bounded sample of event time, name, platform, and device category |

The maximum result limit is 10,000 rows. Comparison ranges are not accepted.

## Ordered funnels

Define a funnel with two through ten event steps:

```yaml
profiles:
  production:
    property_id: "123456789"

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
          - name: Began checkout
            event_name: begin_checkout
          - name: Purchased
            event_name: purchase
```

```bash
analytics-ops funnel checkout --last 30
```

The query uses `user_pseudo_id` and event timestamps only inside BigQuery to
prove step order. The returned result contains only step name, aggregate user
count, and completion rate.

## Cost and mutation safety

Every query:

1. uses a fixed `SELECT` template
2. passes dates and limits as parameters
3. performs a BigQuery dry run
4. refuses the query if estimated bytes exceed your configured limit
5. sends the same `maximum_bytes_billed` limit on the real query job
6. returns a bounded, normalized result

Running a query creates an ephemeral BigQuery job and can incur query charges.
It does not update or delete the GA4 export tables. Analytics Ops has no
arbitrary-SQL public method or CLI option.

Official references:

- [GA4 BigQuery Export](https://support.google.com/analytics/answer/9358801)
- [BigQuery query jobs](https://docs.cloud.google.com/ruby/docs/reference/google-cloud-bigquery/latest/Google-Cloud-Bigquery-Project#query_job-instance_method)
- [Maximum bytes billed](https://docs.cloud.google.com/bigquery/docs/best-practices-costs#restrict-query-costs)

# Analytics health

`health` is a read-only, deterministic check of whether analytics looks
healthy. It does not use AI to invent a score, and it never changes GA4.

Start with:

```bash
analytics-ops health
```

It compares the previous 28 complete days with the 28 days before them and
checks:

- minimum traffic
- large session or key-event drops
- unusually high `Unassigned` or `(not set)` acquisition traffic
- events you expected but did not receive
- Google thresholding or sampling notices
- low remaining Data API quota
- drift in configuration managed by Analytics Ops

Exit status `0` means no configured problem was found. Status `2` means one or
more findings need review; it is not a crash.

## Choose the period

```bash
analytics-ops health --last 7
analytics-ops health --from 2026-07-01 --to 2026-07-14
```

Health always compares the selected period with an equally long preceding
period, even when `--compare` is not written.

## Set your own policy

All settings are optional:

```yaml
version: 1

profiles:
  production:
    property_id: "123456789"

    health:
      expected_events:
        - page_view
        - purchase
      minimum_sessions: 100
      traffic_drop_percent: 40
      key_event_drop_percent: 30
      unassigned_percent: 10
      not_set_percent: 10
```

Percent values are from `0` through `100`. A zero drop threshold means “warn
about any real drop”; equal periods do not produce a false warning.

Choose expectations that fit the property. A new site may legitimately have
few sessions, and a rare purchase event may not occur every week.

## Check every property

```bash
analytics-ops portfolio health
analytics-ops portfolio health --last 7 --concurrency 4
```

Each property uses its own profile and named connection. One inaccessible
property is reported as an isolated error instead of hiding results from the
others. Concurrency is bounded from `1` through `8`.

## Important limits

Health is an operational signal, not proof of revenue, consent, or tracking
correctness. GA4 can delay, model, sample, threshold, or omit data. The checks
cannot see visitors blocked before an event reaches Google.

Use `overview`, `report`, and your tagging debugger to investigate a finding.
Use `audit` to inspect configuration drift in detail.

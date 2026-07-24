# Safety

Analytics Ops is read-only unless you explicitly apply a saved plan.

## What cannot mutate

`properties`, `doctor`, `discover`, `snapshot`, `audit`, `plan`, `verify`,
`overview`, `portfolio`, `health`, `report`, `realtime`, `fields`,
`compatibility`, `governance`, `changes`, `access`, and every `mcp` tool only
read Google Analytics APIs. Setup
validates a service-account key, verifies access, remembers only its path, and
creates local configuration; it never changes Analytics. Loading the gem,
constructing a connection, parsing YAML, and booting Rails make no network
request.

Optional `raw` and `funnel` commands submit read-only BigQuery `SELECT` query
jobs. They cannot change the GA4 export tables, but query jobs can incur cost.
Every query is fixed, parameterized, dry-run first, and limited by a mandatory
`maximum_bytes_billed` value.

## What apply requires

An apply needs all of these:

1. A saved version-1 JSON plan.
2. A configuration profile matching the plan's profile and property ID.
3. Explicit confirmation—typed `yes`, or both `--non-interactive --yes`.
4. A fresh remote snapshot with the exact saved fingerprint.

The applier executes only the operations stored in the file. It never replans
during apply and never turns findings into changes.

The Ruby API also requires the literal boolean `true`; truthy strings or
objects do not count as confirmation.

## Stale plans

Every plan fingerprints normalized managed remote state with SHA-256. If that
state changed after planning, apply exits 79 without performing any saved
operation:

```text
StalePlanError: Remote state changed after this plan was generated; create a new plan
```

Generate and review a new plan. Do not edit the fingerprint to force a stale
plan through.

## Destructive operations

Ordinary plans contain only supported creates and updates. They never:

- delete an account, property, stream, key event, dimension, or metric
- archive a custom definition
- delete an unmanaged resource
- recreate an immutable conflict
- create a missing stream automatically

Configuration removal does not mean remote deletion. It simply stops managing
that declaration.

## Partial apply and rollback

Apply stops on the first failed operation. Exit 80 includes:

- successfully applied changes
- the failed change and redacted error
- unattempted remaining changes

Analytics Ops does not attempt an automatic rollback because rollback itself
can fail or overwrite concurrent operator work. Each change includes a
human-readable rollback instruction. Reconcile the remote state, then generate
a fresh plan. Never reuse the old fingerprint.

Some create rollbacks require a deliberate manual delete or archive in Google
Analytics. Those destructive actions are outside the ordinary CLI.

## Plan-file defenses

Saved plans are deterministic JSON, limited to 1 MiB, and written atomically
with mode 0600. Loading rejects:

- unknown or missing fields
- duplicate JSON keys
- incorrect scalar types
- invalid resource identities
- unknown resource payload fields
- unsupported operations
- no-op updates and immutable-field changes
- secret-shaped fields, credential-shaped text, and control characters
- resource names for another property

Workspace and adapter checks provide additional cross-property protection.
The public schema is [plan-schema-v1.json](plan-schema-v1.json).

## Credential and data boundaries

- Credentials never belong in YAML, plans, fixtures, logs, or command output.
- `~/.config/analytics_ops/connection.json` contains only named key paths and
  local profile selections, is atomic, and uses mode `0600`; keys are never
  copied.
- Setup and doctor warn when a key is broadly readable or stored inside a Git
  repository.
- Ambient Application Default Credentials and API keys are never used.
- Normal read-only commands request only `analytics.readonly`. Google requires
  `analytics.edit` to read change history, so `changes` uses that scope without
  exposing any mutation operation. Guarded apply also requests edit scope.
- Optional BigQuery reports request only `bigquery.readonly` and still require
  narrow Cloud IAM permissions to create a query job and read the dataset.
- Report rows are never logged automatically.
- The gem has no telemetry and stores no report results.
- The gem does not inject browser analytics or manage consent.
- Production mutation credentials should not exist in a Rails web container.
- Real production IDs and exports do not belong in repository fixtures.

Use a Viewer service account for reports-only installations. If one service
account has the Editor role, Analytics Ops still requests edit scope only
inside the reviewed apply path.

## AI safety

The MCP server is secure by capability, not merely by instructions:

- every advertised tool declares `readOnlyHint: true` and
  `destructiveHint: false`
- no plan, apply, create, update, delete, archive, or credential tool exists
- starting the MCP process does not load credentials or contact Google
- tool inputs use strict schemas and bounded report/date choices
- custom reports are checked against property metadata and compatibility
- optional BigQuery tools accept fixed names, not arbitrary SQL, and keep the
  configured byte cap
- expected errors are typed and redacted; unexpected errors are generic

An AI provider receives the analytics rows or configuration returned by tools
you let it call. Connect only an AI account and workspace whose data policy is
appropriate for that information. The credential file and saved credential
path are never returned.

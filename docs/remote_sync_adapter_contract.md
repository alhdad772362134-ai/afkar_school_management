# Remote Adapter Contract (Step 2)

Status: contract definition and fake contract tests only. This document does not
authorize hosted Supabase access, SQL execution, migrations, or deployment.

## Boundary and compatibility

The target API is `RemoteOperationAdapter.apply(RemoteOperationEnvelope)`,
defined in `lib/core/sync/remote_sync_contract.dart`. It is intentionally
separate from the current `RemoteSyncAdapter.apply(SyncQueueTableData)`
bridge in `sync_worker.dart`. The worker's queue schema currently has no
first-class tenant/branch columns, so the two interfaces must not be silently
conflated. A later, separately reviewed change must introduce and populate
tenant scope before wiring the new contract into production.

## Operation envelope

Every request carries:

- `operationId`: the immutable local outbox ID; never regenerate on retry.
- `tenantId`: required organization/tenant boundary.
- `branchId`: optional narrower scope for branch-owned records.
- `resource`: allow-listed logical resource name, never an arbitrary table name.
- `kind`: create, update, or delete.
- `recordId`: stable target record identifier.
- `payload`: typed JSON-compatible data, validated per resource and action.
- `createdAt`: UTC creation timestamp, preserved from the original operation.
- `schemaVersion`: positive envelope version for forward compatibility.

The adapter must reject unknown resources/actions, malformed payloads, missing
tenant scope, and attempts to address a record outside the authenticated
tenant/branch. Delete payloads must not be treated as unrestricted SQL input.

## Idempotency and deduplication

The server-side key is the pair `(tenantId, operationId)`. The server must
atomically persist the key, canonical request fingerprint, side effect, and
result in one transaction (or equivalent atomic primitive). Re-delivery with
the same key and fingerprint returns the original successful result as
`alreadyApplied`; reuse of a key with a different fingerprint is a conflict.
If the client loses the response after the server commits, retrying the same
envelope must not repeat the side effect.

A unique constraint or equivalent atomic reservation is required at the
server boundary. A client-side cache or check-then-write sequence is not proof
of deduplication. The fake test in this step documents expected behavior only;
it does not prove database-level atomicity or hosted behavior.

## Result and error taxonomy

Successful results are `applied` or `alreadyApplied`, optionally with an
opaque server receipt. Failures use `RemoteSyncFailure`:

| Kind | Retry automatically? | Handling |
| --- | --- | --- |
| transient | Yes | bounded exponential backoff with jitter; honor retry-after |
| ambiguous | Yes, same operation ID and identical envelope only | retry to resolve lost/unknown outcome |
| unauthorized | No | refresh/re-authenticate through the auth boundary; do not mutate payload |
| conflict | No | surface for reconciliation; never silently overwrite |
| unsupportedOperation | No | quarantine/report; do not retry unchanged |
| validation | No | quarantine/report actionable validation error |
| permanent | No | terminal failure unless explicitly repaired |

The adapter reports classification; the worker owns scheduling/backoff and
queue-state transitions. Exhausted retries must remain inspectable and must
not silently discard the operation. Error messages/logs must not contain
credentials, tokens, or sensitive payload values.

## Authorization and tenant isolation

The adapter uses the end-user's authenticated session and least-privilege
server policies. No service-role key or privileged server credential may be
embedded in Flutter. Every read/write is scoped by authenticated tenant
membership and, where applicable, branch membership. The server must derive
or verify authorization independently; client-supplied tenant IDs are not
trusted merely because they appear in the envelope.

## Explicitly deferred

- Mapping the existing queue schema to tenant-aware envelopes.
- Concrete Supabase adapter implementation.
- Server RPC/table and atomic deduplication implementation.
- Hosted SQL/migrations, hosted connection, deployment, or activation.
- Worker retry scheduling and multi-worker reliability changes.

These belong to later roadmap steps and require their own review and tests.

# Idempotency and Server-side Deduplication Proof (Step 3)

Status: protocol specified and exercised against a serialized local test server.
No hosted Supabase calls, SQL, migrations, or deployment were performed.

## Atomic protocol

The idempotency key is `(tenant_id, operation_id)`, where operation_id is
the immutable local outbox ID. The server transaction must:

1. Authenticate the caller and independently authorize tenant/branch access.
2. Compute a deterministic request fingerprint from the complete validated
   operation envelope. Object keys are canonicalized recursively; array order
   is preserved. The client implementation exposes
   `canonicalFingerprintInput` as deterministic JSON input; production server
   code must use a compatible canonicalization and a cryptographic hash.
3. Attempt to reserve the unique key `(tenant_id, operation_id)`.
4. If the key already exists, compare fingerprints. Same fingerprint returns
   the stored result/receipt as `alreadyApplied`; a different fingerprint is
   a conflict and must not execute a side effect.
5. For a new key, apply the domain mutation and persist fingerprint, result,
   and receipt in the same database transaction. Roll back both reservation
   and domain mutation if any part fails.
6. Commit before returning the response.

A uniqueness constraint on the composite key (or an equivalent atomic
conditional insert/transaction primitive) is mandatory. A read-then-insert
check without a unique constraint is race-prone and is not acceptable.

## Ambiguous response behavior

If the server commits but the response is lost, the client retries the exact
same envelope with the same operation ID. The server finds the committed key,
verifies the fingerprint, returns the stored receipt, and does not repeat the
domain mutation. The client must not mint a new operation ID to resolve an
ambiguous result.

## Local proof added

`test/remote_sync_idempotency_test.dart` adds a test-only serialized server
model whose critical section represents the atomic transaction boundary. It
covers:

- concurrent duplicate requests (one side effect);
- response loss after commit followed by replay (one side effect);
- same key with a different request fingerprint (conflict);
- tenant-scoped key namespaces;
- deterministic fingerprints independent of JSON object key order.

This is a controlled protocol test, not proof that a production database
implements transaction isolation correctly. A real local database/RPC
integration test and server-side unique constraint are still required before
claiming production-grade deduplication.

## Security and deployment boundary

The authenticated server derives/validates tenant membership; tenant IDs in
the envelope are not authorization. No service-role secret belongs in Flutter.
This work does not create or run migrations, does not connect to the hosted
Supabase project, and does not enable the remote adapter.

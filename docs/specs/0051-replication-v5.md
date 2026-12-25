# DataSync v5 publication and concurrent editing

Artifact-Version: 1
Status: Approved
Approved-By: maintainer & co-founder explicit architecture approval (2026-12-18)

## Intent

Replicate an upgraded library without turning offline edits into deletions or waiting on the network to save.

## Contract

Allow only portable Space graph records, portable profile and agent data. Exclude staging, backups, journals, caches, secrets and local databases. Validate ownership and references before apply. Keep library.json, devices/<hex>.json and objects/<hash>. Version 5 carries migrationEpoch, mappingDigest and bootstrapManifest. Upload and read back immutable objects, mapping and bootstrap manifest by hash before conditionally publishing library.json last. A losing publisher validates the winner and joins the same lineage.

Probe read-only before upgrade. Reject lineage or mapping mismatches. Translate baseline paths and clocks, compute the offline delta against the old baseline and merge with the verified bootstrap in a shadow. Switch locally before publishing the joining device manifest. Never infer deletion from a path rename.

Singleflight rounds capture generation, baseline, revisions and stable content handles. Hash, transfer and verify without business locks. Compare-and-swap each entity against its captured revision in a short commit. A changed entity stays dirty for the next merge. Fence configure, disconnect and restore against transport. Ordinary writes during sync must succeed.

### Target isolation and recovery

Follow the [settings and restore API](0014-data-sync-and-backup.md). Separate baselines, published heads and cloud receipts by library and stable destination identity. Use the transport, remote address, collection and account or the local folder identity. Exclude transient credentials, loopback ports and tokens. Pending local changes and outstanding indexing work survive disconnect. Probe a candidate read-only. Initialize only a verified empty target. Check a populated target's identity, mapping, bootstrap and required objects before joining. Missing markers, incomplete uploads and revoked folder grants must not propagate deletions. A stale Android bridge token returns 401 to trigger renewal. A revoked document grant returns 403 and requires permission recovery.

Admit switches asynchronously. Cancel the previous generation, drain its transport and discard stale results. Preserve the last committed configuration on failure. Apply confirmed changed paths to the Space graph and update affected entities, including removals. Persist pending refresh work before installation and replay against current local files. Full indexing remains available for initial setup and repair.

### Single-owner cloud transport

The [prototype command](../../daemon/cmd/coursive-cloud/README.md) serves a private root for one trusted owner. Use HTTPS outside loopback. Every request requires a bearer token. A namespace under `/v1/{namespace}/` is the lowercase SHA-256 of the account, one zero byte and the collection. Namespaces partition data within one owner's authority. The server can read v1 content. A resource request with a nonempty `X-Coursive-Envelope` header returns 415. A client rejects unknown versions and non-null encryption envelopes.

- `GET ?list=root|objects|devices` lists names. `GET library.json`, `GET devices/{device}.json` and `GET objects/{sha256}` return content with an ETag. Metadata is bounded to 32 MiB. A pinned client may revalidate a cached bootstrap manifest with `If-None-Match`. The host recomputes the object digest before returning 304. The client requires the matching ETag and verifies the cached bytes again. Older hosts can return the complete object.
- `POST missing` accepts a JSON map up to 1 MiB with at most 4,096 digests to nonnegative lengths and returns an array of missing digests. A conflicting stored length returns 409. Create immutable objects with `PUT objects/{sha256}` and `If-None-Match: *`. Limit each object to 4 GiB and verify its digest before publication. A conflicting create returns 412.
- Publish metadata with `PUT` and `If-None-Match: *` for creation or `If-Match` for replacement. A failed precondition returns 412 and requires a fresh read. A successful commit returns 201, `ETag`, `X-Previous-Cursor` and `X-Cursor`. Advance across a local publication only when the prior cursor matches the observed prefix.
- `GET changes?after={cursor}` returns `{version: 1, cursor, heads, envelope: null}`. The heads map associates changed metadata names with their ETags. Cursor zero lists all current heads. A future cursor returns 409. With `wait=1`, hold for a change or up to 20 seconds. Coalesce repeated publications for one device. Read and verify changed manifests before combining them with the saved set. A verified head reconstructed from an inline append can supply those bytes if the new response independently confirms its exact ETag. The append alone never advances a cursor.
- Persist pending uploads in `device.sync_outbox`. After verified installation, indexing and publication, checkpoint the observed prefix and matching heads in `device.sync_cursors` and clear the corresponding outbox in the same transaction. Recheck local content on retry. A late wakeup cannot commit for a replaced connection.

## Plan

Separate migration coordination from ordinary sync. Share graph validation and revision checks across transports.

## Verification

Race two publishers and an offline editor against a v5 remote. Interrupt before marker publication. Stall transport for ten seconds and require all canvas, conversation, material, profile, task and session writes to complete under 200 ms without loss or busy responses.

## Evidence

[Android grant fixture](../../app/android/sync-test/GrantFixture.kt) and [transport tests](../../daemon/internal/datasync/platform_exchange_test.go) distinguish stale tokens from lost authorization. [Cloud delta tests](../../daemon/internal/datasync/cloud_delta_test.go) verify interrupted uploads, restart, concurrent publication and wakeups. [Index equivalence tests](../../daemon/internal/library/index_changes_test.go) compare replayed receipts with a rebuilt index.

[WebDAV fault tests](../../daemon/internal/datasync/webdav_chaos_test.go) exercise failed uploads, object read-back during concurrent writes, cancellation and unknown-length readers. [Bootstrap publication tests](../../daemon/internal/datasync/bootstrap_publication_test.go) cover competing publishers, marker rewrites and restart after interruption.

[Canvas response tests](../../daemon/internal/canvasfiles/responses_test.go) check offline answer edits and deletion, including a concurrent move by a client that omits the answer field.

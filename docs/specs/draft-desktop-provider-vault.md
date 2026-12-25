# Desktop model credentials in the daemon vault

Artifact-Version: 1
Status: Draft

## Intent

Keep provider keys, custom authorization headers and subscription refresh tokens out of desktop assistant files while preserving the learner's selected billing method. The desktop host currently uses local SDK storage. The [provider access contract](0044-provider-access.md) defines account and key selection.

## Contract

The daemon owns credential mutation and credentialed network requests. A host receives an opaque grant tied to the installation, provider, normalized HTTPS origin, authentication method and allowed operations. API responses, logs, exports, sync objects, tool inputs and model context exclude credentials. Only the settings view can display a hint of at most four trailing characters.

A grant ceases to work on origin changes, logout, revocation, account replacement or installation changes. Revalidate each outbound destination. Refuse redirects that could carry authorization outside the grant. SDK refresh, discovery, streaming and cancellation must preserve the chosen billing method. A blocked, damaged, expired or absent credential cannot switch a subscription request to paid access.

Import verified legacy records only with the host stopped. Seal each secret, verify reopening and durably commit the grant set before retiring any unsealed record. Interrupted migration must resume without publishing partial settings or overwriting malformed input. Mark the storage version so an older host cannot create a second active credential store. Rollback must not reintroduce plaintext keys. If the old client cannot understand the new representation, require explicit recovery instead of a silent downgrade.

## Plan

Extend the [daemon grant owner](../../daemon/internal/agent/web_grants.go) with desktop lifecycle and request handling. Coordinate the Flutter provider editor, daemon proxy and Node SDK adapters in one contract change. Separate the local account callback from token exchange and make the daemon responsible for refresh. Keep plugin permissions separate from model access.

## Verification

Exercise built-in and custom providers with synthetic secrets, interrupted migration at every durable transition, rejection of an altered origin, simultaneous rotation and discovery, failed refresh, cancellation, logout, rollback and retry. Inspect all temporary outputs for raw test values. Verify a dormant key never becomes active without an explicit selection and no host route can return a credential.

## Evidence

The [existing billing tests](../../agent/src/provider-access.test.mjs) and [WebKit grant tests](../../daemon/internal/agent/web_grants_test.go) cover individual boundaries. Desktop migration and recovery require separate end-to-end evidence before adoption.

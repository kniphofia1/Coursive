# Verified library upgrade and generation switch

Artifact-Version: 1
Status: Approved
Approved-By: maintainer & co-founder explicit architecture approval (2026-12-18)

## Intent

Upgrade without exposing partially converted data or losing a pending edit.

## Contract

Only the upgrade controller and bootstrap reach daemon/internal/upgrade. Only its internal legacy package interprets old layouts. Detect format before opening a business store. Derive identities from stable library ID, kind and original ID. Preserve logical IDs, individual history parents, persisted times, drafts and scheduling state. Convert saved outline proposals to readable Markdown and citations.

Rewrite links and anchors in every record including memory, tasks and quiz references. Canonical coursive hosts are space, canvas (optional object and ink flag) and material (page or integer millisecond range). Keep read-only aliases for pasted links. Preserve quotes, fingerprints, stroke IDs, normalized regions, one-based pages and half-open UTF-16 spans.

Stage library.migrating beside the target. Share only immutable media with capability checks and preflight streaming fallback. An independent reader checks the hash ledger, entity IDs and counts, all references and media uniqueness. Any discrepancy prevents activation and preserves the source.

Keep health, status, events, preflight, asynchronous start and operation-specific quiesced acknowledgement live. Stop new writes, flush saves and reading queues, close player and PDF handles and acknowledge. Bound the wait, drain generation requests, jobs, timers and folder leases, close SQLite, reconcile and reverify before switching. Retain library.v4.bak until explicit confirmation on a verified installation. Recover interrupted renames on restart.

Publish library_switched with libraryId and increasing epoch. Flutter invalidates stale callbacks, caches and subscriptions even at the same endpoint, remounts the shell by identity and epoch, then enables deep links. Android LegacyTreeBridge privately streams read-only tree content under keep-alive without changing sync preferences.

## Plan

Separate listener lifetime from RuntimeGeneration and LibrarySession. Use the same shadow verifier for automatic startup and imports from onboarding or settings.

## Verification

Compare two independent conversions, inject corruption and kills at each transition, hold an active media lease through manual import and assert no stale callbacks. Verify retained backups and explicit cleanup.

## Evidence

[Generation tests](../../daemon/internal/bootstrap/generation_test.go) exercise acknowledgment timeout, cancellation, late acknowledgments and repeated switches. [Client lease tests](../../app/test/library_session_test.dart) cover slow drains and retired clients. [Status and import tests](../../app/test/library_import_lifecycle_test.dart) drive rollback through the event stream and distinguish rejected imports from lost acknowledgments.

[Android staging tests](../../app/android/app/src/test/kotlin/io/github/walkerkiller/coursive/LegacyStagingTest.kt) check ownership and recovery. [Activation fault tests](../../daemon/internal/upgrade/activation_fault_test.go) cover interrupted joins and missing files after verification. [Conversation tests](../../daemon/internal/library/study_conversation_test.go) cover switching, deletion and restoration.

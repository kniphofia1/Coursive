# Idle folder polling repeatedly started full transfers

Artifact-Version: 1

## Executive summary

A quiet folder repeatedly showed progress and occupied the manual sync control. Discovery admitted a full transfer on every poll. Small functional fixtures checked the result of a transfer but did not measure how much work an unchanged library caused.

## Summary

The local snapshot copied mutable files before deciding which bytes were needed. The upload probe read each distinct existing object to verify it again. An interrupted process could leave the whole snapshot in private storage.

## Timeline

The report described recurring progress and abandoned snapshot directories on a large library. A simulated clock reproduced a complete foreground round after several quiet polls. Moving the marker read earlier for every transport also exposed a separate ordering constraint in the slow WebDAV transfer test. Network transfers must capture the working set before the first request.

## Root cause

The local scheduling rule treated an empty server URL as sufficient evidence of work. Each invocation started with an empty set of verified objects. The existing peer discovery and repair tests required the timer and the integrity checks, but placed no bound on idle events or repeated body reads. Normal deferred cleanup covered only processes that returned from the round.

## Guardrails

- [Idle discovery and snapshot ownership](../../daemon/internal/datasync/folder_idle_test.go) exercise real peer writes, edits during publication, startup cleanup and an active transfer sharing the same data root.
- [Large folder tests and benchmarks](../../daemon/internal/datasync/folder_performance_test.go) count bytes and copies for a single edit before and after a service restart.
- [Damage and recovery](../../daemon/internal/datasync/folder_cache_test.go) exercises missing and altered objects, stale sources and invalid private receipts.
- [Concurrent writes during a slow transfer](../../daemon/internal/datasync/round_test.go) protects network snapshot ordering.

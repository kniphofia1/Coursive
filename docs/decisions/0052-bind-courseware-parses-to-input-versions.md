# Bind courseware parses to input versions

## Status

Accepted

Class: architecture

## Context and Problem Statement

A courseware path can retain its name when a provider or sync replaces the file. An earlier parse can contain valid text while its page references point at a different original. A parse job may also end after writing only some of its output files.

## Decision Drivers

Identify the bytes the parser receives. Keep one active result per registered asset and keep saved links to earlier files usable. Reuse the library's existing transaction and path checks across supported operating systems.

## Considered Options

- Hash the live original before and after letting the parser open its path.
- Replace the previous output directory in place and record its input hash.
- Parse a private input snapshot and publish a complete output directory under a fresh relative path.

## Decision Outcome

The library makes a bounded input copy and hashes the copied bytes. It stages the output beside the original and uses the existing file journal to publish a new directory with the active Markdown path and original hash. A versioned result is eligible for current reads only while the original digest matches. Searches verify the active result when its text matches the query. The [historical-result decision](0076-require-original-versions-for-current-courseware-evidence.md) preserves direct reading and defines when these results can supply current evidence.

## Pros and Cons of the Options

Hashing the live original avoids a copy but leaves a window for the parser to read other bytes. Replacing the output directory would reuse disk space but can disrupt older references and requires a portable rollback for an occupied directory. A private snapshot and versioned output retain exact input provenance and allow a single directory move. Each new generation uses local disk space until the user removes the parse results.

## Links

- [Courseware lifecycle](../../daemon/internal/courses/courseware_parse.go)
- [Course-file transactions](0044-course-material-tools-use-daemon-transactions.md)
- [Verified classroom passages](0046-verify-classroom-passages.md)

# Repair source defects during the library upgrade

## Status
Accepted
Class: architecture

## Context and Problem Statement

The v5 upgrade refused a whole library for defects that the old app tolerated: a course re-added or re-synced into a second folder under the same ID, and notes citing slides that were never downloaded or lectures and files deleted since. Each refusal left the learner on a failure screen with a retry that could never succeed. A tablet library was later refused because assistant reasoning in a transcript guessed at a `coursive://asset/` link, and old libraries also hold transcripts cut short or copied by a sync conflict, half-written records, lecture folders copied twice and anchors to strokes erased since.

## Decision Drivers

The source stays read-only and the staged library must still pass the independent verifier. Any fix must be deterministic so verification can replay it. The learner must be able to see what changed.

## Considered Options

- Refuse the library and ask the learner to edit the old folders by hand.
- Repair a defect during inventory and planning when one result is clearly correct, record it in the ledger and status, and keep refusing anything else.

## Decision Outcome

Inventory merges course folders that share an ID into one Space and keeps every folder's source record. When two lecture or notebook folders claim one ID, the folder with the most files keeps it (the first by name on a tie); the other, and a folder whose identity cannot be read, is copied unchanged to the recovery area.

Planning points a link to a missing slide, lecture or courseware file at its lecture, a missing file at the Space that owned its folder, and a missing course, note, canvas or notebook at the personal Space. A desk material whose canvas is gone, a seek without a lecture and a link of an unknown kind go to the personal Space as well. A bare `coursive://` is not a link. Each such link becomes a read-only alias. Lecture times that are not numbers and pages below one are dropped, so the link opens the lecture or file itself.

Planning converts every record once before staging. A transcript, conversation or JSON record that cannot be read or converted, and the later of two records with the same target, are copied unchanged to the recovery area. A note or material whose text cannot be converted is staged byte for byte. A transcript whose canvas was deleted is kept without a canvas. An anchor or link to a canvas object or stroke that no longer exists is counted as dangling and left in place; it still has to name an existing canvas in the right Space.

Verification recomputes the same repairs and rejects a ledger whose repairs differ. The repair list stays in the ledger. While the old library backup exists, the daemon reports the list, the app shows a toast once, and Settings › Data shows the list.

Conversion discrepancies, unsettled sync journals, anchors into the wrong Space and records that cannot be read from the device still block activation.

## Pros and Cons of the Options

Repairs change where a few old links lead and join content the learner kept apart by accident. Both are listed, and the untouched source stays in the backup. Refusing preserved every byte but left real libraries unable to upgrade at all.

## Links

- [Library switch](../specs/0050-library-switch.md)

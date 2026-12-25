# Record quiz creation with the assistant card ID

## Status

Accepted

Class: architecture

## Context and Problem Statement

The assistant could finish creating a quiz before its card result was saved. Losing that result could lead to a second quiz on retry. Looking for the same title would conflate independent practice sets.

## Decision Drivers

Recover one card after a lost response and keep student attempts and intentional deletions. Reuse the existing file and index journal. Keep course-only exports scoped to the quizzes they already share.

## Considered Options

- Reuse a matching title or quiz body.
- Put the operation identity in the quiz itself or the index.
- Publish a small creation record in the personal library with the quiz.

## Decision Outcome

The assistant stores new operation cards before sending a request. The daemon derives the quiz ID from the card ID and checks the digest of the validated request. It publishes both `quizzes/<id>.json` and its receipt under `creation-receipts/quiz/` in the existing transaction. Recovery removes both after a rejected transaction. Replaying one card returns the same quiz with its current attempts. A changed request or a missing original fails without creating a replacement. The earlier unguarded card format retains its established route.

## Pros and Cons of the Options

The index can be rebuilt, and deleting a quiz deliberately removes its JSON. The small separate receipt survives both and keeps older proposals from recreating an intentionally removed set. Personal backup includes it. Course-only export and quiz reindex still scan direct quiz files. Receipts are retained so a pending card restored from backup can identify earlier publication. If synchronization delivers only one part, the daemon preserves that part and reports the incomplete outcome.

## Links

- [Quiz operation writer](../../daemon/internal/courses/quiz_operations.go)
- [Receipt and rollback regressions](../../daemon/internal/library/quiz_test.go)
- [Assistant operation regressions](../../agent/src/operate.test.mjs)

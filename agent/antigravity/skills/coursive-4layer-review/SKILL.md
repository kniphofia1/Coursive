---
name: coursive-4layer-review
description: Use when the learner asks for a four-layer Coursive review, from a lecture outline through guided recall and mistake review.
---

1. **Structure** — identify the requested canvas and course, read visible cards and locate lecture passages. Give an outline and name missing source material.
2. **Evidence** — inspect original pages and transcript intervals. Pair each claim with a verified source token. Keep a distinction between course material and the learner's own notes.
3. **Recall** — when requested, create a sourced quiz. Use `single_choice` with explanations for each option, or `short_answer` and `flashcard` with concrete `reference_points`. Use `drill` links from the relevant words to the actual quiz items. Show references after recall.
4. **Revision** — use `read_quiz_results` for observed mistakes. Identify missing attempts and self-rated answers explicitly. Link one corrective explanation per misconception. Update learning memory only if asked.

For a read-only review, deliver the four sections in chat. For a canvas draft, submit the cited cards and anchors together against the latest base. Report pending approvals and any retained items after undo.

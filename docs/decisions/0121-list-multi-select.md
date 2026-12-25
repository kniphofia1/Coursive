# Pick several rows the same way on every list page

## Status
Proposed
Class: architecture

## Context and Problem Statement

Only download jobs could be picked and changed together. Learners who wanted to pause several scheduled tasks, mark a week of assignments done, free the space of a term's videos or remove a few plugins had to open each item. The one existing toolbar lived inside the downloads page, so other pages could not reuse it.

## Decision Drivers

One way to pick on every page. Actions name what they do and stay where they were. Deleting asks first and reports what happened. Keyboard and screen-reader users can pick and leave picking.

## Considered Options

- Add page-specific bulk buttons, such as pause all, where needed.
- Copy the download toolbar into each page.
- Share one selection controller, row mark and floating bar across list pages.

## Decision Outcome

Share one set in `app/lib/widgets/selection.dart`. 选择 in a page header or a long press on a row starts picking. Rows then show a mark instead of their icon, a tap picks, and row menus and switches step aside. A floating bar below the header shows the count, select all or none, and the page's actions. An action that applies to none of the picked rows stays visible but disabled. Destructive actions are red and confirm with the count. One snack reports successes and the first failure and offers Undo where the page supports it. Escape or the close button leaves picking. Each action ends picking.

The pages are:

- Download jobs: pause, resume, retry and cancel.
- Downloaded files: delete the files of the filtered kind.
- Scheduled tasks: enable, pause and delete.
- Schedule: mark done, mark not done and delete. Learning-platform items are hidden, and Undo is available.
- Installed plugins: enable, disable and uninstall.

## Pros and Cons of the Options

- Page-specific buttons are quick to add, but they cannot act on part of a list and they differ on every page.
- Copies of the toolbar drift apart.
- A shared set keeps the pages consistent. The cost is one more widget file and a long press that each row must wire.

## Links

- [Selection widgets](../../app/lib/widgets/selection.dart)

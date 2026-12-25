# Replace snackbars with one glass toast

## Status
Accepted
Class: feature

## Context and Problem Statement

Brief feedback used Material snackbars from the root messenger at the bottom of the window. On phones they covered the glass dock, which the root scaffold does not know about. They all looked alike, whether they reported a save or a failure. A snackbar shown while another was leaving waited behind it. Pages also called `ScaffoldMessenger` directly in more than twenty places with their own durations. How should the app give brief feedback?

## Decision Drivers

The toast appears where people look for news, at the top of the window, and never covers the dock on phones. The kind of message reads at a glance, from its shape and colour as well as its glyph. One message is on screen at a time and a new one never waits. The toast can be read, kept, acted on or swiped away. It follows the glass and Material 3 system and the motion preference.

## Considered Options

- Keep snackbars and raise them above the dock on phones.
- A glass toast at the top of every window.
- A glass toast at the top on phones and at the bottom of wider windows.

## Decision Outcome

A glass toast at the top of every window, as in [the architecture notes](../architecture.md). On phones it hangs below the status bar, as in FluxDO's dynamic pill (design notes only; FluxDO is GPL-3.0 and no code was used). A first version put it at the bottom of wider windows to keep page headers clear; in review a toast at the bottom read as out of place on the desktop, so it moved to the top there too. Its badge is a glass M3 Expressive shape per kind with a glyph drawn in place: the shape morphs in from a circle and the glyph draws itself with a gesture of its kind, once, so nothing animates while a toast waits. `ToastHost` keeps it above routes, dialogs and sheets, so feedback from a dialog is visible. Every call goes through `showToast` with a kind (info, success, warning or error). A new toast replaces the current one in place and counts repeats. Hovering, dragging or opening a long message pauses it. Swiping it up or sideways dismisses it, and pulling it down opens a cut-off message. Without motion it appears and changes size at once.

## Pros and Cons of the Options

- Raised snackbars are the smallest change. They still look alike for every kind, queue behind each other, and need the dock height in every scaffold.
- A top toast on every window matches the pill everywhere and where people expect news on the desktop. On wide windows it covers page header actions such as 选择 until it times out or is swiped away; hovering it offers a close button.
- An edge per window class covers neither the dock nor headers. The toast moves between windows of different widths, it sits where desktop users do not look for news, and on wide windows it can briefly cover the lower options of a sheet.

## Links

- [Toast](../../app/lib/widgets/toast.dart)
- [Organic shapes](../../app/lib/widgets/organic_shapes.dart)
- [FluxDO 0.2.29 release notes](https://github.com/Lingyan000/fluxdo/releases/tag/v0.2.29)

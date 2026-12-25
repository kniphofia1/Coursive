# Keep executable demonstrations separate from Markdown

## Status

Accepted

Class: architecture

## Context and Problem Statement

A simulation can require behavior beyond the fixed set of teaching blocks. Running generated code inside ordinary answers would expand the trust boundary of every reader and give a dense canvas many live platform views.

## Decision Drivers

Keep historical lessons readable, limit platform view lifetimes, preserve the approval and undo model, and keep untrusted input away from plugin sessions and credentials.

## Considered Options

- Extend the native block vocabulary for each demonstration.
- Mount a WebView for every rich block.
- Use native vector cards and activate a single isolated HTML card on demand.

## Decision Outcome

Choose the third option. The document carries the source and bounded responses separately. The drawer proposes cards through the existing reviewed edit path. Ordinary answers keep the native Markdown reader. The offline host owns markup boundaries, theme and navigation. Unavailable engines leave an inert cover.

## Pros and Cons of the Options

Native blocks have predictable cost but require a release for each new interaction. Eager WebViews provide flexibility at the expense of memory and gesture isolation. Activation costs a cold start and unsupported platforms lose interaction, while native diagrams and static fallbacks remain available.

## Links

- [Native widget cards](../specs/0019-lecture-study-canvas.md#native-widget-cards)
- [Offline canvas host](../specs/0032-ui-extension-protocol.md#offline-canvas-host)
- [Markdown-native teaching blocks](0125-markdown-native-intelligent-ui-fabric.md)
- [Content Security Policy](https://www.w3.org/TR/CSP3/)
- [HTML sandbox flags](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#attr-iframe-sandbox)

# Show every top-level page in the navigation once

## Status
Proposed
Class: architecture

## Context and Problem Statement

Downloads and scheduled tasks left the rail and became text links at the top of Settings. Learners lost track of them: reaching a running download took two steps, no navigation item lit up on those pages, and the same page went by up to four names. Specs [0003](../specs/0003-scheduled-agent-tasks.md) and [0004](../specs/0004-plugin-platform.md) still describe rail destinations.

## Decision Drivers

One step to any page that reports ongoing work. A visible current location. One name per page. A rail that stays calm on short windows and a phone dock limited to five places.

## Considered Options

- Keep tools in Settings and improve the links.
- Put every page in the rail with labels.
- Tier the rail: labeled study places, then icon destinations with badges, then the app's own controls.

## Decision Outcome

Tier the rail. Home, Materials and Schedule carry labels at the top. Downloads, Scheduled tasks and Plugins follow at the bottom as icon destinations with tooltips and badges. Space, not a line, separates them from Notifications, Settings and the profile. An icon destination opened shows the same selected container as a labeled one. The learner can reorder the rail and choose how many items carry labels. Saved orders without a destination regain it after its default predecessor.

A page appears once in the navigation. Settings lists only the pages the current navigation leaves out, which happens on phones whose dock holds three to five places. Pages and menus do not link to a destination that is already one step away. The navigation label, tooltip, page title and links use one name: 下载, 定时任务, 插件. Every top-level page uses one title style.

## Pros and Cons of the Options

- Links in Settings keep the rail short but hide state and the current location.
- Labeling every page makes the rail tall and pushes the bottom controls off short windows.
- Tiers keep labels for daily places and still show progress at a glance; icon-only items rely on tooltips and badges.

## Links

[Architecture: glass navigation](../architecture.md)

# Desk transport outlived its client

Artifact-Version: 1

## Executive summary

A desktop user reported accumulating idle Desk MCP processes. A child could retain open pipes after the parent exited. The existing round-trip tests ended the client cleanly and missed this failure. Each transport needs to own shutdown from the moment its connection opens.

## Summary

The report involved twelve processes. Isolated children reproduced the failure when another process kept the pipes open. A second test exposed an unhandled output error. The reproductions establish failure modes without attributing every earlier process to one cause.

## Timeline

On 2026-12-24 the investigation started with a report of processes surviving several sessions. A local parent fixture left open descriptors behind. Separately, a reader disappeared during a reply. Repeating both scenarios against the revised transport verified termination without touching existing sessions.

## Root cause

The transport depended on a normal end of input. Inherited descriptors can delay that event indefinitely. Pending requests also need cancellation when the peer can no longer read the result. A test that sends one request and closes both ends cannot distinguish these lifetimes.

## Guardrails

- [Subprocess tests](../../agent/src/desk-mcp.test.mjs) cover lost parents, broken output, and end of input during outstanding work alongside normal protocol traffic.
- [Desk transport](../../agent/src/desk-mcp.mjs) funnels exit signals, pipe failures and loss of the original parent into a single shutdown. It bounds final output drainage and cancels pending work.

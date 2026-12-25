# Provider access

Artifact-Version: 1
Status: Implemented
Review: Contract supplied for implementation, pending upstream review.

## Intent

Let a learner choose the billing relationship before using a model. Keep keys and subscription credentials installation-local.

## Contract

Only the built-in OpenAI setup exposes the loopback account flow. The model description includes the selected method and saved key hint. Quota is unknown. Switching requires an explicit login or key action. A signed-out account, missing OAuth credential, failed refresh or rate limit cannot select another billing method. Logout keeps the saved key dormant. Clearing the key removes it and logs the account out. Custom providers retain their own identity.

Before choosing a default, read the local SDK credential. Legacy OAuth wins over dormant paid keys. An unreadable method file disables OpenAI and reports a diagnostic. Sign-in stages account credentials in memory until model discovery and preference validation succeed. Switching back to a paid key is explicit.

## Plan

Persist method alongside installation-local provider settings. Check resolved credentials at dispatch. Keep callback validation and the existing provider editor.

## Verification

Exercise login, a stored key, a failed refresh and explicit switches with synthetic credentials. Run provider UI and model configuration regressions.

## Evidence

[Authentication tests](../../agent/src/chatgpt-login.test.mjs) and [billing boundary](../../agent/src/provider-access.test.mjs).

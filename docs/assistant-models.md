# Assistant model selection and sign-in

This reference describes model selection and the installation-local ChatGPT sign-in path. Model credentials remain in the assistant runtime's private data directory and are not part of course synchronization.

## Selection

Each device stores its chat provider, model and vision model in `model-choice.json`. On upgrade it takes the choices already on that device. Sync and backup restore preserve them even if an older peer sends its model preferences before the assistant starts. Persona, review guidance, automatic titles, approval and thinking preferences still travel in `assistant.json`.

With no saved provider or model, the assistant selects an available ordinary text model. It prefers lightweight families such as Flash, Lite, Mini and Nano. Within each group it prefers the lowest combined input and output price, followed by candidates with unknown prices. Deep research, embedding and dedicated media models remain available for explicit selection.

When you save a provider, the app uses its recommended text model for one connection test. If no model qualifies, the app saves the configuration and prompts you to choose a model. The result names the model and reports connection errors separately from credential storage. A saved provider can be tested again from its setup page without saving; that test uses the same recommended model. Testing an explicit model ID that has disappeared returns HTTP 404.

An explicit selection remains visible when its credentials expire or its model becomes unavailable; sending then fails with a settings hint instead of routing the question to another provider. The app serializes preference writes and waits for them before sending. A chat request may include `model_choice: {provider, model}`; the host rejects a mismatch with HTTP 409 before calling a model and updates an existing conversation to the current selection.

A retry status clears a stale error presentation. A final failed response still displays its error, and an incoming answer clears the preceding retry error.

## ChatGPT sign-in

In model settings, select “登录 ChatGPT” and complete authorization in the system browser. `POST /agent/openai-login` starts or joins one pending login and returns the SDK authorization URL; an already completed SDK flow may return `{status: "done"}`. `GET /agent/openai-login` returns `idle`, `waiting`, `done` or `error`. Only HTTPS authorization URLs at `auth.openai.com` are accepted. The SDK owns PKCE, callback validation, credential storage and refresh. A busy callback port (1455) prompts the user to finish the other sign-in and retry. If the agent restarts, polling stops immediately. The flow times out after five minutes; a failed exchange returns a generic network hint without token or provider-response contents.

Each installation has a private, random `oauth-device-id` file (mode 0600). After authorization, the host chooses an available OpenAI catalog model, preserving the current model ID if it is still offered. No model ID or user credential is embedded in the app. Each device signs in separately.

On macOS, the daemon passes the network service's explicit HTTP/HTTPS proxy to its Node assistant because Finder launches do not inherit a shell profile. Loopback addresses bypass that proxy. Android uses its own network connection; no USB bridge or remote credential copying is required by this feature.

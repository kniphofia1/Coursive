# Coursive single-owner cloud prototype

Run one process per dedicated storage root and owner. Supply a private random token with at least 32 characters through the environment. Save it in the owner's credential manager before connecting a second device. From the daemon directory, a local smoke test can use a fresh token and disposable storage.

```sh
export COURSIVE_CLOUD_TOKEN="$(openssl rand -hex 32)"
go run ./cmd/coursive-cloud -root "$(mktemp -d)" -listen 127.0.0.1:7742
```

Use the Cloud option in Library Sync. On the same device enter `http://127.0.0.1:7742/`, a consistent account and collection, and the token. For a persistent deployment choose a private directory outside all libraries. For remote clients put a trusted HTTPS proxy in front of the loopback listener and allow streaming request bodies and long polling. Keep access logs free of credentials. The token authorizes all namespaces on that instance. Account and collection select a namespace within it. Never share one instance between mutually untrusted owners.

## Direct connections

For a private NAS, use the same private token and start the server with a dedicated storage directory.

```sh
go run ./cmd/coursive-cloud -root "$REPLICA_DIR" -listen 0.0.0.0:7742 -tls-auto
```

Limit reachability to trusted devices. Copy the printed `tls_pin` through a trusted channel and enter it with the HTTPS origin in Library Sync. Clients verify the exact leaf certificate and its validity window before sending credentials. The server keeps its key and certificate in `.host.pem` under the private root. Replacing that identity requires verifying a new fingerprint on each client.

The desktop app can also host its own replica on TCP 7742. Enable the host in Library Sync. Choose the address reachable from the other device, then enter the invitation on that device within five minutes. Generate a new invitation per device. For Android over USB, connect one authorized device, install Android platform tools on the host and choose USB. The client uses the pinned loopback origin through `adb reverse`. Restore the tunnel after reconnecting the cable with `adb reverse tcp:7742 tcp:7742`. Disconnecting the host stops the listener. Keep a separate backup of the library.

## Protocol

Each authenticated path starts at `/v1/<namespace>/`. The namespace is the SHA-256 digest of the account, a zero byte and the collection. The client also scopes device state by library, transport, origin and collection.

- Read `library.json`, its mapping and bootstrap before switching. An incomplete destination keeps the existing connection active.
- Send a JSON map of at most 4096 SHA-256 digests to byte lengths to `POST missing`. Upload only absent `objects/<digest>` using `If-None-Match: *`. The server verifies bytes before publication.
- Read `GET changes?after=<cursor>` and fetch the changed device manifests. Use `wait=1` for up to 20 seconds of long polling. Cursor zero requests the current set. An invalid receipt restarts the listing. A cursor ahead of the server fails closed.
- Create a device head with `If-None-Match: *` or replace it with `If-Match` carrying the observed ETag. A 412 requires a fresh read. Publish the initialization marker last. Only acknowledge the observed prefix.
- Protocol version 1 sends `envelope: null`. An unrecognized version or non-null envelope stops synchronization. A future encrypted version needs key distribution, authenticated metadata and a defined object identity scheme. Anyone administering the current storage can read its contents.

A single process owns the directory. Do not run multiple writers or edit files directly. Back up the entire root together. The local command provides no hosted service, quota enforcement or object reclamation.

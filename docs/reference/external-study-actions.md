# External study actions

| Action | What the learner sees | Result |
| --- | --- | --- |
| Create a canvas or open a new workspace | By default the app shows the title and target before granting access. Settings → Assistant → External assistant access can remember a canvas or trust paired clients on this device. | Poll the request ID for the receipt and current workspace binding. |
| Import or organize materials in the authorized workspace | The folder and drawer material picker refresh immediately. | The canvas toolbar or Cmd+Z reverses one operation. An edited copy is retained. |
| Propose cards | Review the preview and accept the batch. | The canvas toolbar undoes the batch. Edited cards and attached ink survive. |
| Request a recording | Confirm the lecture and artifact kinds. | Approved downloads enter the queue. Existing paused jobs stay paused. |
| Prepare local audio | Confirm the file and optional time range. | Transcription starts on the device. |
| Parse a PDF with MinerU | Review the file and provider, then the resolved upload destination. A different service domain is highlighted. | A changed file, credential or destination invalidates consent. |
| Add a schedule item | Review the proposed addition. | Undo removes the unchanged new item. Existing matches and later edits survive. |

## Proposed actions awaiting approval

The [anchor proposal](../specs/draft-unified-anchors.md) describes these actions. They are exercise cases for review. The public MCP registry remains at the [approved 34 tools](../specs/0052-tool-registry.md).

| Proposed action | What the learner reviews | Result |
| --- | --- | --- |
| `request_lecture_transcribe` | The selected lectures and a local transcription request with video retention disabled. | Acceptance queues the transcription. Use the request ID to check progress. An existing recording job cannot be converted into a transcription job. |
| `bind_canvas_course` | The existing course and the authorized notebook canvas. Lecture canvases cannot be rebound. | Add the course while preserving other bindings. Undo restores the previous list only if the learner has not changed it since. |

## Access and history

Calendar reads include only courses linked to the authorized canvas. The foreground owner can use a schedule receipt’s undo ID after restarting the daemon. See the [external study bridge specification](../specs/0041-external-mcp-canvas-and-material-bridge.md).

The canvas menu and Settings both return external assistants to foreground approval when access is revoked. The device keeps up to 2,048 write and decision records for 30 days, including import counts and filenames. The history survives a restart.

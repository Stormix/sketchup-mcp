# Local interfaces

The executable uses Blood's MCP session state machine, bounded line framing and stdio output. A reader handles stdin, two workers prepare independent requests, and the session loop handles replies, progress and cancellations. Writes are serialized by the host timer. Each server process gets a random agent ID.

## Live adapter

Each active host publishes a unique file under %LOCALAPPDATA%/SketchupMCP/sessions. The file contains session, port, token, build, ruby, pid and title. It inherits the Windows user profile permissions. Only the server and extension should read the credential. The public listing omits port and token. The extension binds IPv4 loopback on a dynamically assigned port.

Frames are compact UTF-8 JSON objects delimited by LF. Each request carries token, session, agent, id and action. Additional fields are revision, scope, ops, test_run and diagnostics. Replies carry ok, session, revision and results, or an error. Cancellation can arrive on another connection before the write reaches the queue. The early cancellation registry holds 128 entries for 30 seconds. Once commit starts, cancellation is too late. The receipt lookup remains available after an MCP reconnect to the same host session.

A batch contains operations with an op discriminator and named fields. Paths are dot-separated persistent IDs. Human changes, Undo, Redo and changes to the editing context invalidate the model index. The extension builds definitions on demand and indexes transformed instances and measurements lazily. It rejects changes to locked or stale paths. A managed definition also carries a geometry fingerprint to detect manual edits when regenerating it.

## Operation catalog

The schema directory contains JSON arrays grouped by domain. Each entry supplies op, description, action, properties and required. The generator adds the discriminator, rejects unknown top-level properties and compiles the catalog into the executable. Supported rules include object properties, required fields, additionalProperties, arrays and their item counts, string lengths, numeric bounds, booleans and enumerations. The planner checks geometric constraints after schema validation.

Drawing interpretation produces public operations and uncertainties for review. The live and offline paths share the geometry and architectural planners. Analysis obtains measured rows in pages and pins the same session and revision through the last page. The offline worker accepts only the subset described in the [SDK guide](offline.md).

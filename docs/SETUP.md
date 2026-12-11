# Setting up Tandem

This is the end-to-end path from nothing to a working installation: backend, chat, native app, then the optional layers (integrations, veins, and satellite services). Each stage works without the stages after it, and the system reports what is and isn't configured.

**The stack** (each component is a URL in config; topology is up to you):

| Piece | What it is | Required? |
|---|---|---|
| An OpenAI-compatible LLM server | llama.cpp / llama-swap / vLLM / Ollama / a hosted API: anything serving `/v1` | Yes |
| **Tandem.app** (this repo) | The native macOS client with direct streaming text chat and local history | Recommended |
| **vera-api** (this repo) | One FastAPI container that lights up the ambient and experimental surfaces (Pulse, veins, weather, research, knowledge collections, scheduler, actions) | Optional |
| Integrations (Home Assistant, Overseerr, Unraid, SearXNG, Reddit, Embeddings) | Each unlocks a capability | No |
| Satellite services (image, vision, coder) | Reference implementations of documented HTTP contracts | No |

> **Fastest path on a Mac.** Install the Mac app and point onboarding at an OpenAI-compatible endpoint ending in `/v1`. Text chat needs nothing else. For the optional ambient tier, open Settings, Services, Engine and choose **On this Mac**. The app downloads the packaged engine for its own version, verifies it, and runs it as a background service on `127.0.0.1`.

For optional cloud model evaluation, see the [OpenRouter setup and synthetic smoke test](OPENROUTER.md).

## 1. Prerequisites

- **An LLM endpoint**: any standard OpenAI-compatible `/v1` server with a capable instruct model.
- **Docker** (optional) on any Linux/macOS host for vera-api.

## 2. vera-api

```sh
git clone https://github.com/DisplacedForest/tandem.git && cd tandem
cp .env.example .env     # fill in what you run; everything unset degrades gracefully
docker compose up -d     # pulls the released ghcr.io/displacedforest/vera-api image
```

Compose pulls the released image by default. To run from source instead, uncomment `build: services/vera-api` in `docker-compose.yml` and use `docker compose up -d --build`.

### Local engine lifecycle

Remote URL and Off unregister the local engine and remove its login job. They preserve engine data. Stop also removes the job; when Local is still selected, reopening Tandem starts it again. Remove engine files removes only the job and downloaded binaries. Stop the engine before using the separate Delete data action.

An engine update verifies its download and stages the executable before stopping the current version. It retains the previous executable and launch settings until the new version answers its health check. Failed starts restore that previous version. An interrupted activation leaves a recovery record so reopening Tandem in Local mode restores the previous settings before trying another update. If recovery fails, Tandem keeps the recovery files and reports the failure. Binary rollback does not reverse changes an engine has already made to its data.

With `VERA_CONFIG_DIR` set, the app keeps what it stores inside that folder: its database and `config.json`, the engine's binaries, data, logs and job file (under a separate launchd identity, started explicitly by the app), and a `data` folder that holds attachments, project files, the assistant's files and memory check reports. Nothing in the default locations, `~/.vera` and the app's Application Support folder, is read, written or removed. The setting doesn't separate Keychain entries or app preferences, so a normal start with it still uses the same saved credentials and preferences. Selftests and screenshots never use them: they keep their own settings file, saved keys and preferences, and they can't reach anything off this Mac.

### Run the engine without Docker (macOS arm64)

Every release ships a packaged engine binary alongside the image. Download `vera-api-macos-arm64.zip` and its `.sha256` from the GitHub Release, verify with `shasum -a 256 -c vera-api-macos-arm64.zip.sha256`, unzip, and run `./vera-api/vera-api`. It serves on `127.0.0.1:8089` and keeps its data in `~/.vera/data`; `VERA_DATA_DIR`, `VERA_BIND`, and `VERA_PORT` override those defaults. Configuration is the same `.env` surface either way (export the variables or launch through a wrapper that sets them).

Then read the **config report**: vera-api prints exactly what is wired at startup, and it is the first thing to check when something is off:

```sh
curl localhost:8089/health
docker compose logs vera-api | head -60
```

### Companion work

Companion assignments run in the app's own task engine as the `companion` worker. Each run gets four model rounds and eight tool calls before it asks to continue, and a task stops at 32 rounds or 64 calls in total. The working transcript is capped at 32 messages and 128 KiB, and large tool results are shortened to fit. A run you start by asking in the companion conversation is offered the tools turned on in Settings and Plugins. A scheduled run, or one Tandem starts on its own, is offered read tools only, and a call that would change something is refused in code whatever the rules say. It keeps going with what it can read, and its report ends with what it left undone.

Companion work that left something undone, handed a step back to you or was cut short says Partly done, Needs you or Work stopped on its card and in the work lists, never with a checkmark. Ask the companion about it and it knows the work is only partly finished. Work you hand to your companion is listed under a short title, or under its document's first heading or your own message if it has none. A step that failed and then worked when it was tried again counts as done. Work you handed off from a conversation that only answered, without looking anything up or changing anything, says Replied. Whether every part you asked for was really done isn't checked yet.

Short answers are delivered in the conversation. Work becomes a document when you ask for something to keep, like a document, plan, list or letter, or when the result is long or laid out like a document.

Every tool declares whether it reads or writes. Reads that fail with a network timeout retry twice. Writes are never retried. Before a write runs, the app records the exact action, its arguments, the rules and folder access in effect and a ten-minute expiry, then admits it in one database transaction that also checks the task is still running and not canceled. A tool that can accept an idempotency key receives one, and a tool that can look up its own result is asked after a timeout or relaunch whether the action happened. Built-in tools can't look up their own results yet, so an interrupted write from them is reported as uncertain and the person is asked. A local record of an action can't prove a remote service applied it exactly once.

### Durable task API

The task engine runs inside the existing vera-api process. `TASK_DB_PATH` defaults to `tasks.db` under the resolved `VERA_DATA_DIR`, so Docker and the packaged Mac engine use the same storage behavior. Existing stores are unchanged. Run one API process per task database: a process lock rejects a second dispatcher. Keep the database and its WAL together, and use SQLite's backup API for live snapshots.

The `research` worker is registered when the API starts. `GET /tasks` returns persisted tasks and available worker types; `POST /tasks` returns HTTP 503 for an unconfigured worker without creating a record. Native chat still connects directly to its model endpoint. The queue coordinates native inference but does not provide household access controls. Keep the API within the same trusted deployment boundary as its other capabilities.

| Endpoint | Contract |
| --- | --- |
| `POST /tasks` | JSON `worker_type`, `payload`, and required `idempotency_key`. An identical retry returns the original task; conflicting reuse returns 409. |
| `GET /tasks` | Newest first, `limit` from 1 to 200. Pass the previous page's last task ID as `before` for stable pagination, including equal timestamps. |
| `GET /tasks/{id}` | Current lifecycle, checkpoint, result, and pending decision. |
| `POST /tasks/{id}/cancel` | Stops queued or waiting work immediately; running work stops at the next step boundary. Repeated cancellation is harmless. |
| `POST /tasks/{id}/decision` | JSON `decision_id`, `idempotency_key`, and `reply` object. Only the current decision accepts a new reply. Identical retries do not requeue work twice. |
| `GET /tasks/events` | SSE events with global numeric IDs. Reconnect using `Last-Event-ID`; optional `task_id` filters events without changing cursor meaning. `after` supplies an initial cursor when the header is absent. |

The stream replays committed events in ascending order before following new events. IDs can have gaps and clients should deduplicate by ID. An invalid cursor returns 422, a cursor beyond the current store returns 409, and a cursor from another task is valid within the same database. Events are append-only, have no retention limit yet, and emit a keepalive during idle periods. Do not reuse a cursor after switching or replacing the database.

The source and packaged engine share a disposable HTTP contract for task persistence and event replay. It checks reconnection across multiple event batches after killing and restarting the engine. This verifies the task API; it does not establish an external event subscription or exactly-once tool effects. See [contributor verification](../CONTRIBUTING.md) for the source and packaged commands.

Each worker step atomically saves its checkpoint, lifecycle and event. Recovery returns interrupted running tasks to the queue at their last committed checkpoint; a pending cancel becomes canceled. Queued, blocked, decision-waiting, and terminal tasks retain their state. Eligible steps run FIFO and requeue behind waiting work after yielding. Unknown worker types stay queued until their implementation is configured. A blocked task needs a guarded `TaskStore.resume`; an enrolled native app can resume its own native-unavailable checkpoint. Other user-facing retries use a decision.

Worker implementations register an async `step(task)` with `tasks.register_worker` before startup and declare a finite timeout in seconds. An optional payload validator rejects invalid new requests with HTTP 422 before persistence. Validators must be synchronous, fast local schema checks without I/O because they run inside the creation transaction. Existing request replay and conflicting key reuse are resolved before validation, and validators cannot rewrite the saved payload. Optional immutable tool names describe the trusted worker implementation; they do not grant model-selected access or create a sandbox. A step receives a snapshot with `id`, `payload`, `checkpoint`, and `decision_reply`, and returns `task_store.StepResult` with a lifecycle, checkpoint, optional result, and event data. A decision reply is the supplied object and is cleared by the next committed step. New decisions receive unique server-owned IDs. Payload, checkpoint, result, decision and reply objects each have a 256 KiB encoded JSON limit; event data has a 16 KiB limit. Values must be valid JSON without nonfinite numbers.

Timeouts and worker errors record failure with the last checkpoint. Cancellation has a bounded grace period. A worker that keeps running makes the task engine unavailable and retains database ownership until it exits or the process dies; its late result is discarded. Shutdown wakes the dispatcher and fences claims only after execution ends. Steps must be asynchronous and must not block the event loop. Storage commits retry bounded transient errors without rerunning the step; persistent errors make task endpoints unavailable until the engine restarts after the underlying problem is fixed. This API does not provide exactly-once external effects. Workers must not perform side-effecting tools until a separate durable action protocol handles their crash windows and approval boundaries.

Submit background research with `POST /tasks`:

```json
{
  "worker_type": "research",
  "payload": {"query": "What evidence answers this question?", "use_rag": false},
  "idempotency_key": "research-request-1"
}
```

Research uses the existing configured model and web search integrations. `use_rag` defaults to `true` and includes the existing local document store; set it to `false` for web-only work. `query` accepts 1 to 5,000 characters, `subquestions` accepts 1 to 5 (default 4), and `pages_per_q` accepts 0 to 4 (default 2). Each step has a 180-second deadline. Checkpoints retain up to 14 sources with 1,500 characters of evidence each. Source metadata, errors, and the report are bounded to fit the task store.

Read the saved report and source list from `result` on `GET /tasks/{task_id}`. Progress events include numbered source titles without full source text. Report checks require numeric citations to refer to gathered sources; they do not verify every claim. If there are no usable sources or the model returns an unusable report, the task waits for a decision and preserves its evidence. After resolving the cause, submit `POST /tasks/{task_id}/decision` with the current `decision_id`, a new `idempotency_key`, and `"reply": {"action": "retry"}`. Cancel remains available through the normal task endpoint. A restart can repeat an interrupted read-only search or model call, but committed steps and their source events are not repeated. `POST /research` retains its existing blocking response contract for existing API callers. Native foreground chat no longer advertises it.

### Saved API keys

Opening Tandem and saving unrelated settings leave existing Keychain items unchanged. Explicit key edits update the existing item in place; clearing an edited field removes only that credential. A denied read does not mean a key is missing and never authorizes deletion. Failed edits remain available to retry, with a visible error in endpoint and vision-bridge settings. Legacy configuration keys migrate only on Save after a confirmed missing Keychain item; migration conflicts preserve the original configuration.

This preserves Keychain item continuity. Ad-hoc app builds still have changing code identities, so this change alone does not remove prompts caused by replacing the signed app.

### Native session recovery

The narrow global rail stays visible when you collapse the chat sidebar. A strip across the top of the window holds back and forward, which step through the chats and screens you've had open, and the button that shows and hides the sidebar. They sit just right of the close, minimise and zoom buttons on every screen. Each conversation has a small bar floating at its top that messages scroll under: an ordinary chat shows its title in the middle once it has one, and its more button at the top right offers the same actions as the chat's row in the sidebar (Rename, Pin or Unpin, Instructions, Move to project, Remove from project, the memory suggestions setting and Delete). Home returns to conversations; Library, Scheduled and Plugins open their own destinations. More contains Projects management, Pulse, Workflows, Activity and Memory. Expand a named project in the adjacent sidebar to open its chats. Hover a project row to preview its chat count and source folders without leaving the current chat. Project options also opens the preview from the keyboard. Edit project opens a focused editor: name, instructions and source folders change only on Save, and Cancel discards those edits. Manage project files opens a separate file manager where adding or removing files saves immediately. The plus beside Projects creates a project.

Project chats keep the project name beneath the composer, with Files and Plugins beside it. The project name opens its editor. Files offers Add files to this chat, Add folder… and Manage project files. A new project chat starts with a focused prompt; switching chats keeps each draft separate. Ordinary New chat starts outside the project.

Choose your companion's tile at the top of the sidebar (its figure, large, with its name under it) to return to the ongoing assistant thread, which keeps its own history and draft. The badge on the figure is green when nothing is waiting and changes when there is something new for you or a question to answer. Choose the round plus button above the tile for a separate ordinary conversation, and the search button beside it to search your chats. Drafts are kept per conversation, and there is no per-chat mode switch. Ordinary answers run in order within their conversation; a queued follow-up captures completed predecessor context when it starts. Reopened conversations saved by earlier versions use the same ordered behavior for new messages. Previously accepted work and explicit retries retain their saved execution state.

The app persists the user message, reply placeholder, and pending turn in one local SQLite transaction. Two foreground turns may run across app instances, with at most eight pending messages. A running turn has a five-minute outer deadline in addition to individual tool limits. Claims are atomic and bind the original endpoint, model, saved profile, options, tool selection, and attachment route. Changed or unavailable settings pause the saved message instead of sending it elsewhere. Text turns do not depend on an unused vision bridge. A keyed bridge without a stable saved binding requires a new message after restart when an image actually uses it.

Recovery distinguishes never-sent messages from requests that might already have reached a provider or tool. It detects a dead owning process and interrupts that answer, including when another app instance remains open. Tool dispatch writes its uncertainty marker before execution. Retry refuses to replay uncertain actions, even when the tool did not require a confirmation dialog. Explicit retries of older interrupted history keep their original message IDs and use only replay-safe research tools. If the final state cannot save, the app retains that answer's local ownership and retries only the state write. It does not repeat provider or tool work, and the queue continues once storage recovers. Provider credentials are not stored in turn records.

### Long chats

An ordinary chat that gets long is compacted instead of losing its oldest messages. The saved conversation never changes and every message stays on screen. Only what is sent to the model changes.

Before each model request the app compares the request with a compaction point. The point is the smaller of half the room the model's context leaves for input and 24,000 tokens, and never less than 6,000 tokens above the part of the request that is the same every time (the instructions and the tool list). It is worked out from the context size alone, the same way for every model. Past the point, two things happen in order:

1. Old tool results are cleared from what is sent. The three most recent stay word for word and each older one becomes one line naming the tool. If that brings the request under the point, nothing else happens.
2. Otherwise the model writes one summary of the earlier part of the conversation, and the request becomes the summary plus the recent messages. A line in the conversation, "Earlier messages were summarized.", marks where, and opens to show the summary.

A chat that has sat idle and is over half its point is compacted the same way, so the next message starts from a shorter request. Sending `/compact` in a chat summarizes it right away, and words after it say what to keep, for example `/compact keep the budget numbers`. Whatever the point, a request is compacted before it passes 85% of the input room. When the context size isn't known, nothing is compacted automatically and `/compact` still works. The companion conversation is not compacted.

| Variable | Default | Meaning |
|---|---|---|
| `VERA_COMPACT_ROOM_DIVISOR` | `2` | The compaction point is the input room divided by this. |
| `VERA_COMPACT_MOST_TOKENS` | `24000` | The share of the room is capped at this many tokens. |
| `VERA_COMPACT_HEADROOM_TOKENS` | `6000` | The compaction point is at least this far above the instructions and the tool list. |
| `VERA_COMPACT_IDLE_SECONDS` | `600` | How long a chat sits idle before it is compacted ahead of time. |
| `VERA_COMPACT_KEPT_TOOL_RESULTS` | `3` | How many of the most recent tool results stay word for word. |

Values must be positive whole numbers; anything else uses the default.

### Native background research

The Research and documents switch in Settings, Tools (previously called Background work, and before that Deep research) turns on both research and documents. It exposes `create_background_task` during typed chat. Required fields are `worker_type` (`research` or `document`), `objective` and `asked_for_in` (`reply` when the person asked for the result in the reply, `document` when they asked for a document or did not say; a document asked for in the reply is not started). `deliverables` is optional: any number of items of any length, or none. The objective and all deliverables together can be as long as one saved request holds, about 245,000 characters of plain text (less for text with many accented or non-Latin characters, since its size as stored also counts). Anything longer is refused with both numbers and nothing is started. Long material is not refused below that: it is condensed in steps, as described in [Resource policy](#resource-policy). With no `title`, a short title is derived from the first line of the objective. An optional `title` (one line, up to 200 characters) names the result. Research needs a SearXNG URL from Settings, Search. With none set, the handoff is refused with a plain explanation. Documents do not search the web. Foreground chat uses this durable handoff for explicitly requested research and documents. Ordinary chat retains short web lookups through the search tool. Background handoff needs durable local chat storage. The original chat shows a persistent card with progress, Stop, and an explicit Retry when it applies. Completion adds one read-only artifact: a cited report for research, a markdown document for a document task. Either one also appears in [Library](#library). The app restores cards after restart and refreshes saved task state before saving progress. Known task IDs are never recreated after a missing-task response. Saved reports stay readable if search is later unset.

The app saves a unique creation key, exact request, original conversation/message references, and model profile binding in its existing SQLite database before sending the request. Repeated handoff calls within the same user turn reuse that exact record, including when the model paraphrases the objective. Only a direct research or document request in the current message enables this handoff; quoted requests and earlier turns do not. Explicit “Do not use any tools” instructions remove every tool for that turn, and the same restriction is checked before dispatch. Direct English phrases such as “Please research lunar ice” or “Start background research about lunar ice” are supported. Send a new message for a separate research task. Restart and lost-response recovery replay the original body and key. Deleting a conversation marks unfinished handoffs for cancellation, including requests whose creation acknowledgment was lost. Once the orphaned request resolves to a terminal outcome, its content is removed; only a minimal reservation tombstone remains.

Research uses web sources only. The app's engine runs in process: it plans sub-questions, searches the configured SearXNG, reads pages with the same fetching as the `fetch_page` tool, and synthesizes a report with numbered citations. The document worker outlines, drafts and revises each section with one bounded model call per step, and honours briefs that ask for exactly N bullets. How much each step sends comes from one [resource policy](#resource-policy). No section and no plan has a set length or count: a document is as long as it needs to be. A section is asked for as plain Markdown and the reply is the section as written, apart from blank lines and trailing spaces at its edges, line endings, a code fence around the whole reply that has no language or is marked Markdown, and a repeated copy of the section's own heading. A code block in another language, or an object shown as an example, is content. A reply that opens with the earlier object form is still read for its text. The plan and a split are asked for as a structured reply. A reply that comes back empty, can't be read, or has stray control characters, or a plan that isn't the object asked for, is asked for again with the reason, up to twice for that step. A request that times out or can't reach the model gets one automatic retry of its own. If a split would make the plan too long to send with each section, the split is asked for again with a character budget for the new sections. A reply cut short is never kept. A cut-off section is split into two or more narrower sections that take its place, a cut-off plan is asked for again with fewer, broader sections, and a cut-off revision is asked for again no longer than the draft. After two tries at the same step a draft or a plan pauses with a plain reason and Retry, and Retry gets its own two tries. A revision that still fails keeps the draft as written, and the card says it wasn't revised.

#### Resource policy

Documents, research and companion work size every step from one policy instead of fixed numbers of their own. Its inputs are the model's context size, your Max output tokens if you set one, and whether reasoning is on. The context size comes from the endpoint's model list when it reports one (the list is read once per launch, when the first piece of work starts), then from your Context length ceiling setting, then from one documented default of 32,000 tokens. Background work sets no output limit of its own. A quarter of the context is left for the reply when you haven't set one, and half of the reply room goes to reasoning when it's on.

In an ordinary chat, a small ring appears in the message box once the conversation is halfway to the point where older messages get summarized. Click it to see about how much of the model's context is used, what is using it (messages, tool results, tools, instructions, your rules, the room kept for the reply) and the Compact at setting. Compact at is one setting for every chat and every model. Automatic picks the smaller of half the room the model leaves for input and 24,000 tokens, and never less than 6,000 tokens above what the instructions and tools already take. You can pick a lower or higher step, never past what the model can hold. The amounts are estimates. If the model's server doesn't report a context size, the panel says so and shows what's used without a percentage. The ring shows a chat's most recent request, so a chat you haven't sent to since opening the app shows none until you do.

Long companion work can have its earlier steps summarized to make room. What the work was asked to do, and anything it was told not to do, is kept by the app and put into every request word for word, so a summary can't soften or drop it. In an ordinary chat that has been summarized, the app also sends the list of changes it has on record from the summarized part (files written, things sent or removed), so the model doesn't depend on the summary to know what was already done. A change whose outcome isn't known is listed as unknown.

When a document's brief and inputs are longer than half of the prompt room, the worker condenses them first, in parts that fit, keeping every requirement, name and number, and saves each condensed part as it goes, so a relaunch carries on where it stopped. Each pass must make the material smaller or the work pauses with Retry. The plan then has as many sections as the document needs. Every later request carries the whole plan, so if it can't fit next to the brief and inputs, the plan is asked for again with a character budget worked out from the prompt room that's left, up to twice. If a section's revision can't fit, the draft is kept and the card says it wasn't revised. Research that gathers more than one prompt holds reads its sources in batches, keeping each source's number, then writes the report from those notes, so every source can be cited.

Past the model's context, what bounds a document is how much the app's own local store holds. Work in progress is saved after every step, and that saved progress has a fixed size of about 700,000 bytes, so a very long document stops partway and says to ask for it as two documents. One finished result can be up to 6,000,000 bytes, a research report up to 262,144. A finished document or report too large to save fails with both numbers. Work saved before this policy keeps the prompt size it started with. Every number the policy uses is defined in one place with its reason. The cause of a failed model reply (cut short, empty, unusable, unreadable, too large, a provider error) is saved with the step, the HTTP status and the finish reason, without the prompt or the reply, for troubleshooting. Every worker prompt carries the assistant name set in Settings, Identity. The app chooses the execution endpoint and model from its saved binding, refuses redirects, and supplies no tools or images to background generation. Provider credentials are never part of a prompt.

When a document starts in the chat you're looking at, the companion's conversation included, it opens in a pane beside the chat. **Open document** on its card opens it again. The pane shows the sections written so far and fills in as each one is saved. The finished document opens in the same pane, from its result or from its finished entry in the work list. Closing the pane doesn't stop the writing. Stop stays on the card. In a narrow window the document takes the chat's place, with **Back to chat** to return. If a document is stopped, or can't be finished after some of it was written, what was written stays. The pane says so above the text, and its card offers **Open document** when there's something to open. A document that couldn't finish after some of it was written arrives as that card at the bottom of the chat.

A document open beside the chat can be downloaded as Markdown, PDF or Word from the **Download** button at the top of the document. Pick a format, choose where to save it, and the file is written there. The PDF and Word files keep the document's headings, lists, tables, links and code, in black on white.

Native generation separates a 10-second connect-and-send deadline from a 45-second read-inactivity deadline and the admitted overall cutoff. Connect-and-send covers DNS, connection, TLS and sending the nonempty request body; it ends on the body-upload callback or an earlier response, not on delayed response headers. A silent provider can therefore reach the read-inactivity limit before the overall deadline. Up to two seconds (10% for short test budgets) is reserved before the admission cutoff for completion delivery; this is best effort, not guaranteed receipt. Cancellation and all deadline failures keep their original reservation spent, and late output cannot replace the saved outcome.

Typed `native_generation_timing` records in the macOS unified log contain only the phase (plan, synthesize, outline, draft or revise), fixed outcome, HTTP status when available, and monotonic setup, headers, completion and optional DNS, connection and TLS durations. Missing transport metrics are omitted. These records contain no endpoint URLs, prompts, response bodies, headers, credentials or remote error text. A generic transport timeout stays unclassified when its phase cannot be established.

The original saved profile must still exist with the same endpoint and model. Active-profile changes do not retarget existing work. Credential lookup is noninteractive; a locked or missing required credential leaves work waiting. Each saved profile binding still carries a request allowance, a 64 KiB text-input limit and a 1,024-token output limit, but the app's own research and document work doesn't enforce the allowance or the output limit, and the 64 KiB limit applies only to work saved before context sizes were recorded. Completed generation responses are cached locally. An uncertain request after a crash is never resent automatically under the same generation identity. A user retry stages a new attempt. Provider account limits remain authoritative.

Cards and report blocks are saved separately from foreground reply text, so a later stream update cannot erase a completed report. The report view accepts only web link actions without embedded credentials and does not fetch embedded Markdown images.

Your companion's persistent conversation subscribes to the same TaskStore event API through its app-owned runtime connection. The app keeps the private session capability inside the connection owner. Event IDs trigger scoped task and transcript refreshes; they do not grant approval or declare completion. A cursor is saved only after the authoritative refresh succeeds, and reconnects replay from that cursor. Restart rehydrates tasks and transcript before resubscribing. Cards attach to the original handoff reply, or to the originating request if its reply was interrupted. Completed file outputs are revalidated against the configured workspace when opened. Closing the connection cancels the subscription. This is task progress, not an external MCP event subscription.

Background research runs in the app's own task engine. Tasks, their append-only event log and decision replies live in the app's local database next to the conversations. One background step runs at a time, a relaunch resumes queued and interrupted tasks from their last saved step without repeating a finished one, and Stop on the card ends the task at its next step. Model calls for a task use the saved profile that started it and wait while you are chatting. Search and page reads for research go straight to the SearXNG URL from Settings, Search. Offline tests use temporary databases and scripted model responses; the default `--selftest` covers the engine, and `mise run native-task-test` covers the session fixtures without reading live credentials or calling a paid provider.

### Document tasks

A simple explicit count such as “with three bullet points” or “exactly 3 bullets” creates one list body with one document title. Counts from one through twenty are supported. The worker validates the count after drafting, revision and before publication. A list with the wrong count is asked for again, up to twice. After that a draft waits for an explicit retry, and a revision keeps the draft. Quoted, ambiguous, ranged or per-section counts retain the general section workflow. Existing saved section plans are not rewritten.

The existing task engine registers a `document` worker. Submit work through `POST /tasks` with a fresh idempotency key:

```json
{
  "worker_type": "document",
  "idempotency_key": "draft-project-plan-1",
  "payload": {
    "title": "Project plan",
    "brief": "Write a practical plan from the supplied notes.",
    "inputs": ["The first milestone is a working prototype."],
    "max_sections": 4
  }
}
```

The title is limited to 200 characters, the brief to 5,000, and inputs to eight texts of up to 4,000 characters each. `max_sections` ranges from one to six and defaults to four. No tools, browsing, native model binding, or provider credentials are accepted in this payload. The existing shared model integration must be enabled and configured. Missing configuration pauses work for an explicit retry instead of reading a native app credential or silently choosing another provider. The enabled integration, endpoint, and model are checked again after admission immediately before sending. A queued request whose configuration changed pauses without sending its inputs to the previous endpoint.

The worker saves an outline, condenses long material first when it has to, drafts each section, revises each section, and assembles Markdown without a final model call. Section sizes follow the [resource policy](#resource-policy). Progress uses the existing task event stream with phase and section counts; it contains no draft text. Cancel preserves the last committed checkpoint. The runtime and task database remain the same as research.

| Variable | Default | Meaning |
| --- | --- | --- |
| `DOCUMENT_STEP_TIMEOUT_SECONDS` | `30` | Total model-step deadline, including admission and structured-output repairs; capped at 90 seconds. |
| `DOCUMENT_MAX_TOKENS` | `2000` | Maximum tokens per model call, capped at 4,000. |

Invalid or nonpositive values use the default. `STRUCTURED_REPAIR_ATTEMPTS` applies with at most two repairs within that same step deadline. Each generation also follows the existing background admission limit. A persisted intent distinguishes a fresh step from an interrupted request. After an uncertain model request, the task waits in `needs_decision`; reply with the current decision ID, a fresh idempotency key and `{"action":"retry"}`. A retry may repeat provider usage. Finished sections are retained and not regenerated automatically.

A completed task's `result` contains `kind: "document_report"`, `title`, `markdown`, a short `spoken_text`, and `display_blocks` using Tandem's existing nested artifact envelope. Artifact identity is the task ID, content is in `artifact.report`, and `sources` is empty. The complete document remains in the task database; no filesystem path or remote image is opened automatically. Source-free Markdown preserves literal reference markers and Sources headings in the native artifact renderer. Native typed decoding and rendering are covered by an engine-result consumer test. The Mac app's own document worker is separate and runs in its in-app task engine.

## Inference admission

The app arbitrates model admission in process. A foreground chat turn is admitted immediately. Background calls (research steps, automatic memory extraction) wait while a foreground turn is active on the same endpoint and for a short cooldown after it, two seconds by default, set with `VERA_FOREGROUND_COOLDOWN_SECONDS`. One background call runs at a time per endpoint, and each waits at most its requested window before giving up. The model request itself still goes directly from the Mac to its configured endpoint with its Keychain-owned credential. The engine's own `POST /inference/admission` routes remain for its workers; the app no longer calls them.

Native chat constructors used by the app, including settings reloads and vision bridging, join foreground admission. Automatic native memory extraction joins the background class; explicit memory-change requests join foreground. Embeddings and reranking bypass this policy.

Research, document and companion work in the app asks the model for a streamed reply and sends the profile's saved chat template options. A server that ignores the streaming flag and answers with one JSON body still works. Each request has four limits. Time spent waiting in line behind foreground work doesn't count against them; a request waits in line at most one request ceiling, and each research, document or companion step allows for that wait, one full request and two more minutes of other work.

| Variable | Default | Meaning |
| --- | --- | --- |
| `VERA_BACKGROUND_CONNECT_SECONDS` | `10` | Connecting and sending the request. Reading the endpoint's key from the Keychain gets the same limit. If the read hangs, the request waits for the next check instead of holding the app, and only one read per endpoint is ever outstanding. |
| `VERA_BACKGROUND_FIRST_REPLY_SECONDS` | `180` | From the request being sent to the first reply text, reasoning, tool call or finish. Response headers and empty opening events don't count, so a long prompt can be read in this window. |
| `VERA_BACKGROUND_REPLY_IDLE_SECONDS` | `45` | Longest silence between response bytes once the reply has started. |
| `VERA_BACKGROUND_REQUEST_SECONDS` | `600` | Ceiling for one whole request, and the longest it waits in line. |

Values must be positive numbers of seconds; anything else uses the default. A request that runs past any of these fails as a request that took too long. Each request logs one `native_generation_timing` line with the time to response headers, the first body byte, the first reply and the finish.

A chat reply's model requests have no total time limit. Each request, including each tool round and the closing answer after tools, waits for a sign of life instead.

| Variable | Default | Meaning |
| --- | --- | --- |
| `VERA_CHAT_CONNECT_SECONDS` | `10` | Connecting and sending the request. |
| `VERA_CHAT_FIRST_LINE_SECONDS` | `120` | From the request being sent to the first line back of any kind. A reply that isn't streamed must start arriving in this window. |
| `VERA_CHAT_QUIET_SECONDS` | `120` | Longest time with no line at all after the first one. Any line counts: reply text, thinking, part of a tool call, an empty event or a keep-alive. |

Values must be positive numbers of seconds; anything else uses the default. A reply otherwise ends when the model finishes, when you press Stop, at the provider's own output limit, or once its reply text, thinking and tool call text together pass 4 MiB. A reply that ends early keeps the text so far and can be retried. While a chat reply is running, background calls on the same endpoint wait for it.

| Variable | Default | Meaning |
| --- | --- | --- |
| `INFERENCE_BACKGROUND_SLOTS` | `1` | Maximum admitted background generations per resource, from 1 to 32. |
| `INFERENCE_BACKGROUND_SECONDS` | `20` | Total deadline for a generic background generation. |
| `INFERENCE_RESEARCH_PLAN_SECONDS` | `30` | Internal native research planning deadline, positive and at most 90 seconds. |
| `INFERENCE_RESEARCH_SYNTHESIS_SECONDS` | `60` | Internal native research synthesis deadline, positive and at most 90 seconds. |
| `INFERENCE_FOREGROUND_SECONDS` | `600` | Upper bound for foreground generation. Existing API calls retain their shorter declared limits. |
| `INFERENCE_CLEANUP_SECONDS` | `2` | Additional logical lease lifetime for transport cancellation cleanup. |
| `INFERENCE_PENDING_SECONDS` | `10` | Pending request lifetime, refreshed only while it is still waiting. |
| `INFERENCE_RESOURCE_GROUPS` | `{}` | Optional JSON mapping of endpoint fingerprints to a shared group name. |

Explicit research phase variables take precedence. If a phase variable is absent but `INFERENCE_BACKGROUND_SECONDS` is explicitly set, that legacy limit also caps the phase (up to 90 seconds). With neither setting present, planning defaults to 30 seconds and synthesis to 60 seconds.

Endpoint identity lowercases scheme and host, removes default ports and trailing slashes, and hashes the origin plus base path. User information, query strings, and fragments are excluded. Models served by the same base URL share capacity. Distinct URLs sharing a generation resource need an explicit common group; the engine cannot infer hardware placement. Use the same canonical base endpoint in the native app and backend, or map both fingerprints to one group.

A foreground intent is persisted before the native provider request begins. Queued background work cannot pass a pending or active foreground reservation. An already admitted background request is not preempted. Native research has separate internal planning and synthesis budgets; public admission calls and other background generation retain the generic limit. At the default research settings a foreground request can wait up to 60 seconds plus cleanup for admitted research, so this does not promise constant foreground latency. The queue allowance includes the longest configured background budget. With multiple background slots, foreground waits for the current admitted wave, bounded by the largest remaining generation window plus cleanup allowance, not by the depth of the background queue. `model_client.complete` routes through admission automatically; durable worker context selects background, and interactive API call sites can explicitly pass `priority="foreground"`. Untagged legacy API generation retains foreground treatment and its declared duration; preexisting scheduler, Pulse and authoring surfaces outside the durable worker runtime are not automatically reclassified as background. Individual generation timeouts apply inside the worker's separate step deadline, including repair calls.

Successful idle foreground admission has no scheduler sleep or queue delay. Native coordination adds a control round trip before generation and a release round trip afterward; it does not promise unchanged total network latency. The native integration tests report measured elapsed and admission-handler time against a local synthetic endpoint.

Repeated acquisition uses the same UUID and cannot renew an admitted generation. Lost responses can be retried safely; cancellation before acquisition creates a tombstone that rejects a delayed grant. Pending intents and unexpired admitted windows survive an API restart before new background work can proceed. Clients measure elapsed time with a monotonic clock and conservatively subtract the whole admission round trip from the server's remaining budget, so Mac and engine clocks need not be synchronized. Within one engine process, expiry is monotonic. After a restart, persisted wall-clock remaining time is clamped to the original configured duration plus cleanup allowance; a host clock correction across a restart can shorten or extend that recovery window within this bound.

Clients stop accepting output at the generation cutoff and request local cancellation. A late response or frame is discarded. A lease expires at its fixed deadline plus cleanup allowance even if release is lost or the client exits. Expiry releases scheduling capacity only: it does not claim the remote provider has stopped computing. The policy makes no GPU-preemption or remote-termination guarantee. A worker that refuses cancellation can still make its task dispatcher unavailable, while the independent foreground admission route remains usable after the bounded lease expires.

### The `.env` walkthrough

`.env.example` is fully commented and is the authoritative reference; every variable the stack reads is in it (a test enforces this). The variables that matter first:

| Block | Variables | What it unlocks |
|---|---|---|
| Core LLM | `VERA_BASE`, `VERA_MODEL` | Everything generated: Pulse briefings, card text, judges |
| Web search | `SEARXNG_BASE` (+ optional `PLAYWRIGHT_WS`) | vera-api's own research, Pulse sourcing, and watcher veins. The Mac app does not use it: it reaches SearXNG directly through Settings, Search |
| Identity | `VERA_OWNER_ID`, `VERA_OWNER_NAME`, `HOME_LOCATION_NAME`, `HOME_TZ`, `WEATHER_LAT`/`LON`, `TEMPERATURE_UNIT` | Personalization, the owner id that cards/read marks/profiles are keyed by (defaults to `owner`) and that seeds the household roster, schedules in your timezone, weather anchoring |
| Coder | `DREAM_BASE`, `DREAM_MODEL`, `DREAM_TOOL_PROTOCOL` | Cross-model claim auditing + fact verification |
| Audit hooks | `AUDIT_WAKE_URL`, `AUDIT_RELEASE_URL` | Cross-model claim audits on every Pulse run when the audit model is served on demand (POSTed before/after the batched end-of-run audit; unset = no hook calls) |
| Embeddings | `VERA_EMBED_URL`, `VERA_EMBED_MODEL` | Document knowledge collections (upload, indexing, retrieval that grounds research and chat) plus Profile Graph dedup and Pulse novelty math; unset, collection management still works while indexing and retrieval report unconfigured |
| Image gen | `VERA_IMAGE_BASE`, `IMAGE_PROTOCOL` | Generated cover art on Pulse cards |
| Vision review | `VERA_VISION_BASE`, `VERA_VISION_MODEL` | Optional Pulse cover-art review and one retry |
| Scout sources | `GITHUB_API_BASE`, `ARXIV_BASE` (default to public endpoints); Reddit is a plugin (`REDDIT_CLIENT_ID`/`REDDIT_CLIENT_SECRET`, register a script app at reddit.com/prefs/apps) | Pulse candidate search across github/papers/reddit; news and local ride `SEARXNG_BASE`, weather rides `WEATHER_LAT`/`LON` |

Two conventions:

- **Endpoints are `*_BASE`, credentials are `*_KEY`.** Older names still work; the config report flags them with their replacement.
- **Unset means off, visibly.** A capability without its endpoint reports itself as not configured. It never fakes output and never affects other capabilities.

Integrations (Home Assistant and the rest) can be set in `.env` for headless installs; the Plugins store in Settings in step 3 is the recommended path.

### The household roster

Tandem serves the people on a roster, and each person gets their own Pulse feed, read state, interests, and persona. What Tandem knows about the house stays shared: one set of house facts, one world model, one of everything that is about the home rather than about a person.

You do not have to configure any of this. On first start the roster seeds itself with one member from `VERA_OWNER_ID` and `VERA_OWNER_NAME`, so a single-person install behaves exactly as it always has, and an existing deployment keeps the id its cards and profiles are already written under. Nothing is re-keyed and no people ship with the repo.

To add someone, POST a display name to `/household`. The response carries a generated id; that id is the person, and it never changes. `GET /household` lists members, `PATCH /household/{id}` renames one, and `/household/{id}/disable` takes them out of the rotation without deleting anything they have. A disabled member stops getting Pulse runs and their existing rows stay put, so enabling them again picks up where they left off.

Clients say who they are with the `X-Vera-User` header, carrying the member id. A request with no header resolves to the owner, which is what keeps older clients working. A header naming someone who does not exist, or who is disabled, is refused.

One caveat while this is the whole of it: the header is trusted. The roster separates people from each other, it does not yet verify them, so anyone who can reach the API can name any member. Treat it as separate rather than private until credentials land, and keep the API on a network you trust.

### Reference corpus sync

`scripts/rag-sync.py` reconciles a folder tree of reference documents into vera-api document collections: it walks `REFERENCE_ROOT/<domain>/`, uploads new and changed files, removes deleted ones, and is safe to re-run. It needs the vera-api base URL, passed as `--vera-api-base` or read from `VERA_API_BASE`, and has no default. `scripts/vera-rag-sync.sh` is the cron wrapper: it exports `REFERENCE_ROOT`, and when `VERA_API_BASE` is not already in the environment it reads it from the deployed vera-api env file (`VERA_API_ENV_FILE`).

## 3. The Mac app

**From a release** (macOS 26 Tahoe or later; earlier macOS can run releases up to 0.2.x): download `Tandem.app.zip` from the [latest release](https://github.com/DisplacedForest/tandem/releases/latest), unzip, and drag `Tandem.app` to Applications. The app is ad-hoc signed (no notarization), so macOS quarantines the first launch: right-click → **Open** once, and it runs normally from then on. The app checks Releases. An update must pass signature validation and match the installed app's designated signing requirement before an atomic replacement retains the previous bundle for rollback. Different ad-hoc builds normally fail that identity check. See [app replacement and recovery](../apps/vera-mac/scripts/app-replacement/README.md) for receipt inspection and rollback.

Releases before the bundle was renamed shipped `Vera.app.zip`, and an app installed from one of them cannot download the renamed asset. Upgrade from those once by hand: download `Tandem.app.zip`, drag `Tandem.app` to Applications and remove `Vera.app`. The current bundle identifier is `app.tandem.mac`. Existing settings and conversations retain their storage locations. Builds installed from `deploy.sh` migrate the previous app identity while verifying its signing identity and retaining a rollback copy. macOS may ask you to authorize existing keychain credentials or grant app permissions again after the identity changes.

**From source** (Swift toolchain):

```sh
cd apps/vera-mac
swift build -c release
scripts/deploy.sh    # packages Tandem.app and installs it to /Applications
```

### Stable signing for local builds

`apps/vera-mac/scripts/package.sh` builds a bundle without installing or launching it. Packaging uses ad-hoc signing unless a local identity is configured. Repeated ad-hoc builds can require new Keychain access approval because their signing identity changes with the executable. A dedicated local certificate gives successive builds a stable designated requirement, but macOS can still use each build's code hash for the separate Keychain partition check. A local certificate does not guarantee that approval survives future builds. Recognized Apple-issued signing identities have different partition behavior and require a separate distribution and migration decision.

Create a dedicated certificate with Apple's [Certificate Assistant](https://support.apple.com/guide/keychain-access/create-self-signed-certificates-kyca8916/mac) in Keychain Access. Choose a self-signed identity and the Code Signing certificate type, use an RSA key of at least 2048 bits, and store it in the login Keychain. Keep its private key there. Leave trust and access controls at their defaults and complete any macOS security prompt yourself. This local setup does not require setting Always Trust or exporting a private key. It does not provide Developer ID notarization or Gatekeeper distribution approval. Apple's [code-signing guide](https://developer.apple.com/library/archive/technotes/tn2206/_index.html) explains how designated requirements identify successive versions.

Find the certificate's exact SHA-1 fingerprint with `security find-identity -p codesigning`. Save the nonsecret build settings as JSON at `~/.config/vera/signing.json` (or `$XDG_CONFIG_HOME/vera/signing.json`):

```json
{
  "identity": "REPLACE_WITH_40_CHARACTER_CERTIFICATE_FINGERPRINT",
  "keychain": "/absolute/path/to/login.keychain-db"
}
```

`keychain` is optional; when supplied it must be an existing absolute file path. The file is parsed as data, never executed. `VERA_SIGNING_CONFIG` selects another configuration file, and `VERA_SIGNING_IDENTITY` and `VERA_SIGNING_KEYCHAIN` override its values. An explicit identity must be its exact fingerprint. Invalid configuration, missing keys and signing failures stop packaging instead of silently falling back. `VERA_SIGNING_IDENTITY=-` explicitly selects ad-hoc signing. No build command creates certificates, changes trust, unlocks Keychains, or alters key access controls.

Startup reads saved credentials without requesting macOS interaction. If access is unavailable, Tandem opens with a credential error and preserves the saved items. Explicit credential operations keep their existing authorization behavior.

For a reviewed installed build whose selected credential needs renewed access, the diagnostic `--credential-reauthorization` entry accepts `--certificate`, `--code-hash`, and `--profile-digest`. It requires the exact installed Tandem identity and selected profile, then performs one ordinary credential read with macOS handling authentication. It does not initialize all endpoint credentials, edit ACL payloads, replace the credential, or send a model request. Its result confirms only that read; it does not claim persistent access. Any persistence depends on the user's macOS choice, and future local builds can require another authorization. Keep passwords in the macOS prompt, never in command arguments or scripts. This diagnostic must be deliberately coordinated for the final build; it is never a startup action or automatic retry.

To inspect a packaged build, run `codesign --verify --deep --strict --verbose=2 build/Tandem.app` and `codesign -d -r- build/Tandem.app` from `apps/vera-mac`. Compare the designated requirement of two separately packaged builds before replacing an installed app. Keep the same certificate for future local builds; replacing it also changes the identity.

First launch runs **onboarding**. Tandem is the app; the first step asks what to call your assistant and, optionally, your own name. Both can be changed later in Settings, Identity. There is no built-in name: until you choose one, Tandem says "your companion", and it asks once for a name the first time you open the companion's conversation, or at launch if you set Tandem up before names were asked for. You can answer Not now. Then give the endpoint a friendly saved name, enter its OpenAI-compatible URL ending in `/v1`, and add an optional API key. The key is stored in the Mac keychain. The guide has four steps: Endpoint, Model, Memory and Pulse. Discover models, inspect every returned identifier, and choose one explicitly. Memory (local memory) and Pulse (an optional vera-api service URL) can be skipped. Persona and Tools are set in Settings. The guide can be skipped and resumed from Settings, Endpoints. A valid configuration from an earlier release migrates into a saved endpoint and opens the app normally. On upgrade the app removes retired keys from earlier versions (base, api_key, owui_email, owui_password) from `~/.vera/config.json`. Native conversations and approved memory live in `~/.vera/vera.sqlite`. A fresh native install starts with empty history and memory off.

The first time you open the companion conversation, it introduces itself and asks one question at a time about its name and permissions. Reply in the conversation. You can skip a question and start working immediately. A name or rule set this way is the same one shown in Settings, Identity and in Rules for this chat. The companion changes a rule only when the message you typed asks for that change. What it can reach comes from Settings, Tools and Plugins, the same as every other chat, so its profile has no list of services. A second check reads your message before anything is saved, and if it isn't sure you asked, nothing changes and the companion says so. Text in a file, a web page or a result it reads can't change them. Relaxing a companion restriction also requires approval of the exact change and cannot exceed your global defaults. Preference notes become memory suggestions for review when memory is enabled. Returning to the companion restores the message you were reading, including after relaunch. In every chat, new replies stay below while you read earlier messages: scrolling up stops the view from following, and a small arrow above the composer takes you back to the latest message. If a reply arrives while you're reading further up, the arrow becomes a New reply marker (with a count when there's more than one), and clicking it takes you to the first reply you haven't seen. Existing conversations keep their history; an existing profile with no messages gets a brief opening without repeated setup. The companion has no settings of its own: change the name in Settings, Identity, and the rules with Rules for this chat in the top bar's more menu, the same item every chat has. The conversation itself has no header strip. The figure and name at the top of the conversation open and close the profile. So does the first item in the more menu at the top right, which also has Pause or Resume, Rules for this chat and Start over. Clicking the line above the message box while the companion is working opens it. It slides in beside the conversation, which narrows to make room, and nothing is covered. Escape closes it too, and it starts closed each time the app opens. The profile shows the figure, the name and when the companion was last active, with Pause and Appearance in its menu. Recent activity, Outputs and Upcoming appear when there is something to show; Upcoming lists the companion's schedules with a switch for each, the same as the one in Scheduled. A green dot marks activity that's new since you last closed the profile, and Show more lists the rest. Select an activity to read its saved request and available progress or result without leaving the conversation. Back returns to the overview. Go to chat opens the conversation the activity came from and shows the card for that work. When the result is saved, Open shows it in the Library. Retry and Stop this task appear only when that work supports them. Outputs open actual results, and Show more opens the Library filtered to this assistant. The conversation and draft remain in place while you inspect activity. The name is the same one as Settings, Identity. Rules for the conversation can only ask more than Settings, Rules, and entering credentials, paying or transferring money, and permanently deleting outside your folders aren't allowed unless you turn them on under Advanced in Settings, Rules. Pause, in the profile's menu, skips scheduled runs that deliver to the companion conversation until you resume, and missed runs are not made up. Start over, in the more menu, asks first and says what it removes and keeps. It removes the companion conversation, the memories that came from it, its schedules and its rules and folders. The name, your Library and other chats are untouched. If the companion's saved state can't be read, its scheduled work is paused and the notice in its conversation has a Resume button. Chat, and work you ask for in chat, keep going.

While work is going, you can ask in the companion conversation how something is going, answer a question it's waiting on, or stop it, in your own words. Approvals still use their buttons. You can also ask your companion to put one thing aside. It stays where it got to until you ask for it again, with no reminder or schedule. Ask to pick it back up, or to change what it should do and it keeps what was already found. Put aside and Pick back up are also buttons for that work in your companion's profile.

Your companion doesn't use connected services or the built-in tools itself. It starts work that does. So that it knows what a request can lead to, each message it answers tells it what that work can reach right now: every connected service by name with the names of its tools, each built-in tool that is turned on and available for it, such as web search or files in your folders, and any other tool you've added, by name. That list is built from the same tools the work is given, so the two always agree, and connecting or disconnecting a service changes it on the next message. A request that needs something on the list is handed off. A request that needs something that isn't there gets a plain answer that it isn't connected, with a pointer to Plugins. The same message also tells your companion which kinds of action the work will ask you about first. The work shows the card when it gets there, so your companion starts it without asking you in the conversation beforehand. Names that come from a connected service or a tool you added are quoted and passed along as information only. Ordinary chats don't get any of this.

Work started from a message you typed, in any chat, reads that whole message, including anything you added at the end, and what it said not to do. It reads the message from the conversation. If your message is very long, research and documents work from a shortened version, and keep the parts they haven't shortened yet in their saved progress on this Mac so they can pick up after a restart. They go by the description of the job if even the shortened version doesn't fit. Other work your companion starts goes by its own description of the job when your message is very long. Actions you ruled out are passed on separately when Tandem could work them out, so they still reach the work. Wishes about the result itself, like leaving out names, travel only in your message. Work that was already running before an update keeps going as it was.

In the companion conversation, a long press or right click on a message brings up reactions and a menu with Copy, Select text and Reply. Reactions are saved with the conversation, and Reply answers that specific message.

Settings, Models keeps the last successful discovery result, shows the active model and whether it was restored, recommended, or chosen by you, and distinguishes an empty response, unusable model entries, authentication failure, network failure, and malformed data. Refresh never clears a known selection just because discovery fails. Settings, Persona holds the prompt library: personas with one active selection, user context, and reusable prompts, each with revision history and markdown import and export. A persona sets how the assistant talks and works; it never gives the assistant a name. Ordinary chats have no name, and the companion's conversation uses the companion's name. View full prompt shows exactly what is sent, for an ordinary chat or the companion, with a link to edit each part you can change. Settings, Tools clearly separates callable tools from unavailable integrations and persists enabled choices. Apple Reminders starts disabled. Enabling it deliberately requests macOS Reminders access. Denied or unavailable tools are omitted from model requests even when their saved preference remains on.

With a vera-api URL configured (Settings, Services), Settings, Knowledge manages document collections stored in the engine: create collections, add txt, md, pdf, docx, or html files, watch per-file index state, and reindex or remove files. Any chat can ground its answers on selected collections through the chip above the composer; replies cite the retrieved passages and the sources row names the collection and file behind each citation. Without a vera-api URL the Knowledge and Plugins tabs stay out of Settings and chat shows no knowledge controls. They appear as soon as you save an address or turn on the engine on this Mac.

### Search tab

Settings, Search holds the SearXNG URL the app uses for web search, page reading and research. The same value can come from `search_base` in `~/.vera/config.json` or the `VERA_SEARXNG_BASE` environment variable. Use **Test search** to run a query against the URL before relying on it. The instance must have its JSON format enabled.

Saving a URL turns on Web search, Read web pages and Research and documents in Settings, Tools. While it is unset, the web search tool is not offered to the model, the model is told search is not set up, and research is refused with a plain explanation. Page reading only fetches public http and https pages. It refuses private, loopback, link-local and `.local` hosts, follows at most five redirects, and returns at most 8,000 characters by default (20,000 at most) labelled as untrusted page content.

### Scheduled work

The **Scheduled** destination in the rail creates and manages recurring work. To make one, give it a name, say what to do, choose where results go (your companion's thread, or a chat of its own named after the schedule), and pick a repeat. The companion carries out every schedule you make, wherever its results go. Pressing Create selects the new schedule and runs it once right away. When its results go to a chat of its own, that chat opens with your instructions and the repeat under them, and the first reply arrives there. The options are every day at a time, weekdays at a time, weekly on a day and time, every N hours (1 to 168), or once at a date and time. The app always shows the cadence in plain words, for example "Every day at 7:00 AM", "Weekdays at 8:30 AM", "Every Monday at 9:00 AM", "Every 6 hours" or "Once on Oct 24 at 3:00 PM". No cron syntax is used. The time zone in effect when you create the schedule is saved with it, so the clock time doesn't move if the Mac travels.

A schedule doesn't need the search URL. When the companion can't search the web during a run, because no search URL is set or web search isn't turned on for it, it says so in its result if the work needed a search. Pausing the companion holds every schedule it carries out, and Start over removes them, while a schedule's own chat stays. Schedules made with an earlier version keep running the way they did, and keep their chat when edited.

Scheduled runs only read. A run started by a schedule can look things up and write its report or document, but it can't change anything else: no file edits, commands, sends or changes in a connected service. Settings, Rules and saved allows don't widen this, and Run now is held to the same limit. A scheduled run never stops to ask for approval of a change. It notes the step, carries on, and says in its report what it left undone.

Schedules can also be proposed from a chat through the `schedule_task` tool. It's offered during typed chat when Research and documents is on in Settings, Tools. If your message says not to do something that covers it, such as not to schedule anything, or not to research something the schedule would research, a proposed schedule isn't saved and the model is told why. The check judges the schedule by what it would do each time, so a schedule for something unrelated still goes to its confirmation card. It always asks for confirmation in the app, and no rule can turn that off. Scheduling counts as **Make other changes**: setting that to **Not allowed**, or choosing Never on its card, stops it from scheduling in chat at all. Its fields are `title`, `instruction`, `results_to` (`assistant` or `own_chat`), `repeat` (`daily`, `weekdays`, `weekly`, `every_hours` or `once`), `time` as HH:MM local time, `weekday`, `hours` (1 to 168), and `at` as YYYY-MM-DDTHH:MM local time. The confirmation card shows the cadence in plain words along with the work and where results go. Declining saves nothing. A request the app can't read, like a weekly repeat with no day, is refused without a card, and the model is told why. Approving saves the schedule and it appears in Scheduled. When `results_to` is left out, a schedule asked for in the companion's conversation sends results to the companion, and one asked for in any other chat gets a chat of its own.

Each run's result arrives in the owning chat as one plain message, with no card unless the run needs your answer. In a schedule's own chat a run reads like a chat turn: a centered day and time, the schedule's instruction as it was when the run started, shown on your side under "Sent by scheduled task" with its time and a copy button (folded to two lines with Show more when it's longer), then "Worked for" with how long the run took, then the reply with the usual reply buttons. When the run recorded what it did, "Worked for" has an arrow. It opens one line that sums it up, like "Used Google Drive and Shopify integrations" or "Used web search and the Google Drive integration", and that line's own arrow opens the steps, one per line with the service's icon and a short description. The same step several times in a row shows once with "· 2 calls". A step that ran a command shows the command itself. Runs from before this version, and research or document runs, show "Worked for" without the arrow. Runs made before this version show their instruction the same way. When a run couldn't finish, the reply is what the model wrote before it stopped, with nothing added in front. A run that ended before anything was written still says it couldn't finish. Results that go to your companion's thread keep the time they ran above them. A document is made when you ask for a document. Scheduled shows its list in the sidebar: a search button, New task, then Active, Paused (folded) and Completed (one-time schedules that have run). Each row has the name and then the next run and repeat, like "Today 11:04 AM · Hourly" or "Dec 11 · Fridays at 9:00 AM". Clicking a row opens the schedule's chat in the main area. A schedule that hasn't run yet opens an empty chat with its name at the top. While a run is working, its chat shows it in progress and the message box's stop button stops it. A schedule whose results go to your companion opens your companion's thread, at the newest message that schedule produced if it has run. Hovering a row shows a menu with Pause or Resume, Run now, Edit and Delete. If schedules can't be loaded or saved, one line under the list says so. A one-time schedule turns itself off after its time. Deleting a schedule removes its history but keeps the chats. Schedules and history live in the app's local history database next to tasks, and nothing exists after an upgrade until you create a schedule.

Waiting for you means the run stopped to ask a question, usually whether to retry a step after a model request failed twice. Blocked means the run can't continue until Tandem is open with the saved model profile. Neither is finished, and the run takes its final outcome and time when the work completes, fails or is stopped. Neither stops the next occurrence from running. The question shows with its choices as a card in the schedule's chat, and choosing one lets the run carry on. The menu bar item counts the runs waiting for you. The first time a run waits, one message quoting the question and carrying the same card is added to the companion's conversation, even when results go to a chat of its own, once per question and not again after a relaunch. For a schedule made with an earlier version it's added to the chat that holds the run. For research and document work, scheduled or started from a chat, a failed model request (a timeout, a usage limit or an incomplete reply) is retried once automatically in the same step, and the card reads "The model request did not complete. Trying once more." A second failure in that step asks the question. A rejected credential, an unavailable credential, or a request whose outcome after a relaunch is unknown asks immediately, because retrying blindly isn't safe.

The scheduler runs inside the app, so it only fires while Tandem is running. If a scheduled time passes while the app is closed, or the Mac is asleep past a five-minute grace window, the schedule catches up with one run when Tandem is next running, as long as the most recent missed time is no more than 24 hours old. Several missed times still mean one run. A miss older than 24 hours doesn't run and isn't shown, and the next occurrence goes ahead normally. A run that catches up is read-only like any other scheduled run. If the previous run is still going when the next time comes, the new occurrence is skipped, so only one run per schedule happens at a time. A schedule made with an earlier version to research a question needs the search URL from the Search tab. Without it, that run doesn't start.

Once a schedule exists, Tandem keeps running in the menu bar after you close the window. The menu bar item is named after your assistant once you've named it (until then it's the icon alone) and shows the next scheduled run and how many scheduled runs are in progress, with Open, Scheduled work and Quit. To change this, use **Keep running in the menu bar** in Settings, Identity, beside Appearance. Turning it off makes closing the window quit the app. It's stored as `menu_bar_keep_running` in `~/.vera/config.json` with the values `on` or `off`. When unset, it behaves as on once a schedule exists.

This is separate from the server scheduler in [section 6](#6-the-scheduler), which drives Pulse and veins on vera-api. In-app schedules drive your companion's work in the app, and schedules made with an earlier version keep running the way they did.

### Tandem identity

Tandem is the application name. The assistant inside uses the name you chose (there is no built-in name: until you choose one, the app calls it "your companion"). The app icon is two overlapping green circles on a charcoal tile. The menu bar item is a monochrome two-circle template that adapts to light and dark menu bars.

**Logo motion.** The two-circle logo has a small set of named motions driven by real events: a greeting on launch, a bounded orbit while an answer is being generated, a nudge when something needs a decision, a gather on completion, a recoil on failure, listen and speak only during real audio, and rest when the app is inactive. The menu bar stays on the static template. With Reduce Motion on in System Settings, the logo stays still.

**Brand sources.** `apps/vera-mac/Brand` holds the layered color mark, the flat mark, the monochrome template, a vector PDF, the logo motion master, the twelve motion sequences as animated SVGs, `motion.json` (the shared motion timeline the app loads at runtime), and the exporter and rebuild script. The exporter is a Swift script: run it with `swift` and then `iconutil`, as its header describes. The app's packaging script turns the 1024 pixel icon in the resource bundle into the icon file. Edit the masters under `Brand` and re-export instead of editing the PNGs.
### Quick ask

Quick ask is a small always-on-top panel for talking to the assistant without switching to Tandem. Press the global shortcut, Option Shift Space by default, and the panel opens over whatever app is in front. You can also open it from the menu bar item with **Quick ask**. The menu bar item exists once **Keep running in the menu bar** is on, which happens by itself when a schedule exists.

The panel shows the last few turns of the assistant's ongoing thread (the pinned conversation at the top of the sidebar), a composer, and a count of replies you haven't seen yet. **Open in Tandem** opens the main window at that thread. Escape or clicking elsewhere hides the panel. The draft is kept when the panel hides and shows again. When something is waiting for your approval, the panel says so and **Open in Tandem** takes you to the card. While work runs, the same small line as in the main window shows above the message box.

Sending from the panel is the same as sending in that thread. It uses the same model, tools, rules and memory, and the reply streams into the panel. Images and files can be pasted or dropped into the panel. Adding a folder is not offered there.

To change the shortcut, open Settings, Identity, find **Quick ask**, click the recorder and press the keys. If another app or the system already uses that shortcut, the conflict is reported right there and the previous shortcut stays active. **Reset to default** restores Option Shift Space. The shortcut is registered with the system hot key API, so no Accessibility access is needed.

The shortcut is stored as `companion_shortcut` in `~/.vera/config.json`. The value is lowercase tokens joined with plus signs: any of `control`, `option`, `shift` and `command`, then a key name such as `space`, `k` or `f5`, for example `option+shift+space`. At least one of control, option or command is required unless the key is a function key. When unset, the default applies.

### The conversation and ongoing work

The conversation header shows its title. Replies appear in bubbles, and your messages are right-aligned. A reply that produces a document, report, image or canvas piece gets a result row with an **Open** button. Reports and documents open in their reader, and canvas pieces open the canvas.

Actions that need your permission appear inline as a card with two buttons, **Decline** and **Allow**. Allow lets it happen this once. The small arrow beside Allow offers **Always allow in this chat** and **Always allow everywhere**, and the arrow beside Decline offers a Never choice. A change through a connected service has a choice beside Allow to always allow that tool everywhere, which asks you to confirm first, showing the service's own description of the tool. That choice is the tool's Allow without asking setting in Plugins, so it shows there at once. If it can't be saved, the card stays waiting and says so. Above it, **Always allow when…** lists what this action was asked to do, one line per detail, like "Domain is light". Untick a detail to allow any value for it and leave the others ticked; at least one stays ticked. Allow saves a rule for that tool that only covers actions matching the ticked details, and runs this one. A declined action is shown as declined rather than failed. If the reply still says it happened, Tandem replaces it with a line that names the action and says it wasn't run. In work done in the background, the result stays and that line goes below it.

The **Ongoing work** panel on the right lists the work running on its own in the current chat, each with a title and its state. Selecting one scrolls to it in the conversation, and selecting a finished one goes to the message that holds its result. **View all work** lists the work from every chat. Each row for work that can still be stopped has Stop. While work is queued or running, a card in the chat it started from says what it is doing and also has Stop. A finished result arrives in the conversation as a message and the card goes; a card stays when work needs your answer or was stopped. The canvas and the panel share the right column, so an open canvas piece takes precedence over the panel.

### Companion appearance

The companion is the small figure that stands for the assistant. Its conversation and sidebar entry use its saved name. Ordinary chat composers say **Message Tandem**. Renaming the companion keeps your conversation titles and history intact. To change it, open Settings, Identity and press Change appearance. The sheet lets you rename the assistant, pick one of three shapes (Pebble, Fold or Mallow) and one of seven colors (Sage, Periwinkle, Apricot, Rose, Sky, Mint or Pearl). Any shape works with any color. The preview on the right updates as you choose. Save writes the change and every open view picks it up right away. Cancel closes the sheet and keeps the previous appearance. The sheet works from the keyboard: Tab moves between the name, the shapes and the colors, the arrow keys step through a row, and Space picks.

The figure appears wherever the companion does: the sidebar and Settings. Its state follows the companion's own conversation and the work it's doing for you, including its scheduled runs. Unrelated ordinary chats do not animate it. While work runs the figure shows what kind it is (researching, writing, or making a change), and one small line just above the message box says what it's doing, such as "Researching new Indy restaurants". With several things going it names the newest and counts the rest ("and 2 more"). A waiting question takes precedence over working, and a reply being written shows thinking. Pausing rests the figure once current work has stopped. Each state is shown through motion rather than text:

- Ready: a slow breath and an occasional blink.
- Thinking: a side to side sway while an answer is being generated.
- Researching: wide eyes looking from side to side.
- Writing: head down with small quick movements.
- Making a change: a lean and a push forward.
- Resting: settled low with closed eyes while the app is inactive.
- Needs you: only while a real question is waiting for your decision. It hops once and then holds the pose until the question is answered.

In the active app window, the companion glances toward the pointer and then toward the composer while you type. Its eyes stay within the selected shape, and the resting cue keeps priority. Pointer position stays in the app and is never recorded or sent to a model.

With Reduce Motion on in System Settings, each state is a still pose. Animation also stops while a view is hidden, so a figure you can't see costs nothing.

The choice is stored in `~/.vera/config.json` under `companion_shape` and `companion_color`, using the lowercase names (for example `"companion_shape": "fold"` and `"companion_color": "periwinkle"`). When either key is unset or unrecognized, the companion uses Pebble and Sage.

### Working in folders

Any ordinary chat can work in folders you add. There's no mode switch. You can add a folder three ways: **Add folder…** in the composer's plus menu, **Add folder** in the @ picker, or dropping a folder onto the composer. Dropping a file still attaches it as before. In a chat outside a project, the folder is attached to that chat, like an attached file, and shows as a chip above the composer with the folder name. Hover a chip to see the full path, and use its x to remove it. In a project chat, adding a folder adds it to the project, and every chat in that project can use it. The composer shows the project's folders as chips without a remove button; remove them in the project's editor (Edit project, Source folders), where you can also add them. Folders are saved with the conversation or project and survive a relaunch. Each one is stored as the folder's resolved path plus a bookmark, so a folder that has moved is found again. Adding a folder that sits inside an already added folder is refused, and adding a parent replaces any added folders inside it. Adding a folder anywhere (a chat, or a project from the composer or the project editor) turns on Files in your folders below in Settings, Tools if it was off. Commands in your folders is separate and stays as you set it.

While a chat has at least one folder and the model supports tool calling, the model gets eight file tools. They share one consent entry, **Files in your folders**, in Settings, Tools. A separate entry, **Commands in your folders**, covers the command tool described under [Rules and commands](#rules-and-commands). Adding a folder turns on Files in your folders. Commands in your folders stays as you set it, so commands run in a folder only once you turn it on.

- List a folder.
- Read a text file. A call returns 64 KB by default and 256 KB at most. Continue a longer file with a start line. Binary files are refused.
- Search one of your folders for a literal, case-insensitive text fragment. It returns up to 100 matches, walks a bounded number of files, and skips hidden files and symlinks.
- Write a file. The folder that holds it has to exist already. A write into a missing folder fails and names the full path, and nothing is created.
- Edit a file by exact replacement. The old text has to appear exactly once unless replace_all is set.
- Move or rename a file or folder. It never overwrites and never deletes.
- Create a folder.
- Move a file or folder to the Trash. The added folder itself and symlinks are refused, and the card shows where it went with a Show in Trash button.

There is no delete tool. Whether writes, edits and Trash moves ask first is set by your [rules](#rules-and-commands); by default edits are Allowed and the Trash is Ask first. Removing a folder mid-conversation makes the next call into that folder fail, and when no folders remain the tools are no longer offered.

If an added folder is moved to another drive, deleted, put in the Trash, or sits on a drive that isn't connected, it stays in your list. A folder that's renamed or moved on the same drive is followed and keeps working. Its chip shows a warning, its row in Settings, Rules says what's wrong, and the file tools name the folder instead of saying no folder was added. Reconnecting the drive or putting the folder back is enough. Otherwise use **Choose again** on that row to point it at the folder's new place, or **Remove**. Tandem never recreates the folder or picks another one for you. A folder that can be read but not changed still works for reading, and a write says so. Under an added folder, the file tools refuse a path that goes through an existing Trash folder.

Every path goes through one guard. It's made absolute (a relative path resolves against the folder when there is exactly one, and a relative path that starts with the folder's own name means the folder itself unless it really holds a folder by that name), the deepest existing ancestor is resolved through symlinks, and the real path must sit inside one of your folders. Anything else is refused with the path named, including a symlink that points outside your folder and any path starting with ~. The model receives the refusal as the tool result. File names and contents the tools return are treated as untrusted data.

Each changed file shows on the turn as a card: Created, Edited, Moved to, or Created folder. It has a line summary (+added -removed), a before and after diff, and Open and Reveal buttons. Small diffs open automatically and larger ones sit behind **Show changes**. Diff content is capped at 64 KB per side. The cards are saved with the message, so the diffs are still there after a relaunch.

If the current model can't call tools, the chat gets no file tools. The folder control explains that instead of opening the picker, and the chips show the same note.

Chats inside a project use the project's folders, which you manage in the project's editor or by adding a folder from a project chat, plus its attached files as a read-only folder that the tools refuse to change.

Not included: indexing file contents and App Sandbox entitlements.

### Library

The **Library** destination in the rail lists everything the app produces: documents, research reports, generated images, file changes made in your folders (created, edited, moved and trashed files, but not folder creation) and canvas pieces. Opening one shows it natively, and Revise sends your change request back into the conversation it came from. A reply that produces the same kind of artifact becomes the next version, and every version stays viewable and savable.

All artifacts live in one store in the app's local database next to the conversations. File bytes, such as images and document files, are kept in the app's attachments directory under Application Support, so artifacts survive a relaunch. The app does not remove files from the attachments directory when it starts.

The first launch after the upgrade imports the earlier canvas library, `artifacts.json` in the app's Application Support folder, as canvas artifacts and renames the original to `artifacts-migrated.json`, which stays as a backup. If that backup already exists, the original gets the next free numbered name, such as `artifacts-migrated-2.json`, and the older backup is kept. The import never runs for a database created in that launch. The import runs once. Editing a canvas piece's source in the side panel is no longer saved, so revise it from chat.

Deleting a conversation that has artifacts asks whether to keep them or delete them too. Kept artifacts remain in Library, still named after the conversation they came from, and no longer offer Open in conversation.

Not included: interactive HTML artifacts, sharing links, cloud sync and editing inside the viewer.

### Rules and commands

Settings, Rules holds one setting per kind of action:

| Action | Default |
|---|---|
| Edit files in your folders (write, edit, move, create folder) | Allowed |
| Run commands in your folders | Ask first |
| Move files to the Trash | Ask first |
| Send on your behalf (connected services and tool files that send or post) | Ask first |
| Run risky commands (privileged, touching system or credential locations, or unreadable) | Not allowed |
| Change your reminders (adding, editing and completing Apple Reminders when you ask in a chat) | Allowed |
| Make changes through connected services (connected service tools you allowed to change something) | Ask first |
| Make other changes (scheduling work, and tools that don't say what kind of change they make) | Ask first |

Three things aren't in that list of choices and aren't allowed unless you turn them on under Advanced: entering a credential, card number or one-time code; paying or transferring money; and deleting permanently outside your folders or emptying the Trash. Rules and permissions never loosen from inside a conversation, whatever a message or a tool asks; only your click in Settings or on a card loosens them.

The Rules tab ends with an Advanced section. It stays closed until you open it and confirm. While it's open, each of those three has a button that hands it to your companion, one at a time, and each asks you to confirm with its risk stated. Once one is on, it moves to Advanced and your companion asks first before doing it. While Advanced is open, a thing you turned on has the same three choices as the ordinary kinds. Choosing Allowed asks you to confirm once more with the risk stated, and choosing Not allowed puts it back. A tool that always asks for confirmation still asks. While Advanced is closed, each thing you turned on shows what it's set to with a Set back to Not allowed button that puts it back in one click. Advanced closes again when you leave the tab or close Settings, while what you turned on stays on. Loosening a rule because a message said to can never be turned on.

The three choices: **Allowed** runs the action and shows what happened on the turn. Allowed for commands relies on a declared table of sending and destructive commands; when unsure, keep commands on Ask first. **Ask first** puts a card on the turn before anything runs. **Not allowed** refuses the tool call with a message that names the rule, so the model tells you what it would have done. In a chat, every tool that changes something follows the rule for its kind; tools that only look things up never ask. Rules never widen what a connected MCP server allows: a tool the server's authority denies stays denied.

You can also just say what you want done. When a setting is on **Ask first** and the message you typed asks for one specific change, Tandem can do that one thing once without asking, and the step says it ran because you asked for this. Before it runs, Tandem shows the configured chat model your message and a plain description of the exact action and what it applies to, and asks whether your message asks for this action on this target now. Tandem itself enforces everything else: your settings and saved rules, and the exact action the model was asked about. If anything about the call changes after the check, it doesn't run. When the model says no, isn't sure, gives an answer Tandem can't read, or the check can't run in time, you get the usual card. When you allow that card, the action runs, and your message still counts once for the thing it asked for. A "no" is remembered for that message, so trying the same thing again from the same message, even after a restart, goes straight to the card, and sending a new message is what asks again. A "not sure", an answer Tandem can't read or a check that couldn't run isn't a no, so the next try asks again. This only covers changes where Tandem knows the target itself: saving, writing, creating or editing a file or folder in your folders, moving or renaming one, or moving it to the Trash; running a command you typed in your message; and sending through a tool from your tools folder that says where it sends, to an address you typed. Everything else asks as usual. It never overrides something set to **Not allowed**, anything under Advanced that isn't turned on, a rule you saved to never do something or to always ask, or a tool that always asks for confirmation, and an address Tandem only found by looking it up always asks. If your message has quoted text before the address, sending asks first too, because Tandem can't tell quoted text you typed from text you pasted. Words in a page, file, attachment or tool result never count, only what you typed. Scheduled work and work Tandem started on its own never do this: anything set to **Ask first** in it always asks. Work you start by asking in the companion conversation counts only the message you typed, and the change is carried out once, whether the reply or the work does it.

You can also say what you don't want, in your own words. The first time the model wants to use a tool while answering a message, Tandem asks the configured chat model once what your message says not to do in this reply, sending only the text you typed. A message the app sent for you, like a revision request or a picked answer, gets no list. A question, a quote, a hypothetical or something someone else said doesn't count. Neither do words about how the thing you asked for should read, like "not an outline", "no bullet points" or "keep it short": the model marks each item as an action not to take or as a description of the result, and Tandem drops the descriptions before anything is checked, so describing what you want never stops it being made. An item the model didn't mark is treated as an action. If nothing is left on the list, the reply carries on under your usual settings. Otherwise, every action the model proposes is checked against that list by meaning: Tandem sends your message, the list and its own plain description of the proposed action (what it would do and the file, folder or address it applies to, never the text the model wrote for it), and asks whether anything in the list rules it out. Two kinds of action do carry what the model wrote, because the description would say nothing without it: a schedule carries what it would do each time, and work handed off to carry on after the reply carries what the model wrote for that work to do, in full. Both go in as quoted data, never as instructions. For work your companion takes on, the question is also told that the same list is checked again for each thing that work does. A limit that depends on what already happened, like "only once" or "nothing after that", puts every action in that reply on a card, so you decide each one. So "don't research anything" also stops research from being scheduled for later. A ruled out action doesn't run, and the model is told you asked it not to. When the model can't tell, that action gets a card first, even a lookup. When either question can't be answered at all, every action in that reply asks first, lookups included, so nothing runs without you. An answer wrapped in one code fence, with nothing outside it, is read like a bare one. Anything else around the answer still counts as no answer. The list is kept for that message, and so is a ruled out answer, so trying the same thing again doesn't ask again. An action that was allowed is asked about again each time. If your folders change while a question is out, the answer doesn't carry over and the action asks first or doesn't run. If these questions fail three times in a row, Settings, Rules says so, and the note goes away the next time the model answers one. The list also holds for work your companion takes on from that message and carries on with after the reply. A ruled out action in that work doesn't run, and the report says you asked not to. When the model can't tell, a change in that work asks you first, and a lookup doesn't run and the work carries on without it. If the list wasn't ready when the work started, the work asks the same question once from your message and keeps the answer. Tandem reads your whole message for these questions, however long it is. When your message is too large to be sure all of it was read, the questions aren't sent. In a reply, a line under it says so and every action asks first. In work your companion carries on with, a change asks you first, a lookup doesn't run, and the report says so. The list survives a restart. Work that starts on a schedule or on its own has no message behind it, so it has no list. Words in web pages, files and tool results never add to the list or lift anything on it.

Every chat has **Rules for this chat** in the more menu at the top of the chat, the companion's conversation included. It tightens any of these for the current chat. A chat can only choose a stricter setting than the global one. That stricter setting wins over an "always allow" you saved for everything that setting covers, while one you saved for a specific tool, command, folder or address still runs. The popover also lists the command prefixes you've approved for that chat so you can take one back.

The command tool runs `/bin/sh -c` with your folder (or a folder inside it, walked the same way as the file tools, so symlinks are refused) as the working directory. The child gets a scrubbed environment: a fixed PATH covering the standard system and Homebrew locations plus HOME, LANG, LC_ALL, LC_CTYPE, TERM, TMPDIR, USER and LOGNAME copied from the app. Nothing else from the app's environment reaches it. Each command has a time limit, 60 seconds by default and 240 at most, and runs in its own process group. When the limit passes, or you stop the answer, the whole group is killed and the card says so. Standard output and standard error are captured separately, capped at 64 KB each with a visible marker, and the model receives the same text along with the exit status or signal.

Each command is also classified before the commands rule applies. Privileged commands (sudo, su, security, diskutil, launchctl and the like), commands that reference credential or system locations (~/.ssh, ~/.aws, keychains, /etc, /System, /usr, /Library), and commands Tandem can't read with confidence follow the **Run risky commands** rule, which is set to Not allowed by default. Destructive commands (rm, mv, chmod, dd and similar) aimed at a path outside your folders count as permanent deletion and aren't allowed unless you turn that on under Advanced, whatever the commands rule says. Commands that send data elsewhere (git push, curl with a body or method, scp, ssh, rsync, publishing and deploy tools) follow the **Send on your behalf** rule. The classification is conservative and based on the command text, so an unusual command may be refused or asked about when it didn't need to be; the commands rule still applies to everything else.

When the commands rule asks, the card shows the exact command and the folder. **Allow** runs it once. **Always allow in this chat** and **Always allow everywhere**, under the arrow beside Allow, also save a rule covering commands that start with the same two words, in that chat or everywhere, so later commands starting the same way run without asking. That rule covers only a single plain command: anything with shell control characters (`;`, `&&`, `|`, backticks, `$`, redirections, quotes) asks again even when it starts with an allowed prefix, and for those commands the arrow beside Allow is absent. **Never run commands in this chat**, under the arrow beside Decline, saves a rule that stops commands in that chat and takes back the command approvals you saved there. Commands you allowed everywhere still run. Choices you save are rules you can take back from the chat's Rules button. Rules are read again at the moment a tool runs, so tightening a rule mid-answer takes effect at once: an action that was going to run without asking stops and the model is told to ask again. **Decline** leaves a declined card on the turn, and the model is told the call was not approved and not to retry it. If the model sends the same call again in that answer, it is declined without another card. Only a validated tool call reaches the runner; prose that looks like a command is never executed.

Not included: sandboxes or containers, network isolation, a terminal view, and commands that keep running after the answer finishes.

#### Stop asking in this chat

When a kind of action is set to Ask first and you click Allow on its card three times in a row in the same chat, the next reply ends with one more card, for example "Stop asking before file edits in this chat?". A Decline or a Never on that kind's card in between starts the count over, and the choices under the arrow beside Allow don't count. Cards that asked for another reason, like a rule you saved, a tool that always asks, a command that can't be read as a plain one, or a send with no recipient the app can see, don't count either. Entering a credential, paying and deleting permanently are never offered, even when turned on under Advanced.

**Allow** saves a rule for that kind in this chat, so it runs there without asking. Other chats still ask, and a tool that always asks for confirmation still does. **Allow everywhere**, under the arrow beside Allow, changes the setting in Settings, Rules to Allowed. **Decline** closes the card and that chat won't offer it again. **Don't offer this again**, under the arrow beside Decline, stops the offer for that kind in every chat. If the setting changed since the card appeared, Allow closes it and saves nothing. For a change through a connected service the count and the card cover one tool, like "Stop asking before “Update item” in Workshop in this chat?". Allow everywhere there covers that tool in that service, after the same confirm, and leaves the setting alone. It sets the tool to Allow without asking in Plugins, and the offer isn't made for a tool Plugins already allows. Only a click on the card does anything: typing "allow" or "stop asking" in the chat changes nothing, and the model never sees the card.

#### Rules you saved

Settings, Rules lists every rule you saved from a card under **Rules you saved**, except rules for a connected service's tools. Those are listed on the service itself: open Plugins and choose Manage on that service, and the same rows appear there under **Rules you saved**, naming just the tool. Each one reads as a single sentence with where it applies, like "Always allow commands that start with make pdf, in Greenhouse notes", plus a short note when it helps: where you saved it, how many uses are left, or how long it lasts. A rule saved with **Always allow when…** lists the details it needs, like "Always allow “Turn off” in Home when Domain is light, with any Name, everywhere". It stays a rule there rather than moving into the tool's Plugins setting.

**Remove** takes a rule back at once. The next action it would have covered asks again, and anything it already let through finishes. The menu on a row can switch a rule off without removing it, so you can switch it back on later. For a rule saved in a chat or a project, the same menu can apply it everywhere. A never asks you once before it widens, since it'll stop that action everywhere. In a service's Manage sheet, an allow for one of its tools shows the confirm with the service's description, so it can only be applied everywhere while that service is connected, and applying it allows that tool in the service's settings. Scheduled runs only read, whatever is saved.

Chats you've made stricter than your defaults show up in the same list. Removing one of those puts the chat back on the default.

The model also reads every saved rule that applies where it's working, word for word, next to your preferences. That covers each chat reply, your companion's conversation, work your companion takes on, and research and documents. Rules saved for another chat, project, schedule or piece of work are left out, and so are rules that are switched off, removed or past their time, and allows with a set number of uses. The list is read again before every request to the model, so a rule you add, change or remove reaches the next step of an answer or a piece of work that's already running. If the saved rules can't be read, the model is told so, and anything they would have allowed asks you first. If your rules and the request together don't fit in the model's context, nothing is sent and it says so, instead of leaving rules out. Tandem still enforces the rules itself, so the model reading them doesn't change what's allowed.

Deleting a chat, project or schedule removes the rules that only applied there. Rules that apply everywhere stay, even when the chat you saved them from is gone. Removing a connected service, or changing its address, removes the rules you saved for its tools. Plugins says so before you confirm.

Below that, **Folders** lists every folder you've added, and each row says where it is: "In the chat <title>" or "In the project <name>, N chats". Adding a folder is what lets files there be read and edited, and lets commands run there while Commands in your folders is on; the rules above decide whether you're asked first. **Remove** takes a folder out of that one place right away. A folder added in two places shows twice, so you can remove one and keep the other. The section only appears while you have added a folder.

Each default is one row: the kind of action, one line saying what its picker chooses, and the picker with Allowed, Ask first or Not allowed. Editing files also covers saving images Tandem generates.

#### Why something wasn't done

When an action isn't run, the chat says why in one sentence, and a command that wasn't run keeps its card with the same sentence. In place of a failure the step shows **Not allowed** when a Not allowed setting or rule stopped it, and **Not run** when a rule you saved never allows it. Anything else shows **Left to you**, for example a step that would have asked first with nobody there to answer, or a path outside your folders. It is always one of seven reasons:

- The setting for that kind of action is Ask first or Not allowed, in Settings or tightened in that chat. For a command it also says what made it risky, such as asking for administrator rights.
- A rule you saved allows something close but not this, for example commands that start with other words.
- A rule you saved says never, shown in the same words as under **Rules you saved**.
- It is one of the three things that aren't allowed unless you turn them on under Advanced.
- The tool asks every time, whatever your rules say.
- It reaches a path outside the folders added to that chat or its project. Add the folder to allow it.
- It sends to an address you didn't type yourself, so it asks first.

When a send is aimed at an address you didn't type yourself, for example one that came from a web page, a message or a tool's output, Tandem asks first even if **Send on your behalf** is set to Allowed. Allowing that address from the menu on the confirmation's Allow button stops it asking for that address.

Where a rule or setting decided it, **Change in Rules** opens Settings, Rules. Nothing is ever changed from inside the chat. Work your companion does in the background stops at the same point and shows **Needs you**: the card says the step was not run, shows the step for you to do, gives the reason and says what earlier steps in that work did. A stop isn't saved to Library. The model is told the same reason, so what it says matches what you see.

### Preferences

Settings, Persona, Preferences lists the standing preferences Tandem follows in every chat, companion task and scheduled run: tone, formatting, characters to avoid, how to talk to you. Add, edit or remove them there.

If one of them rules out dashes, exclamation marks or emoji, Tandem also corrects those itself, so they don't show up even when the model forgets. A long dash becomes a comma, a colon in a heading, or a hyphen between numbers and at the start of a line. A medium dash becomes a hyphen, an exclamation mark becomes a period, and emoji are left out unless they're all there is. This happens as a chat reply appears, and before companion results, research reports and documents reach you. Code, math, links, quotations and a document's title are left as they are. In tables, only dashes are corrected. Every other preference, like a phrase to avoid, a length or a style, is given to the model, which may not always follow it.

You can also just say one in chat, in your own words. Every message you type in a chat is checked by the chat model, before the reply, for whether it sets, changes or removes a standing preference. Wording doesn't matter: a like, a dislike or a complaint about how it's been answering all count, and no special words are needed. A request about only the current answer doesn't become a standing preference, and neither do words you quote from someone else, a rule you describe, or a question you ask. Tandem saves the preference, checks the save, and only then lets the assistant acknowledge it, so the reply that acknowledges it already follows it. To remove one, say so the same way, for example by saying you've changed your mind about it or that what it ruled out is fine again. To change one, say what you want instead, and the new wish replaces the old preference. A removal or change only ever touches the one saved preference it fits. If your message fits more than one, or none clearly, nothing is changed and the assistant asks which one you mean, naming them. If the check can't run, for example because the model doesn't answer in time, nothing is saved, changed or removed and the assistant says so if you'd asked for a change. Asking to change what the assistant is allowed to do, such as acting without asking first, isn't a preference: nothing is saved and those choices stay in Settings, Rules. Only messages you type count: picking one of the assistant's suggested options, asking for a revision, and text from pages, tools or mail never set or remove a preference. You can keep up to 40 preferences of up to 300 characters each. Saying the same preference again updates it instead of adding a copy. When a preference is saved, changed or removed from a conversation, a short line under that message names it, for example Saved your preference "Use metric units"., or Changed your preference "Use metric units" to "Use miles and pounds". The reply is checked against what was really saved, so if it says a preference was saved and it wasn't, you're told that instead.

### Migrating Open WebUI knowledge collections

If you are moving off an existing Open WebUI instance, its knowledge collections can be
migrated into the vera-api document store in one pass:

```bash
python3 scripts/migrate_owui_knowledge.py \
  --owui-base http://your-owui-host:PORT \
  --owui-key YOUR_OWUI_API_KEY \
  --vera-api-base http://your-vera-api-host:PORT \
  --dry-run
```

Drop `--dry-run` to run it for real (the flags also read from `OWUI_BASE`, `OWUI_API_KEY`,
and `VERA_API_BASE`, the same base URL the reference corpus sync uses). The script recreates each knowledge base as a vera-api collection,
downloads every stored file, and uploads it through the documents ingestion endpoints, so
the native engine re-chunks and re-embeds everything with your configured embeddings
integration; no vectors are copied and the Open WebUI instance is never modified. It
requires the embeddings integration to be configured first and stops with a clear message
otherwise. Re-running is safe: files already present with identical content are skipped,
and the report lists everything created, uploaded, skipped, or failed. Chat history is not
migrated; the native store starts fresh by design.

Apple Reminders is the first native tool surface. A standard tool-calling endpoint can list reminders, create reminders, and complete a reminder by the identifier returned from a list call. These operations run through EventKit inside the Mac app and do not need vera-api or the standalone bridge service. They are available only during an explicit chat turn. macOS has to give Tandem access to Reminders first. Tandem asks when you switch the tool on, at launch, and otherwise the first time a reply is about to use Reminders and macOS hasn't been asked. Sending a message never asks by itself, and a call your message ruled out never asks. If access is off, Settings, Tools says so under the switch with a button that opens the right pane in System Settings, and a request in chat gets a plain answer saying access is missing and how to turn it on. Pulse, scheduled work, and other autonomous paths cannot invoke them. Adding or completing a reminder follows the **Change your reminders** rule, so it runs without asking unless you change that rule.

Each call renders as a pending, succeeded, or failed activity chip. Expand it to inspect the JSON request and result. Activity is stored with local conversation history without endpoint credentials or authorization headers. Unknown tools, disabled or unavailable tools, invalid JSON arguments, and calls past the loop limits do not execute. Their bounded error result is returned to the model. Tool execution is bounded to four rounds, eight total calls, and two actual web searches. A reached limit triggers one bounded synthesis without tools. If synthesis cannot answer, the transcript retains useful evidence as an unfinished answer with follow-up or retry controls. A tool failure, malformed stream, or endpoint outage also preserves received text and activity.

Settings, Model also holds each model's capability profile and the optional vision bridge. The profile (accepts image input, supports tool calls, supports streaming replies, images per request) defaults from a bundled name-pattern table of known vision-model families and can be overridden per model; Use defaults clears an override. The profile is enforced at request time: a model marked without tool support receives no tool schemas, a model marked without streaming gets one complete non-streamed response, image history is trimmed to the per-request limit, and a model marked text-only never receives image parts, including images from earlier turns after a model switch. The vision bridge is any separate OpenAI-compatible vision endpoint (base URL ending in `/v1`, model id, optional keychain-stored API key; `VERA_VISION_BRIDGE_BASE`, `VERA_VISION_BRIDGE_MODEL`, and `VERA_VISION_BRIDGE_API_KEY` override the saved values). When the active model does not accept an attached image, a configured bridge describes it and the description enters the request as labeled context with the bridge model named on the turn; without a bridge the app asks whether to send the message without its attachment. Attachments only ever leave the machine toward the model endpoint or the bridge you configured.

Remote MCP tools use the explicit setup described in [connected service tools](MCP.md).

Continuing a Pulse card into chat is native and local. The first continuation of a card re-reads `GET /pulse/cards` and then stores the card's text, sources, and provenance in the local database, so vera-api must be reachable only for that first step. After that the conversation opens offline, survives the card's expiry, and is reused by later continues of the same card. Card images are not cached locally.

### Custom chat tools

Chat tools beyond the built-ins are configuration, not code. Drop a JSON file in
`~/.vera/tools.d/` (next to `config.json`; `VERA_CONFIG_DIR` relocates the whole directory)
and the app loads it at startup and again whenever Settings saves. Each valid file becomes
a native tool: a toggle appears in Settings, Tools, the model is offered the tool when it is
enabled and available, calls execute over HTTP, and each call renders as an activity chip
in chat like any other tool. A file that can't be loaded is skipped and its tool is never
offered to the model. Settings, Tools shows a line for it that names the file and says what
to change, for example: garden.json wasn't loaded. It uses "pattern", which Tandem can't
check. Remove it and save.

A declaration is one JSON object per file. For example, a tool over a home inventory
service:

```json
{
  "name": "list_inventory_items",
  "title": "List inventory items",
  "description": "Looks up items in the household inventory service by name or location. Use this when the user asks what is in stock or where something is stored.",
  "parameters": {
    "type": "object",
    "properties": {
      "query": { "type": "string" },
      "in_stock_only": { "type": "boolean" }
    },
    "required": ["query"],
    "additionalProperties": false
  },
  "endpoint": "/inventory/items",
  "method": "GET",
  "confirmation": "none",
  "timeout_s": 20,
  "enabled": true
}
```

- `name`: the unique function name the model calls. A name already used by a tool built
  into Tandem is refused, and so is a name another file already took.
- `title`: the short label shown in Settings and in the activity chip.
- `description`: what the tool does and when to use it, written for the model.
- `summary`: optional. One short line for people, shown under the title in Settings,
  Tools. The `description` is never shown there. Without a `summary` the row shows the
  title alone.
- `parameters`: a JSON Schema object with `type: "object"`, `properties`, an optional
  `required` list and an optional `additionalProperties: false`. Each property has a
  `type` of `string`, `boolean`, `integer` or `number`, and may also use `description`,
  `enum`, `const`, `minLength`, `maxLength`, `minimum`, `maximum`, `default`, `title` and
  `examples`. Arguments are checked against these before any request is sent, and a
  string property without its own `minLength` must not be empty. A file that uses any
  other keyword, inside a property or next to `properties` (for example `pattern`,
  `format`, `items`, a nested object, `oneOf` or `$ref`), isn't loaded.
- `endpoint`: an absolute URL, or a path starting with `/`, resolved against the
  configured vera-api base URL. A path-relative tool stays unavailable, and off the list in
  Settings, Tools, until that URL is set.
- `method`: `GET` sends the arguments as query parameters; `POST` sends them as a JSON
  body.
- `confirmation`: `"required"` always asks before the request fires, whatever your rules
  say. That holds in a chat and in work it does on its own that you started: the step waits on a card
  with no Always allow choice. With `"none"`, a `GET` runs immediately and a `POST` follows the **Send on
  your behalf** rule, which asks first by default: **Allowed** runs it with no
  card, and **Not allowed** stops it. A `GET` marked `"required"` is treated as a change instead of a lookup: it
  counts under **Make other changes**, always asks, and **Not allowed** stops it.
- `timeout_s`: optional, seconds before the call is abandoned (default 20).
- `enabled`: optional, default true.
- `json_fields`: optional, POST only. Maps a declared string property to a request body
  field, and the string must then contain a JSON object, for example
  `"json_fields": {"filters_json": "filters"}`. This lets a tool accept a nested object
  while the parameters stay within the supported subset.
- `sends_to`: optional, POST only. Lists the declared string fields that say where a
  message goes, for example `"sends_to": ["to"]`. A field can hold several addresses
  separated by commas or semicolons. Leave the list empty, `"sends_to": []`, for a tool
  that always posts to the same place. With fields listed, the confirmation can remember
  one recipient, and an address you typed yourself goes through under your **Send on your
  behalf** setting. With an empty list, the confirmation can remember the tool. With no
  `sends_to` line, a sending tool can only be allowed one time from its confirmation,
  though the **Send on your behalf** setting still applies to it as before.
- `verbs`: accepted so older files still load, and no longer used. Whether a typed
  request can run a tool without asking is decided by checking your message against the
  exact action, as described under Rules.

The response comes back to the model as tool data: JSON is preferred, plain text is
tolerated, and it is held under a size cap. A non-2xx response shows in chat as a failed
tool call with its status. Deleting a declaration, or setting `enabled` to false, removes
the tool starting with the next message.

The app bundles a few declarations this way: an actions surface and skill authoring. Both
ride vera-api routes and activate once the vera-api base URL is configured.

### Native personal memory

Settings, Memory controls the optional native personal-memory feature. It starts off after upgrade. Approved memory is stored only on this Mac, in the app's local database, and are organized in the Memory Library as **You**, **Topics**, **Areas**, and **People**. With embeddings unset, approved memory uses local lexical recall without model calls. A configured embeddings model enables semantic recall. A compatible chat model can create bounded proposals from completed turns and natural-language change requests. Missing or failed optional models leave ordinary chat usable. Generating proposals and embeddings sends the current turn and your existing memories to the memory endpoint, which is separate from the chat endpoint: Settings, Memory has its own base URL (an OpenAI-compatible `/v1` URL), an API key kept in the keychain, a Test button that lists the models it serves, and pickers for the embeddings, extraction and optional rerank models. `VERA_MEMORY_BASE`, `VERA_MEMORY_API_KEY`, `VERA_MEMORY_EMBEDDINGS_MODEL`, `VERA_MEMORY_EXTRACTION_MODEL` and `VERA_MEMORY_RERANK_MODEL` override the saved values. Switching chat profiles never moves memory. With no memory endpoint, recall uses local search only and the status says so. A llama.cpp server with an embeddings preset and a reranker preset (for example Qwen3-Embedding-0.6B and a Qwen3-Reranker GGUF converted with the reranker tensors) serves all three routes. The native persistent-workspace adapter shares this store and its memory controls; changing the internal runtime does not create a separate memory library.

All generated changes wait in the Memory review queue. Tandem does not automatically create, update, merge, suppress, or prune approved memory. Episodic memory requires an absolute expiry date, stops appearing in recall after that date, and is removed by an automatic groom once the date has passed, with each removal recorded in the audit trail. A conversation can be excluded from suggestions through its sidebar menu.

Search past chats and Suggest memories from finished chats are separate switches. Turning either one off, or turning memory off, stops work already underway: a past-chat scan stops at the next turn, and a reply that just finished doesn't get reviewed. The Memory screen's scan button won't turn Search past chats on for you.

Sensitive information has two choices. Never remember (the default) skips any turn that looks like it holds a password, key, code, or settings text. Suggest for review only lets those turns produce suggestions marked "Contains sensitive text:" in the review queue. Nothing is saved until you accept it, and passwords and keys are skipped either way.

Opening a memory's source jumps to the exact message in the conversation and highlights it briefly. If that message was deleted or edited, Tandem opens the conversation and says so.

For explicit facts, stock changes, and care records, use **Record from evidence** in Memory, select a saved user message, and review the proposal before accepting it. This needs no extraction model and does not synchronize live inventory. See [Native memory](NATIVE_MEMORY.md) for recall budgets, source deletion, corrections, and the privacy boundary.

### Conversation ingestion (opt-in)

vera-api's Profile Graph learns from conversation transcripts. Alongside the scheduled pull sources, `POST /conversations/ingest` accepts batched transcripts pushed by a client (each with a stable `conv_id`, a unix `ts`, and role/text messages). The endpoint is guarded by the `X-Agent-Token` header matching `KNOWLEDGE_AGENT_TOKEN` and rejects everything when that variable is unset, so nothing is ingested unless you explicitly configure the token and point a client at it. Ingestion is idempotent per `conv_id`: re-posting a conversation is counted as a duplicate and changes nothing.

When vera-api is configured, Pulse and the other ambient surfaces continue operating independently. The two opt-in surfaces afterward each live inside the feature they drive:

- **Plugins**: the store for server-side integrations, a tab in **Settings** (⌘,). Each card is one integration: enter URL + key, **Test**, **Save & Enable**. The app writes vera-api's config in the same step. Experimental features (whole-house event modeling, media curation) sit behind their parent integration with an explicit consent sheet, off until consented.
- **Veins**: Pulse's ambient monitors, opened from the **Veins** button in the Pulse header. **Tandem ships with none**: a vein is something you build for your own life (a river gauge, a service-status watch, a geopolitics bar, whatever deserves an ambient eye), and your catalog starts empty. Every vein is a schema-validated JSON definition living one file per vein at `/data/veins.d/<kind>.json`, managed through the API (`GET /pulse/veins/schema` serves the contract, `POST /pulse/veins` creates). A vein carries a `pipeline` of blocks (the built-ins `web_search`, `http_fetch`, `ha_state`, `trip_band`, `llm_judge`, `llm_compose`, `situation_cluster`, `present`, plus code-backed blocks capabilities register, plus any Python modules you drop in the data volume's `blocks.d/`, the code extension point for bespoke sources, each calling `vein_engine.register` at import) and a cron `schedule`, and the vein engine runs it: dropping a valid definition file in place is all it takes to have a running ambient monitor, and a definition marked `standing` keeps one always-present card updated in place instead of alerting. Each pipeline vein registers a scheduler job as `vein_<kind>`, `POST /pulse/veins/{kind}/run` fires it on demand (`dry_run=true` returns the would-be cards without posting), and the engine owns quiet discipline: one card per distinct situation (updated, never stacked), a seen-memory so watchers don't re-alert on a standing story (`VEIN_SEEN_DECAY_DAYS`, default 7), and a schedule floor for LLM-bearing pipelines (`VEIN_LLM_FLOOR_MINUTES`, default 30; engine state in `VEIN_ENGINE_DB_PATH`). Per-vein enable/options state lives separately in `/data/veins.json`. The Veins pane shows only what this deployment can actually run: a vein whose definition requires an integration appears once that integration is connected (`GET /pulse/veins/catalog` returns exposed veins, `?all=true` adds the requirement-unmet ones for the pane's Add-a-vein browse sheet), and removing the integration hides the vein again while keeping its settings. Veins you author yourself always show, whatever their requirements. You don't have to write definitions by hand: `POST /pulse/veins/builder/turn` runs the authoring conversation against whatever model `VERA_BASE`/`VERA_MODEL` name (describe what you want watched; each turn returns prose plus a schema-validated draft), and `POST /pulse/veins/builder/dry_run` executes an unsaved draft once and returns what would have posted, persisting nothing. With no model configured both endpoints report disabled cleanly. After a vein exists, its Configure sheet can reopen it in the builder to edit the definition in place or delete it outright (`PUT /pulse/veins/{kind}/definition`, `DELETE /pulse/veins/{kind}`), so the whole lifecycle lives in the app.

**Sharing veins.** A vein is a file, so it travels. Export one from its detail sheet (or `GET /pulse/veins/{kind}/export`) and you get a `<kind>.vein.json` with deployment specifics stripped: provider URLs, env-seeded option defaults, and any secret-shaped strings are cleared, so the file is safe to hand to anyone. Import one from the Add-a-vein sheet (or `POST /pulse/veins/import`): it validates against the schema, re-resolves requirements on your deployment, warns about anything unmet or any pipeline block this build lacks (the vein simply cannot enable until it exists), and lands the vein **disabled**. Review it, then enable it exactly like a vein you built yourself. A file from a newer deployment format is refused with a clear message rather than imported half-understood.

Both are UI over vera-api's API; headless deployments can do everything with `curl`.

## 4. Integrations, one by one

Each integration unlocks its capability when its test passes; each degrades to "off" when absent. All are configurable from the Plugins store in Settings or `.env`:

| Integration | Unlocks | Notes |
|---|---|---|
| Home Assistant | Live home state in chat and Pulse, confirm-gated device actuation, the `ha_state` vein block | Use an IP for the URL, not `.local` (containers can't resolve mDNS). Long-lived access token. |
| Overseerr | Media requests from chat, availability checks; the media-curation blocks for a weekly digest vein (experimental, consent-gated) | |
| Unraid | Confirm-gated container updates, host actuation, update digests | Official Unraid API (GraphQL) with an API key |
| SearXNG | Web search for the Mac app (set in Settings, Search), plus vera-api research, Pulse, watcher veins | Strongly recommended; run it next to vera-api |
| Embeddings | Pulse novelty ranking and the duplicate-finding floor, profile-graph node embeddings for dedup-merge | Any OpenAI-compatible `POST {base}/v1/embeddings` endpoint; the model id is only needed for multi-model servers (llama-swap, hosted APIs). The LLM server can serve this too |
| Vision review | Reviews generated Pulse cover art and permits one retry | Any OpenAI-compatible vision-capable endpoint, including the primary-model endpoint when that model accepts images. Configure its base URL and model, then promote Pulse's visual-review workflow draft. |
| Apple Reminders | Reminders lists read/write from chat, shared lists included | URL of the `vera-reminders` bridge (see satellite services below) |

## 5. Satellite services (all optional)

These are **documented HTTP contracts** with reference implementations in this repo. The references are MLX-based (Apple Silicon), but anything that implements the contract fills the slot:

| Slot | Contract | Reference |
|---|---|---|
| Image gen | The Mac app talks to ComfyUI directly (see [Image generation](#image-generation)); the server stack uses the OpenAI Images API `POST {base}/v1/images/generations` | ComfyUI with the Qwen Image 2.1 weights for the app; `services/vera-image` serves the OpenAI contract for vera-api, `IMAGE_PROTOCOL=vera` adds deterministic seeds + the vision pause/resume extension |
| Vision | OpenAI chat completions with `image_url` content parts | Any MLX/vLLM-served VLM; see `services/vera-vision` for the launchd template |
| Coder | OpenAI `/v1` with tool calling (`DREAM_TOOL_PROTOCOL=hermes` for servers that pass model text through untouched) | `services/vera-coder` |
| Reminders | Small HTTP API over EventKit: `/health`, `/lists`, `/reminders` | `services/vera-reminders`; install with `scripts/deploy-vera-reminders.sh` |

Reminders reaches EventKit, Apple's only supported door into Reminders, which must run
on a **Mac signed into the iCloud account whose lists Tandem should see**. It sees shared
lists, so items added by Siri on any household device appear and Tandem's writes sync back
to everyone.

**If you run the Tandem Mac app, native chat does not need this service.** Open Settings,
Tools and enable **Apple Reminders**. The native permission prompt appears, and standard
OpenAI tool calls then reach EventKit directly inside the app. The separate Apple
Reminders entry in Settings, Plugins points vera-api at the standalone bridge below and
takes its URL. It does not expose the native chat schema. This path does not need vera-api
and runs only for an explicit chat ask.

`services/vera-reminders` remains the headless reference for deployments with no Mac
app. Run `scripts/deploy-vera-reminders.sh` on a signed-in Mac, approve the one-time
prompt, then enable the Apple Reminders integration with the bridge URL.

Every satellite env var (models, ports, paths) is documented in `.env.example`'s
companion-services section. The image and vision services ship launchd templates installed
via `scripts/install-launchd.sh`.

## 6. The scheduler

In-app schedules for research and documents are separate and are described under [Scheduled work](#scheduled-work) in the Mac app section.

vera-api runs all recurring work itself, with no external cron. Defaults:

| Job | Default | Gated on |
|---|---|---|
| Pulse briefing | daily 5:00 | Nothing (core, needs your LLM) |
| Home modeling (3 nightly jobs) | 2:00–3:30 | Home Assistant's home-modeling consent |
| Knowledge grooming | daily 4:00 | `KNOWLEDGE_GROOM_ENABLED` |
| Ranking weight fit from feedback | Sundays 4:30 | Nothing |
| Conversation extraction into the Profile Graph | daily 4:45 | Nothing |
| Vein runs (`vein_<kind>`) | each definition's `schedule` | that vein's enable state |

Pipeline veins register their jobs dynamically (one per definition, appearing and disappearing with the definition file), and the standard override convention applies (`SCHEDULE_VEIN_<KIND>`, `SCHEDULE_VEIN_<KIND>_ENABLED`).

With home-modeling consent on, the capture stream also tees every numeric `sensor.*` reading into a dedicated series store (`SERIES_DB_PATH`, default `/data/series.db`) retained for `SERIES_RETAIN_DAYS` (default 365). This is the substrate household forecasting reads. Inspect it at `GET /home/series` (entities + counts) and `GET /home/series/{entity_id}` (raw points); on first init it backfills from the existing event log. With capture off it stays empty and both endpoints return empty cleanly.

A gated job never fires while its gate is closed: on a fresh install, no vein runs until it is enabled and the home modeling jobs do nothing until that feature is consented to. The ungated jobs in the table run on their schedule from the first start. The app's **Workflows** view, in the sidebar's **More** menu, renders all of this as a canvas: every flow as a node connected to the surface it feeds (the Pulse feed, the veins, memory, actions), with live status and running-state. The topology comes from `GET /agentic/graph`, a server-declared manifest, so a new capability appears on the canvas without an app update. Schedules can be pinned with `SCHEDULE_<JOB>` / `SCHEDULE_<JOB>_ENABLED` env overrides. A gated job reports *why* it is gated instead of running.

Clicking any flow opens it in the workflow editor, and the sidebar switches to the node library served by the API's workflow catalog. Every flow is served as a workflow definition with a Schedule trigger at the head reflecting its real schedule: scheduled code-backed flows project their steps, veins project one step per pipeline block, and Pulse serves its stored graph. In an editable flow like Pulse, drag nodes into the main workflow canvas (dropping one onto a wire splices it into the path), drag from a node's output port to another's input port to connect them, hover a wire for an insert shortcut, and pan or zoom the canvas to work with larger graphs. Select a node to configure it through fields rendered from its served schema, and use an explicit draft promotion when the graph is ready. Code-backed flows carry a locked profile: the graph reads and inspects like any other, structural editing is absent and rejected server-side, and the settings each node's schema declares (starting with the trigger's schedule) still round-trip through the same draft and promote path. Promotion applies a changed schedule to the built-in scheduler, which stays the thing that actually fires runs. The server validates every save and promotion and its message appears in the editor when a graph is rejected. Editing a draft never changes a published workflow.

A Run toggle on the same canvas overlays the latest recorded run, per node state, output counts, and duration, and selecting a node shows its recorded input, output, timing, and any error in place of the config fields.

Everything autonomous is auditable in one place: `GET /agentic/activity?hours=24` returns a normalized, newest-first feed merging scheduled job runs and the action audit log. The app renders it as the **Activity** view under Pulse, refreshed every 30 seconds, and recent events animate along their edges on the canvas. A missing backing store contributes nothing instead of erroring, so the feed works on any subset of the stack.

## 7. Verifying the install

1. `curl localhost:8089/health` confirms vera-api is up.
2. The startup config report lists every endpoint you configured (and flags anything deprecated or missing).
3. Chat in the app and ask something that needs a tool (e.g. a web search, once a search URL is saved in Settings, Search) and confirm the tool fires.
4. Trigger a Pulse run from the app (or `POST /pulse/run`) and watch cards arrive.
5. Create a vein (the in-app builder or `POST /pulse/veins`), enable it, and confirm its chip appears; its flow under Pulse, Workflows shows the next run time.

When something doesn't work, check the config report and `docker compose logs vera-api` first.

## Household assistant gateway

The optional [household messaging gateway](HOUSEHOLD.md) provides isolated inboxes, bilateral sharing consent, and an MCP Events adapter in a dedicated loopback runtime that reuses the API modules. The shared API can keep running unchanged. It is disabled until `HOUSEHOLD_CONFIG_PATH` points to a valid private configuration. Each consenting local assistant receives a distinct endpoint and revocable key; no account signup or OAuth server is required. Follow its setup and acceptance boundaries before enrolling anybody or enabling callbacks.

For a direct ChatGPT connection, the optional `HOUSEHOLD_PUBLIC_ORIGIN` setting enables an accountless OAuth adapter at one shared HTTPS MCP address. Members use a private one-time inbox code in ChatGPT's connection flow. The [gateway guide](HOUSEHOLD.md#direct-https-connection-with-oauth) covers approved HTTPS ingress, code issuance, revocation, setup-page generation, and actual event acceptance.

## Remote service tools

Native MCP connections are explicitly configured and connected from Settings, Tools. No service is enabled by default. A service with a stored tool list keeps each tool off until you approve it as a read or as a change. A service with none uses every tool it reports, on from the start, with the service saying which only read. Changes follow the Make changes through connected services rule. See [connected service tools](MCP.md) for approved reads and changes, schema support, reconnect behavior, the address rule, saved Bearer tokens and explicit OAuth sign-in. A token you enter for a service is kept in the macOS keychain until you disconnect or remove the service or change its address. Plain http addresses work only on your own network. The whole address is kept in the keychain too, and the configuration file holds only its scheme and host.

Plugins, Public lists the services that ship with the app, Home Assistant and GitHub. To connect Home Assistant, set up a tool server for it. Home Assistant's own is the Model Context Protocol Server integration: its address is where you open Home Assistant followed by /api/mcp, it takes a long-lived access token from your profile, Security, and it sees only what you exposed to Assist. A community add-on works too, with the address it shows you. Then choose the plus on its row, enter the full address and the token if there is one. Tandem shows what the server offers before it saves anything.

## Delegated companion execution

Packaged Mac builds include the pinned DSH runtime and Node executable. No global `dsh` installation is needed. A source checkout needs Node 24.22.3 or newer and `mise run dsh-deps` before starting general delegated work. `mise run native-dsh-test` checks the real DSH loop against scripted model replies and Tandem permissions without contacting a model.

The runtime uses the model profile selected in Tandem. Delegated generations send an output limit only when the profile sets Max output tokens. Without one, the runtime still plans its context around a reserve of 65,536 tokens, or half the context window for smaller models, and that number is never sent to the model. The endpoint must support the configured context size and any output limit you set. Reasoning settings are passed through without adding a separate thinking-token limit. Credentials and tool execution stay in the app. Missing or damaged runtime files stop the work with a recoverable installation error.

For the host protocol, plugin composition and current text-only boundary, see [DSH integration](../services/dsh-runtime/README.md).

### Local files and commands

Use **Add folder…** in the composer's plus menu to add a working folder. This turns on file tools for that chat. Commands also need Commands in your folders turned on in Settings, Tools. In a project chat the folder is added to the project, so it applies to every chat in that project. Their individual switches remain in Settings, Tools. Command lookup includes system tools, Homebrew and the account's `.local/bin`; other executables can be addressed by their full path. macOS may still ask for access to protected folders.

The current date and time come from the Mac system clock with each message. A connected service is not needed for ordinary local time questions.

### Apple Weather signing

Built-in weather uses WeatherKit and appears only in a signed app with its matching provisioning profile. In Apple Developer, enable WeatherKit under both Capabilities and App Services for `app.tandem.mac`, then generate a Developer ID provisioning profile with the app's signing certificate. Set `VERA_WEATHER_PROFILE` to that local profile when packaging, or set `weather_profile` in the local signing configuration. The profile stays outside the repository. Packaging validates its identifier, team, certificate, expiration and WeatherKit entitlement.

People using the app need no developer account. A named place needs no location permission; current-location weather asks through macOS when first needed. If location is declined, use a named place.

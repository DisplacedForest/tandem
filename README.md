<div align="center">

# Tandem

**A self-hosted AI assistant for your home.**

[![CI](https://github.com/DisplacedForest/tandem/actions/workflows/ci.yml/badge.svg)](https://github.com/DisplacedForest/tandem/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/DisplacedForest/tandem)](https://github.com/DisplacedForest/tandem/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](apps/vera-mac)
[![Python 3.12](https://img.shields.io/badge/Python-3.12-3776AB?logo=python&logoColor=white)](services/vera-api)
[![FastAPI](https://img.shields.io/badge/FastAPI-one_container-009688?logo=fastapi&logoColor=white)](services/vera-api)
[![macOS app](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white)](apps/vera-mac)

[Setup](docs/SETUP.md) · [Tools](docs/TOOLS.md) · [Contributing](CONTRIBUTING.md)

</div>

---

Tandem is a self-hosted personal AI assistant app: scheduled research briefings, opt-in ambient monitoring, persistent memory, and Home Assistant integration, running entirely on your own hardware with no cloud dependency. Tandem is the application; the assistant inside it is yours to name during setup. There is no built-in name: until you choose one, the app calls it "your companion", and so do these docs.

All endpoints, model servers, thresholds, and behavioral defaults are configuration: nothing is hardcoded: and every capability degrades gracefully when its dependencies are unconfigured.

## Architecture

Three components, connected by URLs:

- **An OpenAI-compatible model endpoint**: native text chat connects directly to its `/v1` API and keeps conversation history on the Mac.
- **vera-api** (optional): a single FastAPI service that lights up the ambient and experimental surfaces; each capability is one router: research briefings, ambient watch veins, home intelligence, document knowledge collections with retrieval, memory grooming, a scheduler, durable task storage with replayable events, and a typed confirm-before-acting actuation layer. The app is complete without it; connecting its URL adds these surfaces.
- **Tandem.app**: a native SwiftUI macOS client: chat, the Pulse feed, veins, memory curation, and integrations.

```mermaid
flowchart LR
    APP["Tandem.app<br/>native macOS client"]
    LLM["any OpenAI-compatible<br/>LLM server"]
    API["vera-api<br/>one container, every capability"]
    SEARX["SearXNG"]
    HA["Home Assistant"]
    INT["Overseerr · Unraid"]
    SAT["satellite contracts<br/>image · vision · coder"]

    APP --> LLM
    APP --> API
    API --> LLM
    API --> SEARX
    API --> HA
    API --> INT
    API --> SAT
    APP --> SAT
```

Run everything on one machine or spread it across several: topology is configuration. There are no hardcoded hosts in the tree, and the startup config report shows exactly what is wired.

## Features

### Chat: native, streaming, and local

Text chat streams directly from the selected saved OpenAI-compatible endpoint. Settings lists every model identifier returned by discovery, shows which model is selected and why, keeps the last successful model list for offline reference, and preserves the selection across relaunches. Conversations, messages, and inspected tool activity live in `~/.vera/vera.sqlite`, so chat works without vera-api. Each request's system context is assembled at send time in a fixed order: a compact shipped policy block, the active persona, user context, per-conversation instructions, the current date, time, and owner name, any recalled memory facts, and usage contracts for exactly the tools and presentation formats available to the selected model. Disabling a tool or switching to a model without tool support removes its instructions from the next request.

A native prompt library manages personas, user context, and reusable prompts in the local database with revision history, exact restore, markdown import and export, and a request preview that shows the read-only policy block above the user-authored sections. The previous single system prompt appears as the default persona after upgrade with no user action, and reusable prompts insert into the composer as message text rather than system text.

Native chat uses the standard OpenAI Chat Completions `tools` and streamed `tool_calls` fields. It validates names and JSON arguments before local execution, returns ordinary `tool` messages to the model, and continues until the model sends its final answer. The loop allows four tool rounds, eight calls, and at most two web searches per answer. At a limit, it makes one bounded tool-free synthesis attempt, with its closing instruction folded into the opening system message so strict chat templates accept it; if that fails, the answer is marked unfinished, says why in plain words, lists the changes and lookups the turn already made, and preserves useful source excerpts. Each executor has a 20-second deadline unless a tool declares its own. Limits, denials, timeouts, and failures retain received text and activity. Apple Reminders is the first built-in. It is disabled by default, requests macOS permission when deliberately enabled in Settings, Tools or the first time a reply is about to use it, and supports explicit chat requests to list, create, and complete reminders. Web search reads a SearXNG instance's JSON API directly from the app, using the URL set in Settings, Search. Results arrive as numbered sources on the turn. Without a search URL the web search tool is not offered to the model, and the model is told plainly that search is not set up. A `fetch_page` tool reads one public http or https page and returns bounded readable text labelled as untrusted page content (8,000 characters by default, 20,000 at most). It refuses private, loopback, link-local and `.local` hosts and follows at most five redirects. Deep research is not a foreground tool. It runs as background work in the app's own task engine, using the same SearXNG and page fetching, and returns a cited report in the original conversation. Saving a search URL turns on Web search, Read web pages and Research and documents in Settings, Tools, and each stays off until then. Image generation renders through a ComfyUI server set in Settings, Image: the app ships the Qwen Image 2.1 graph, queues it over the ComfyUI API, shows live step progress with a Cancel control on the turn, and keeps the finished image with the conversation with Open, Save and Show in Finder actions. Without a ComfyUI URL the model is told image generation is not set up and points to that tab. The separate Settings, Plugins switch controls optional legacy service wiring and does not expose a native chat tool. Each call appears as a live expandable chip and remains with the conversation after relaunch. File tools appear only in chats that have a folder added. Endpoints without standard tool calling continue as text chat and receive no private text protocol. Reviewed remote read tools use the [shared MCP catalog](docs/MCP.md); chat history starts fresh on a native install by design.

Background research needs a direct request in the current message, such as “Please start background research about lunar ice.” Earlier unfinished requests remain quoted context for follow-up questions. Saying what you don't want, in your own words, is understood by meaning: each action the model proposes is checked against what your message ruled out, and a ruled out call doesn't run. Repeated handoff calls from the same message reuse its saved task, even if the model changes its wording. Send a new message to request separate research. A document request works the same way (“Write me a document about lunar ice”) and lands as a markdown artifact in the same conversation and in Library. Progress shows on a card in the chat while the work runs, and the report arrives as its own message. Native research allows 30 seconds for planning and 60 for synthesis by default, with separate transport deadlines. These are bounded, nonpreemptive requests; a foreground message can wait for an already-running generation.

Additional tools are config, not code: drop a JSON declaration in `~/.vera/tools.d/` and the app loads it as a native chat tool alongside the built-ins, complete with its own Settings toggle, model-facing description, and confirmation policy. The app bundles a few declarations this way: an actions surface and skill authoring over vera-api routes, all of which light up once the vera-api base URL is configured. Anyone can add their own by pointing a declaration at any HTTP endpoint, such as a home inventory service reachable at `http://inventory.example:8090/items`.

Image attachments are native and local. Pick, drop, or paste png, jpeg, heic, webp, or gif images into the composer; each one is validated against a 20 MB cap, stored under the app's Application Support directory, and kept with its conversation across relaunches. Attached images go to the configured model endpoint as standard OpenAI-compatible `image_url` content parts, encoded inline, and to nowhere else. Local, remote, and Pulse media render natively, and anything that fails to load shows a placeholder instead of a broken layout.

Attachment routing is deterministic and disclosed. Every model carries a capability profile (image input, tool calls, streaming, an images-per-request limit) resolved from a small bundled name-pattern table of known vision families, and every field can be overridden per model in Settings, Model. Before each send the profile decides the route: a vision-capable model receives the image directly; a text-only model with a configured vision bridge (any separate OpenAI-compatible vision endpoint) gets the bridge's description of the image as clearly labeled context, never the image itself, with the route and full description visible on the turn; a text-only model with no bridge produces an explicit choice to send without the attachment or cancel. Nothing is sent silently, and a bridge failure keeps the message and attachment saved locally without contacting the model.

Advanced model controls live in Settings, Model behind a collapsed Advanced section, so ordinary setup never sees them. Every parameter is a typed declaration with a range, a scope, and a plain-language explanation: sampling (temperature, top p, top k, seed, penalties), tokens and stops, reasoning mode and effort, a streaming toggle, and a client-side context-length ceiling. Controls the selected model's capability profile cannot honor are disabled with the reason stated, overrides are stored per endpoint profile and model, and anything left at its endpoint default is omitted from the request entirely, so an untouched install sends exactly the same payload as before. A typed key-value editor covers provider-specific knobs through the chat template kwargs object, a per-request trace shows the final resolved parameter set actually sent, and when an endpoint rejects a parameter the app names it and offers a one-tap reset that retries without losing the message.

Long chats are compacted automatically: old tool results are cleared from what is sent first, and if that isn't enough the earlier part is summarized, with a line in the conversation showing where. The full conversation stays, and `/compact` does it on demand. See [docs/SETUP.md](docs/SETUP.md#long-chats).

Native personal memory is an optional Mac feature. Approved memory is stored only on this Mac. Generating proposals and embeddings sends the current turn and your existing memories to the configured model endpoint, and Settings shows whether that endpoint is on this Mac or remote. Memory starts off, stores approved readable facts beside local chat history, retrieves only relevant approved and unexpired facts within fixed budgets, and places every generated create, update, merge, suppression, expiry, or deletion in a review queue. Approved episodic facts are removed automatically once their expiry date has passed, each removal recorded in the audit trail. The Memory Library organizes items as **You**, **Topics**, **Areas**, and **People**. Approved-memory storage and lexical recall have no server dependencies. With embeddings unset, recall uses local FTS5 search. Memory citations open the existing detail view with saved source evidence and corrections; optional extraction and semantic recall use configured model endpoints. Search past chats, Generate proposals, and Sensitive information are separate settings. Turning one off stops work already in progress, and sensitive text is never remembered unless you choose to have it suggested for review. The persistent-workspace runtime adapter consumes the same approved-memory authority as focused chats. Use **Record from evidence** in Memory to review typed facts, stock changes, and care records from saved messages; counts are calculated from approved evidence. Tandem also suggests these stock and care records from your conversations, quoting your exact words, and you review them like any other memory change. See [Native memory](docs/NATIVE_MEMORY.md).

General delegated companion work runs through a bundled DeepSeek Harness (DSH) runtime. Tandem supplies the selected model and available tools, applies its permissions, records action receipts, and delivers the result. DSH owns the reasoning and tool loop with automatic context compaction. Specialized research and document pipelines and work already started with the previous executor retain their existing execution paths. See the [runtime integration](services/dsh-runtime/README.md) for supported extension points and current limits.

### Knowledge: document collections that ground chat

Settings, Knowledge manages document collections stored in vera-api's document engine: create and describe collections, add txt, md, pdf, docx, or html files, watch each file's index state (pending, indexing, ready, failed with the reason, stale), search and sort within a collection, and reindex or remove files. Any chat can then ground itself on selected collections: each turn retrieves the most relevant passages, the reply cites them inline, and the sources row names the collection and file behind every citation. Retrieval status is always visible (searching, how many passages, none relevant, or unavailable). Knowledge is an API-backed surface like Pulse: the Knowledge and Plugins tabs appear in Settings only once a vera-api address is set or vera-api runs on this Mac, chat shows no knowledge controls without one, and nothing retrieved ever writes into personal memory automatically.

### Foreground model priority

When the native app has an engine configured, chat and vision requests reserve foreground capacity before calling the model directly. Background worker generations and automatic memory extraction yield to waiting foreground requests. One background generation per shared endpoint is the default, with a bounded generation deadline. The app keeps its provider key locally; admission sends only an endpoint fingerprint and timing metadata. No engine configured leaves standalone native chat unchanged. See [inference admission](docs/SETUP.md#inference-admission) for failure behavior and configuration.

### Your companion and ordinary chats

The narrow global rail contains **Home**, **Library**, **Scheduled** and **Plugins**, with hover labels. **More** keeps Projects management, Pulse, Workflows, Activity and Memory available. Settings sits at the bottom. Beside it, the chat sidebar has round search and new chat buttons at the top, your companion's large tile under them, expandable projects with their chats, and recent conversations. Hover or focus a project row to start a chat there or open its options. Collapsing the chat sidebar keeps the global rail available. Every conversation, ordinary chats and your companion's alike, has a small bar floating at its top, and messages scroll under it. A strip across the top of the window holds back and forward, which step through the chats and screens you've had open, and the button that shows and hides the sidebar. They sit just right of the close, minimise and zoom buttons on every screen. In an ordinary chat the middle shows the chat's title once it has one, and the round more button at the top right holds the same actions as the chat's row in the sidebar: Rename, Pin or Unpin, Instructions, Move to project, Remove from project, the memory suggestions setting and Delete. A small badge on the tile's figure is green when nothing is waiting and changes when your companion has something new for you or needs your answer. The companion conversation is one pinned, ongoing conversation on the native chat engine. It keeps its own history and draft, separate from focused chats, and cannot be deleted from the list. The new chat button opens a separate ordinary conversation, and drafts are kept per conversation. Plugins is live, see [Connected services](#connected-services). Projects is live, see [Projects](#projects). Library is live, see [Library](#library). Scheduled is live, see [Scheduled work](#scheduled-work). Ordinary chats answer one message at a time in each conversation and save later messages in a visible queue. Returning to your companion preserves its thread, its draft and the work it is doing for you. Ordinary chat queues allow at most two active foreground turns across their conversations and eight waiting messages. A full queue keeps your draft and attachments intact.

Each answer has its own Stop control and tool approvals. Stopping an answer does not stop separate research; stop it from its card in the chat or from the Ongoing work panel. Accepted messages are saved before the composer clears. After a restart, unsent messages can resume with their original settings, while interrupted requests stay available for explicit review or retry. An uncertain action is never automatically replayed. Ephemeral keyed configurations without a stable saved profile require a new message after restart.

The conversation header shows its title. Replies sit in bubbles and your own messages are right-aligned. When a reply produces a document, a research report, an image or a canvas piece, a result row under it has an Open button. Reports and documents open in their reader and canvas pieces open the canvas. An action that needs your permission shows up inline as a card with Decline and Allow, and an arrow beside each for a choice that sticks. A declined action is shown as declined, not as a failure.

The **Ongoing work** panel on the right lists the work running on its own in the current chat with a title and a plain state for each. Selecting one scrolls to it in the conversation, and selecting a finished one goes to the message that holds its result. **View all work** shows every chat's work. While work is queued or running, a card under the reply that started it says what it is doing and has Stop, and each row in the panel for work that can still be stopped has Stop too. When the work finishes, the result arrives as its own message and the card goes. A card stays when the work needs your answer, such as an approval or a retry, or was stopped. The canvas and the panel share the right column, and an open canvas piece takes precedence.

Ordinary chat composers say **Message Tandem**. The companion conversation uses its saved name. The composer is one rounded field: a plus menu (files, folders and saved prompts), the message field, and the send button.

### Library

Library collects what Tandem produces across all your conversations: documents (background documents and cited research reports), images from image generation, every file created, edited, moved or trashed inside one of your folders, and the markdown, code, HTML, SVG and diagram pieces a reply can put on the canvas. Each row shows the title, what it is, the conversation it came from and a plain date. Search by name and filter by kind. Until something has been produced, the view explains what will collect there.

Opening an artifact shows it the way it should be read: rendered markdown with citations for research, an image viewer, a side-by-side diff for file changes, and a preview for canvas pieces. Buttons appear only when they apply: Open in conversation, Revise, Save as, Reveal in Finder (for images and for file changes whose file still exists) and Copy.

Revise asks what should change and sends that request into the conversation the artifact came from, with the artifact referenced. If the reply produces a new piece of the same kind, it becomes the next version. The artifact lists its versions, and any version can be viewed or saved. Editing a canvas piece's source in the side panel is not kept, so ask for the change in chat instead. Deleting a conversation that has artifacts asks whether to keep them or delete them too. Kept artifacts stay in Library under the name of the conversation they came from, without Open in conversation. See [Library in the setup guide](docs/SETUP.md#library) for storage.

### Projects

A project groups related chats, instructions, source folders and attached files. Expand its name in the sidebar to open a chat, or use its New chat button. Hover the project for a compact preview without leaving your conversation. Project options provides the same details from the keyboard. Edit project stages its name, instructions and folder changes until Save; Cancel discards them. Manage project files opens a separate manager with immediate add/remove actions. Projects under More provides the same editing controls. Deleting a project keeps its chats and saved work, which stop being grouped.

Project chats keep the project name beneath the composer, with Files and Plugins beside it. The project name opens its editor. Files offers Add files to this chat, Add folder… and Manage project files. A new project chat starts with a focused prompt; switching chats keeps each draft separate. Ordinary New chat starts outside the project.

A chat opened inside a project receives its current project name on each request and follows the project's instructions, applied after your persona and before the chat's own instructions. It can read and edit files in the project's folders, and a folder you add in a project chat is added to the project for every chat in it. Attached files can be read through the file tools as a read-only folder, and the tools refuse to change them and say so. A conversation belongs to at most one project. From the chat list, **Move to project** and **Remove from project** change membership, and the next turn gains or loses the project context.

Memory can be scoped too. Facts suggested from a conversation inside a project are tagged with that project, and recall inside the project puts those facts ahead of shared ones within the usual limits. Outside the project, recall works as it always has. The Memory Library can filter by project and shows which project a fact came from. See [Project scope](docs/NATIVE_MEMORY.md#project-scope) for the details. Projects don't index the contents of attached files, and they can't be shared, templated or nested.

### Connected services

**Plugins** in the rail is one page with search and **Add** at the top and two views, Public and Personal. **Personal** lists every remote MCP server you have set up, with its state in plain words. The three dots on a row offer Manage, the action that fits (Connect, Sign in or Disconnect) and Remove. Click a row to open its details, where you see the tools it offers and can turn each one on or off, run **Try** to test a read tool without a model, and see where the server applies: focused chats, your companion or the work your companion does on its own. A service you install starts with all three on.

**Public** is a short list that ships with the app, grouped by category: Home Assistant and GitHub. Nothing on it is installed until you choose the plus on its row and finish the steps, and you can connect anything else with **Add**. Installing Home Assistant asks for the full address of its tool server, and a token if that server needs one. GitHub asks for a token. Tandem checks what you entered, asks the server what it offers and shows every tool with the server's own name and description, grouped as Write and Read the way the server reports them. Choose which tools to enable before installing. You can allow selected changes without another approval, or trust the whole service, including tools it adds later. Manage lets you change these choices. Saved Ask and Never rules still apply. An entry you already installed shows three dots instead of the plus, and what you install is your own copy, so a later version of the list doesn't change it.

**Manage** opens a sheet with the entry's name, the scheme and host of its address, scopes and authentication, the timeout under Advanced, and the approved reads and writes when the service has a stored list of them, plus **Remove**. Removing a server disconnects it, and its tools stop being available everywhere at once. A token you enter is kept in your Mac's keychain until you disconnect, remove the service or change its address, and the service reconnects by itself after a restart. So does a service with no sign-in, until you disconnect it. Plain http addresses work only on your own network. Local stdio servers are not supported. See [Connected service tools](docs/MCP.md) for authentication, limits and the configuration file.

### The dot

The persistent companion conversation is one named assistant that stays with you. It has no settings of its own. Its name is the one in Settings, Identity, and its conversation has the same Rules for this chat item in the top bar's more menu as every other chat, where rules can only be stricter than the defaults in Settings, Rules. It can use whatever is turned on in Settings, Tools and in Plugins, with no separate list of its own. The first time you open the companion conversation, it introduces itself and asks one question at a time. Answer naturally to set its name and permissions, or skip a question and start talking. A name or rule set this way is the same one you'd see in Settings, Identity or Rules for this chat. Relaxing a companion restriction asks for approval of the exact change, and global restrictions still apply. Preference notes become memory suggestions for review when memory is on. Returning to the companion restores the message you were reading, including after relaunch. New replies stay below while you read earlier messages. The companion's figure and name sit in a plain left-aligned header, separate from the scrolling conversation. Click it to open its profile. The more button at the top right opens or closes the profile too, and also holds Pause or Resume, Rules for this chat and Start over. While the companion is working, clicking the line above the message box opens it too. It slides in beside the conversation, which narrows to make room, and slides back out with the same button or Escape. The profile starts closed every time you open the app. It shows the figure, the name and when the companion was last active, then Recent activity, Outputs and the companion's upcoming schedules, each with a switch to turn it on or off. A small green dot marks activity that's new since you last closed the profile. Pause and Appearance are in the profile's menu. Select a recent activity to read its request and available progress or result in the profile. Back returns to the overview. Go to chat opens the original conversation and the card for that work. When the result is saved, Open shows it in the Library. Retry and Stop this task appear when that work supports them. Outputs open the results the assistant produced, and Show more opens its Library. Pause holds the schedules that deliver to your companion's thread. Their runs are recorded as skipped and nothing catches up after you resume, while chat keeps working. Its rules are added only to requests in your companion's thread, never to focused chats or the work they start. Start over, in the more menu, asks first, then removes the conversation, the memories and pending suggestions that came from it, its schedules and its rules and folders, and opens a fresh conversation with a new introduction. The name, memories from other chats and everything in your Library stay. If the companion's saved state can't be read, its scheduled work is paused and a notice in its conversation has a Resume button. Chat, and work you ask for in chat, keep going.

The companion hands off lookups and actions while keeping the conversation available. Ask for something to be done in the companion conversation, like comparing a few options or sorting through notes, and the companion replies with one line saying what it will do. One message can ask for several separate things. While the work runs you can keep talking about anything else. When the work finishes, the result arrives as the next message there. The work receives the companion's name, its rules and a self-contained assignment with relevant confirmed facts from the conversation. It does not receive the conversation history. It can use the connected services and tools turned on in Settings and Plugins, in short rounds. The conversation shows plain progress and results, with decisions and cancellation when needed. Anything that changes something follows your rules. An action set to ask shows Approve and Decline on the card, and approval covers that exact action only: if your rules or folder access change, or ten minutes pass, it has to be asked again. An instruction you typed that your rules allow is carried out once without asking, when the delegated work carries it out. An action set to not allowed stops the work there, and the card says the step was not run and shows the step for you to do. It keeps going until the work is done, something fails, or you press Stop. If Tandem quits or a request times out partway through an action, it never repeats the action on its own. It checks where it can, and otherwise asks you whether it happened. The finished result lists each action with what was observed. It goes to Library only when you asked for something to keep. Work that stops at a step isn't saved to Library. Start over cancels work in progress before the conversation is cleared.

While work is going, you can ask in the companion conversation how something is going, answer a question it's waiting on, or stop it, in your own words. Approvals still use their buttons. You can also ask your companion to put one thing aside. It stays where it got to until you ask for it again, with no reminder or schedule. Ask to pick it back up, or to change what it should do and it keeps what was already found. Put aside and Pick back up are also buttons for that work in your companion's profile.

In the companion conversation, a long press or right click on a message brings up reactions and a menu with Copy, Select text and Reply. Reactions are saved with the conversation, and Reply answers that specific message.

### Durable background task storage

In your companion's persistent conversation, a finished result arrives once as a normal message with its title and source links. A document is made when you ask for a document. Updates arrive from the task event stream, and reopening the app refreshes saved work before resuming that stream. Stop and decision replies go to the task engine. Completed file outputs open only from the configured task workspace.

The app's own task engine holds the queue. It stores queued work, checkpoints, decisions, results, and ordered events in the app's local database next to the conversations. Background research plans sub-questions, searches the configured SearXNG, reads pages, and saves a report with numbered citations. Background documents are written the same way, one bounded model call per step. Tasks resume from committed checkpoints after a relaunch, and cancellation preserves collected evidence. Missing sources or an unusable report ask for an explicit retry. With Research and documents turned on in Settings, Tools, typed native chat can hand research or a document to this queue and continue the conversation. Research is refused with a plain explanation when no search URL is set. The app saves the request before starting it and can replay an interrupted handoff without creating another task. Generation uses the saved model profile and local credential. While work is queued or running, a card in the chat it started from says what it is doing and has Stop. When it finishes, the result arrives as its own message and the card goes; a card stays when the work needs a decision, such as Retry, or was stopped. The Ongoing work panel lists running work and each row has Stop. Completion adds one cited report or document that opens inside the app. Cards recover after relaunch, and saved reports remain readable. The optional vera-api still has its own task API for its own clients; see [the task API setup notes](docs/SETUP.md#durable-task-api) for its contract and limits.

### Background document drafting

In the native assistant, ask your companion to write a document in the conversation and it hands the work to the app's task engine with a brief, a short title and any inputs. The worker outlines, drafts and revises each section with one bounded model call per step. Long briefs and inputs are condensed in saved steps first, and every step is sized from one resource policy based on the model's context size, so a long request is completed rather than refused. Sections and plans have no set length or count. A reply that's cut short is never kept: a cut-off section is split into narrower sections, a cut-off plan is asked for again with fewer sections, and a plan that isn't in the form asked for is asked for again with the reason. A section is the Markdown the model writes, so a finished section is never thrown away over its wrapper. Each step gets up to two of these tries, then the document stops and says so with the sections already written kept. A revision that keeps failing leaves the draft as written. A reply that comes back empty or can't be read counts as one of those tries. A request that fails, times out or can't reach the model gets one automatic retry and then stops with its own explanation. If the model is changed in Settings while a document is being written, the document ends and says to start it again. A brief that asks for exactly N bullets produces one validated list body. Progress is saved between steps, and the finished markdown document is delivered as an artifact in the same conversation and collected in Library. While it runs, a card in the chat reads Writing and has Stop writing. The finished document arrives as its own message and the card goes. An interrupted model call waits for an explicit retry, and completed sections remain saved. It uses the saved provider and only the current request, without connected tools, memory retrieval or earlier conversation content. The vera-api task API still accepts `document` work for its own clients. See [document tasks](docs/SETUP.md#document-tasks).

When a document starts in the chat you're looking at, the companion's conversation included, it opens in a pane beside the chat. **Open document** on its card opens it again. The pane shows the sections written so far and fills in as each one is saved. The finished document opens in the same pane, from its result or from its finished entry in the work list. Closing the pane doesn't stop the writing. Stop stays on the card. In a narrow window the document takes the chat's place, with **Back to chat** to return. If a document is stopped, or can't be finished after some of it was written, what was written stays. The pane says so above the text, and its card offers **Open document** when there's something to open. A document that couldn't finish after some of it was written arrives as that card at the bottom of the chat.

### Scheduled work

The Scheduled view lets you set up work that happens on its own. A schedule is a name, what to do, where the results go (your companion's thread, or a chat of its own named after the schedule), and a repeat: every day, weekdays, weekly, every few hours, or once. Your companion carries it out. Cadence is always shown in plain words, like "Every day at 7:00 AM" or "Every Monday at 9:00 AM". There's no cron syntax anywhere. The time zone you created the schedule in is saved with it, so the clock time stays put if your Mac travels.

Scheduled runs only read, so a step that would send or change something is left undone, and the report says so. A schedule doesn't need the search URL. If the work needed a search your companion couldn't do, it says so in its result. Schedules made with an earlier version keep working the way they did.

You can also make a schedule from any chat. Ask in plain words, like "every weekday at 7, check my calendar and the weather and tell me what's on today", and a confirmation card shows the cadence, the work and where results go. Nothing is saved until you approve it. Approving creates the schedule and it shows up in Scheduled. This needs Research and documents turned on in Settings, Tools.

Each run's result arrives in the owning chat as one plain message, and a card appears there only when the run needs your answer. In a schedule's own chat, each run starts with the day and time, then the schedule's instruction as your message, marked "Sent by scheduled task" and folded with Show more when it's long, then how long the run worked, with an arrow that opens what it used and each step it took, then the reply. A run that couldn't finish shows what was written before it stopped. Choosing Scheduled puts the list in the sidebar, under New task: Active, Paused (folded until you open it) and Completed, which holds one-time schedules that have run. Each row shows the schedule's name, then its next run and how it repeats, like "Today 11:30 PM · Daily at 11:30 PM". Clicking a row opens that schedule's chat beside the list, where a run that's working shows in progress and the stop button stops it. A schedule whose results go to your companion opens your companion's thread at the newest message it produced. Hovering a row shows a menu with Pause or Resume, Run now, Edit and Delete. A run can also be waiting for you, when it stopped to ask a question, or blocked, when it can't continue until Tandem is open with the saved model profile. Neither counts as finished, and neither stops the next scheduled run from going ahead. Deleting a schedule removes its history but keeps the chats.

A waiting run shows its question and the choices, such as Retry, as a card in the schedule's chat. Picking one answers it and the run carries on. The menu bar item says how many runs are waiting for you. The first time a run waits, one message quoting the question with the same card is posted in your companion's conversation, even when the results go to a chat of its own, so you can answer there too. A schedule made with an earlier version posts it in the chat holding the run. It isn't repeated after a relaunch. Before asking anything, a failed model request (a timeout, a usage limit or an incomplete reply) is retried once automatically in the same step, and the run notes "The model request did not complete. Trying once more." A second failure in that step asks you.

The scheduler lives in the app, so it only fires while Tandem is running. If a time passes while the app is closed or the Mac is asleep for more than five minutes, the schedule catches up with one run once Tandem is running again, as long as the missed time is no more than 24 hours old. Older misses aren't made up or shown. If the previous run is still going when the next time arrives, the new one is skipped. Once you have a schedule, Tandem stays in the menu bar when you close the window, showing the next run and how many are in progress. You can turn that off in Settings, Identity. A schedule made with an earlier version to research a question still needs the search URL set in Settings, Search. See [Scheduled work in the setup guide](docs/SETUP.md#scheduled-work) for details.

### Tandem identity

Tandem is the application name. The assistant inside keeps whatever name you chose. There is no built-in name: until you choose one, the app calls it "your companion". The app icon is two overlapping green circles on a charcoal tile, and the menu bar item uses a monochrome two-circle mark that adapts to light and dark menu bars. The logo moves in response to real events, such as a greeting on launch and a bounded orbit while an answer is being generated, and it stays still when Reduce Motion is on. Details are in the [setup guide](docs/SETUP.md#tandem-identity).
### Quick ask

Press Option Shift Space from any app to open a small quick-ask panel that floats over whatever is in front. It shows the last few turns of the assistant's ongoing thread (the pinned conversation at the top of the sidebar), a composer, and a count of replies you haven't seen yet. Sending from the panel is the same as sending in that thread, with the same model, tools, rules and memory, and the reply streams into the panel. Open in Tandem jumps to the thread in the main window, and Escape or clicking elsewhere hides the panel. Your draft is kept when it hides. When something is waiting for your approval, the panel says so and Open in Tandem takes you to the card. While work runs, a small line above the message box says what it's doing. You can change the shortcut in Settings, Identity, under Quick ask. See [Quick ask in the setup guide](docs/SETUP.md#quick-ask) for details.

### Companion appearance

The assistant also has a small companion figure, and you can change how it looks from Settings, Identity, Change appearance. Pick one of three shapes (Pebble, Fold or Mallow) and one of seven colors (Sage, Periwinkle, Apricot, Rose, Sky, Mint or Pearl) in any combination, and the sheet shows a live preview under the same assistant name you use everywhere else. Nothing changes until you press Save, and Cancel keeps the previous appearance. The figure shows up wherever the companion does, including the sidebar, and it reflects what the companion is doing for you. Its states are shown through motion: ready, thinking, researching, writing, making a change, resting and needs you. Needs you only appears while a real question is waiting (it hops once, then holds), and with Reduce Motion on every state is a still pose. Details are in the [setup guide](docs/SETUP.md#companion-appearance).

### Working in folders

Any chat can work in folders you add. There's no mode to switch on. Choose "Add folder…" from the composer's plus menu or "Add folder" in the @ picker, or drop a folder onto the composer (dropping a file still attaches it). In a chat outside a project, the folder is attached to that chat like an attached file, and its chip above the composer has an x to remove it. In a project chat, the folder is added to the project and every chat in that project can use it. The composer shows the project's folders as chips without a remove button, and you remove them in the project's editor (Edit project, Source folders). Folders are still there after a relaunch. A folder inside one you've already added is refused, and adding a parent replaces any added folders inside it. Adding a folder from a chat, from the composer of a project or from the project editor turns on Files in your folders in Settings, Tools if it was off. Commands in your folders is separate and stays as you set it.

While a chat has a folder and the model supports tool calling, Tandem can list folders, read text files, search for text across a folder, write files, edit them by exact replacement, move or rename them, create folders, move files to the Trash and, once Commands in your folders is on in Settings, Tools, run commands with the folder as the working directory. Adding a folder turns on file access only. Nothing is ever deleted outright, and moving never overwrites. Every path is checked against the folders you've added, including symlinks that point elsewhere, and anything outside is refused with the path named. Each changed file shows on the turn as a card with a before and after diff and Open and Reveal buttons, and each command shows as a card with the exact command, the output, the exit status and why it was allowed to run. The cards stay with the conversation. If the current model can't call tools, the chat gets no file tools and the folder control says so. See [Working in folders in the setup guide](docs/SETUP.md#working-in-folders) for the limits.

### Rules

Settings, Rules decides what your companion may do on its own. Each kind of action (editing files in your folders, running commands there, moving files to the Trash, sending on your behalf, running risky commands, changing your reminders, making changes through connected services, making other changes) has one of three settings: allowed, ask first, or not allowed. Risky commands are privileged commands and commands Tandem can't read with confidence. Commands that send data elsewhere follow the sending rule. The defaults are edits allowed, risky commands not allowed, and commands, Trash, sending and other changes ask first. Three things aren't allowed unless you turn them on under Advanced at the bottom of that tab, one at a time: entering credentials, paying or transferring money, and permanently deleting outside your folders. When a setting asks first and the message you typed asks for one specific change to a file in your folders, a command you typed, or a send to an address you typed, Tandem asks the configured model whether your message asks for that exact action and target, and if it does, does that one thing once without asking. Tandem enforces your saved rules and the exact action itself, and it never overrides a setting of not allowed, anything under Advanced that isn't turned on, or a rule you saved to never do something. When the model says no, isn't sure, or the check can't run, you get the usual card. Nothing said in a conversation can loosen your rules without your click. A chat can tighten these from its Rules button, never loosen them. When a rule asks, a card on the turn shows exactly what would run, with Decline and Allow. Allow lets it happen once, and the arrows beside the two buttons hold the choices that stick: always allow in this chat, always allow everywhere, or never. Allowing a command covers later commands that start with the same two words, and Never on a command card stops commands in that chat. Choices you save are rules you can take back from the chat's Rules button. Declining tells the model it was declined and nothing runs again without a new request. See [Rules and commands in the setup guide](docs/SETUP.md#rules-and-commands).

### Pulse: scheduled research briefings

Tandem researches overnight: topics drawn from its own accumulating interests and what the household actually asks about: and produces briefing cards with cited sources, inline statistics, and charts. Pulse remains an optional vera-api surface. Continue in chat turns a card into a durable native conversation: the card's text, citations, and provenance are copied into the local database as the first message, so the conversation opens and survives even after the card expires or vera-api goes away. Creating that first continuation is the only step that needs vera-api reachable; each card maps to one local conversation, and continuing again reopens it. Remote card images are not cached locally and fall back to the existing placeholders when their source disappears.

<div align="center"><img src="docs/assets/pulse-detail.png" alt="A Pulse briefing card: stats, sourced prose, charts" width="850"></div>

### Veins: opt-in ambient monitoring

A row of status chips above the feed, one per vein: each an independently configured monitor that stays quiet until a configured threshold is crossed. **Tandem ships with none**: a vein is something you build for your own life. A river gauge, a service-status watch, a geopolitics bar: describe what deserves an ambient eye and the in-app builder turns the conversation into a schema-validated JSON definition with a block pipeline (search, fetch, threshold math, LLM judge/compose) and a schedule; dropping a definition file in place works too. Thresholds determine what surfaces; the model only explains what crossed them, one card per distinct situation, updated rather than stacked. Veins are portable files: export one and you get a `.vein.json` scrubbed of deployment specifics, import one and it lands disabled for review, so a monitor you build is a file anyone can drop into their own Tandem.

<div align="center"><img src="docs/assets/pulse.png" alt="The Pulse surface with its vein chips" width="850"></div>

### Workflows and Activity: the autonomy control room

Pulse, Workflows opens on a living canvas: every flow Tandem runs on its own: briefings, vein runs, grooming: drawn as a node graph connected to the surfaces it feeds, served by the API as a manifest (`GET /agentic/graph`) so new capabilities appear on the canvas without an app update. Running flows glow, outcomes tint their nodes, recent events travel their edges, and a node that used a tool carries a badge naming it on hover. All of it rides the built-in scheduler: a job tied to a vein or integration does not fire until that vein or integration is enabled, and gated jobs report why they are not running.

The map and the editor are two zoom levels of one surface: clicking any flow opens it in the same workflow editor. Every flow is served as a workflow definition through the same endpoints (`GET /agentic/workflows/{id}` and its catalog), with a Schedule trigger at the head reflecting the flow's real schedule: scheduled code-backed flows project their steps, veins project their block pipelines, and Pulse serves its stored graph. Opening a flow turns the existing app sidebar into a searchable node library and dedicates the main workspace to the connected workflow and selected-node inspector. The library, each node's configuration fields, and the graph rules all come from the server's catalog, so a node type registered server-side appears in the palette with editable, schema-rendered settings without an app update.

Each flow carries a served profile that decides what editing it allows. Pulse's profile permits structural editing: nodes can be added, wired, configured, and arranged in a draft; the server's validation verdict decides when a draft can be saved or promoted, and the published flow stays unchanged until that draft is explicitly promoted. Code-backed flows carry a locked profile: their graphs render, pan, and inspect like any other, structural affordances are simply absent, and the server rejects structural edits; settings each node's schema declares (starting with the schedule on its trigger) stay editable through the same draft and promote path. Every workflow starts with a trigger node configured in plain schedule fields that map to the built-in scheduler, so what starts a flow is visible and editable right on the canvas. A schedule set outside those fields (a server env override, a custom cron) renders as server-managed instead of masquerading as an editable default.

The same canvas also replays results: a Run toggle overlays the latest recorded run on the graph, tinting each node by how it finished and captioning it with its output count and duration. Selecting a node in run mode swaps the inspector to what that node actually recorded (input, output, timing, state, and any error) and the visual review nodes show their per-card evidence, cover image, verdict, and retry. Run mode is read-only over recorded runs; with no run recorded yet it says so instead of inventing one.

Everything Tandem does on its own is also auditable in one place: an Activity feed (`GET /agentic/activity`) merges scheduled job runs and autonomous actions into a single newest-first list, shown under Pulse, Activity. Autonomy is wanted, and it is always visible.

<div align="center"><img src="docs/assets/agentic.png" alt="The Agentic canvas: every autonomous flow, live" width="850"></div>

### Plugins: configured from the app

This is the Settings, Plugins store for the optional server-side integrations, separate from the Plugins page in the rail, which holds the tool servers you connect (see [Connected services](#connected-services)). Each integration is a card: enter a URL and key, test, enable. Enabling an integration activates the capability across the stack. Experimental features (whole-house behavior modeling, media curation) require explicit consent and state exactly what they do before they can be enabled.

### Memory and home control

Tandem maintains an inspectable, editable memory store and grooms it nightly: every change reversible and surfaced as an audit card. With Home Assistant connected, Tandem answers from live home state and acts through a typed, confirmation-gated action system; nothing in the home actuates without an explicit confirmation. Trust is graduated per verb: an action explicitly enrolled as autonomous: which the registry permits only for low-risk, trivially reversible verbs: executes without a confirmation and surfaces afterward as a System card. No built-in verb is enrolled.

## The endpoint matrix

Every external dependency is a configuration slot with defined behavior when empty:

| Slot | Contract | Powers | When absent |
|---|---|---|---|
| Main LLM | OpenAI `/v1` | Native text chat and configured generation | Chat reports unconfigured; API surfaces still serve |
| SearXNG | `/search` JSON | Chat web search and background research in the Mac app, research, watcher veins, image sourcing | Search-dependent features report unconfigured |
| Coder LLM | OpenAI `/v1` + tool calls | Cross-model claim auditing, fact verification | Audits fall back to the main model; daily features unaffected |
| Image gen | OpenAI Images API | Pulse cover art | Cards use the best researched image instead |
| Vision | OpenAI chat + `image_url` | Image understanding in chat | Vision tools report unconfigured |
| Playwright | run-server websocket | Full-page renders for research | Falls back to snippets |
| Embeddings | OpenAI `/v1/embeddings` | Document knowledge indexing and retrieval, Pulse novelty ranking | Collections stay manageable; indexing and retrieval report unconfigured |

| Integration | Powers | When absent |
|---|---|---|
| Home Assistant | Live home state, actuation, the `ha_state` vein block | Home features off |
| Overseerr | Media requests, weekly curation digest (consent-gated) | Media curation unavailable |
| Unraid | Container updates, host actuation | Those update sources drop from update digests |
| Apple Reminders | Reminders lists read/write from chat, shared lists included (through the headless EventKit bridge, on a Mac signed into iCloud) | Reminders tools off |

<details>
<summary><b>Example deployment</b></summary>

<br>

One Linux server runs vera-api, SearXNG, and an RTX 3090 serving the main model via llama-swap. A Mac Studio runs the MLX satellite services (image generation, vision, the coder model) on demand, and a Mac mini runs the Apple Reminders bridge. A single capable machine can run the entire stack, and any component can be replaced by a hosted equivalent by changing one URL.

</details>

## Quick start

**Backend** (any Docker host: pulls the released image from GHCR):

```sh
git clone https://github.com/DisplacedForest/tandem.git && cd tandem
cp .env.example .env     # fill in the backend services you use; everything is optional
docker compose up -d
docker compose logs vera-api | head -60    # the config report: what's wired, what's not
```

Local source builds can reuse a Keychain-owned signing certificate; see [local signing setup](docs/SETUP.md#stable-signing-for-local-builds).

**App** (macOS 26+; earlier macOS can run releases up to 0.2.x): download `Tandem.app.zip` from the [latest release](https://github.com/DisplacedForest/tandem/releases/latest), unzip, drag to Applications. The app is ad-hoc signed, so the first launch needs right-click → Open.

**Backend without Docker** (macOS arm64): each release also ships `vera-api-macos-arm64.zip`, a self-contained engine binary: verify the checksum, unzip, run; data lands in `~/.vera/data` (see `docs/SETUP.md`).

**Backend on the Mac, app-managed** (macOS arm64): in the app, Settings, Services, Engine, **On this Mac** downloads and runs that same engine as a checksum-verified background service on `127.0.0.1`, points the app at it, and keeps it in step with app updates. No Docker and no terminal (see `docs/SETUP.md`).

Building either from source instead:

```sh
docker compose up -d --build        # backend (uncomment `build:` in docker-compose.yml)
cd apps/vera-mac && scripts/deploy.sh   # app: packages Tandem.app and installs it to /Applications
```

Onboarding has four steps: Endpoint (a friendly name, an OpenAI-compatible URL ending in `/v1`, and an optional key saved in the Mac keychain), Model (explicit discovery and selection), Memory (optional local memory, can be skipped) and Pulse (an optional vera-api service URL, can be skipped). Persona and tools live in Settings. The guide is skippable and can be resumed from Settings, Endpoints without touching chat history. vera-api remains optional and independently powers Pulse and the other ambient surfaces.

<div align="center"><img src="docs/assets/onboarding.png" alt="Onboarding" width="700"></div>

The full walkthrough, including native chat and every integration: **[docs/SETUP.md](docs/SETUP.md)**.

## Constraints

- The reference satellite services (image, vision, coder) are MLX-based and require Apple Silicon. Each implements a documented HTTP contract (OpenAI Images, OpenAI chat) that any compatible service can satisfy: the contracts are the interface; the references are one implementation.
- The native app requires macOS 26 or later. The packaged Pi runtime targets Apple silicon. The backend runs anywhere Docker runs.
- Tandem is built for a single household, not multi-tenancy.

## Contributing

Issues and PRs are welcome; merged work is credited in the next release's notes. See [CONTRIBUTING.md](CONTRIBUTING.md) for the conventions: everything parameterized, live data only, graceful degradation, one capability per router.

## License

[MIT](LICENSE). The interface icons come from another MIT licensed project, credited in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

The optional [household assistant messaging gateway](docs/HOUSEHOLD.md) reuses API modules in a dedicated loopback runtime, with separate inboxes and explicit sharing consent. It defaults to disabled and requires endpoint keys before household use. An optional HTTPS connection lets household members add one MCP address to ChatGPT and connect their own inbox with a one-time code, without a household account signup.

Remote read-only tool connections use the shared native MCP catalog. See [connected service tools](docs/MCP.md) for explicit setup and current boundaries.

Built-in Apple Weather checks current conditions and forecasts when the app is signed for WeatherKit. Source builds need an Apple Developer account and matching profile. See [Apple Weather signing](docs/SETUP.md#apple-weather-signing).

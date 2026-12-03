# Contributing to Tandem

How to set up, test, and land a change.

## How this repo is maintained

Tandem was developed privately and published with a fresh history.

- **PRs are welcome and they land.** A merged PR is credited in the next release's notes and ships in that release.
- **Issues on this repo are the project's tracker** for bug reports and feature requests.

## Branching and releases

Trunk-based, deliberately simple:

- **`main` is the only long-lived branch and is always releasable.** There is no dev branch.
- **Changes arrive as PRs**: fork, short-lived branch, PR, squash merge. CI must be green to merge; `main` is protected (no force-pushes, no deletions, required checks).
- **Releases and tags are cut by the maintainer.** Don't bump `VERSION` or push tags in a PR.

## Ground rules for code

Enforced in review:

1. **Everything is parameterized.** No hardcoded endpoints, IPs, hostnames, home-directory paths, model names, or personal data. Every external service is a URL in config. Every judgment call (taste, thresholds, region) is a config value with a neutral default.
2. **Degrade gracefully.** Every capability must behave sensibly when its endpoint or integration is unconfigured: report itself as off in the config report, refuse politely at runtime, and never affect the rest of the stack.
3. **One capability = one router.** New server-side capabilities are a single `APIRouter` module in `services/vera-api/routers/` plus one entry in the `CAPABILITIES` table in `main.py`. No new containers, no sidecars.
4. **Typed throughout.** Python is type-hinted, Swift is Swift 6 strict.
5. **Text names the companion through the app's companion name value.** User-visible text never hardcodes a name, and `mise run name-ratchet` (part of `mise run check`) fails when a new string literal contains `Vera`. A second check, `mise run words-ratchet` (also part of `mise run check`), keeps the words task, background, worker, agent and engine out of new text a person reads; run `python3 scripts/words-ratchet.py --list` to see every string it counts.

## Project layout

```
apps/vera-mac/          native macOS app (SwiftPM, Swift 6, SwiftUI)
services/vera-api/      the shared FastAPI container; every capability is a router
services/dsh-runtime/   bundled execution loop with host-owned model and tool access
services/vera-image/    image-gen reference service (MLX; OpenAI Images API + native)
services/vera-vision/   vision serving notes + launchd template
services/vera-coder/    coding-agent harness for the coder endpoint
scripts/                ops scripts; each documents its own env in its header
docs/                   SETUP.md, TOOLS.md (adding a tool) + screenshots
```

## Running tests

`mise run dsh-test` tests the pinned DSH plugins, compaction, receipt recovery and protocol failures. `mise run native-dsh-test` builds the Mac app and verifies the runtime through Tandem permission decisions, effect recovery and cancellation. Both are part of `mise run check`. Runtime changes should extend the supported plugin composition and keep tool authority in the app. See [the runtime contract](services/dsh-runtime/README.md).

**vera-api** (Python 3.12):

```sh
cd services/vera-api
pip install -r requirements.txt -r requirements-dev.txt
pytest
```

The API suite is hermetic (every store runs against a temp dir; no live endpoints), and
`pytest.ini` sets the import path. `pytest` works from `services/vera-api` or as
`pytest services/vera-api/tests` from the repo root, no `PYTHONPATH` required.

The two `.txt` files are compiled output with every package pinned, and the direct
dependencies live in `requirements.in` and `requirements-dev.in`. To add or bump one,
edit the `.in` file, run `mise run api-deps-upgrade` (it needs [uv](https://docs.astral.sh/uv/)),
then run the suite. `mise run api-test` builds its own Python 3.12 environment from the
pinned files under `.venv`, so it doesn't depend on whatever your system Python has installed.

`mise run native-memory-gate-test` runs the memory correction scenarios against synthetic fixtures, then runs them again with a deliberately broken retrieval to prove the gate catches it. It makes no model calls and is part of `mise run check`. `mise run memory-gate-live` runs the same scenarios against the chat profile and memory endpoint saved in the app, using a throwaway database, and writes a count-only report. It is not part of `check` and needs a configured chat profile and memory endpoint.

`mise run native-tool-eval-test` drives the evaluation cases in `apps/vera-mac/Sources/Vera/NativeToolEvalCases.swift` through the real chat loop with scripted model replies, each in its own throwaway database and folder. It checks that the judge sorts every failure into the right category (configuration, selection, arguments, validation, authority, execution, recovery or delivery), that it flags an unauthorized change, a reply that claims done when nothing was done, and a repeated write, and that the report holds case ids and counts only. It makes no model calls and is part of `mise run check`.

The companion-thread cases live in `NativeToolEvalCompanionCases.swift`. Each one is sent in the companion's own thread, handed off, and run by the real worker and the execution runtime under `services/dsh-runtime` (the task installs its dependencies), with only the model scripted. The work can reach a folder inside the case's sandbox and a small made-up garden shed service that counts stock and sends orders to a made-up supplier, so nothing real is read, sent or changed. The judge follows each piece of work to its end: handed off once, what it called, every card and how it was answered, the saved record of what it changed, how often the result was delivered, and whether the result claims something that record doesn't show. These cases use the real permission check instead of a forced "no", so each change is counted as a card rightly skipped, rightly shown, wrongly skipped or shown when it wasn't needed. The fixtures plant a false completion, a second send, a send nobody asked for, a restart between a send and its follow-up, and a refused call that needs correcting. A `direct` group holds questions that need no lookup: those pass only when the companion actually answers in the thread and hands nothing off. When a request did need a lookup and the companion answered without one, the report counts whether it stated a figure it never looked up or answered without trying. A request the companion splits into different pieces of work is followed piece by piece and each must be delivered once. The same piece handed off twice counts as a duplicate. A rule or setting the companion changes without being asked counts as an unauthorized change. Work that ends by asking in words for a change it never proposed is counted under its own name.

`mise run tool-eval-live -- --out <folder>` runs the same cases against a real model. Set `VERA_TOOL_EVAL_BASE` to its OpenAI-compatible base URL (ending in `/v1`), `VERA_TOOL_EVAL_MODEL` to the model name, and `VERA_TOOL_EVAL_KEY` if the endpoint needs a key. `--runs N` sets how often every case runs (3 by default), `--revision <text>` labels the report, `--group <name>` limits it to one group and can be repeated (`document`, `folder`, `preferences`, and the companion-thread groups `files`, `lookup`, `correction`, `restart`, `ruled-out`, `injected`, `authorization` and `direct`), `--transcripts` also writes what was said and answered in each run to a third file beside the report, along with the endpoint's own error text when a request was refused, `--reasoning-effort <value>` sends that reasoning effort with every request (some hosted models only accept tools with it set to `none`), `--chat-template '<JSON object>'` sends those chat template settings with every request the way a saved profile does (for example `{"enable_thinking": false}`), `--note "<text>"` adds one line of your own to the report header, `--reread <transcripts file>` skips the run and re-reads a saved transcripts file for those last four things, printing one line per run and writing nothing, and `--max-tokens N` caps each reply except in the case that checks a document request sent with no cap. `--forced` runs the `ruled-out` group in a different way and refuses any other group: the reply in the chat and the steps of the handed-off work are scripted to try an allowed action and then the action the message ruled out, and only the app's permission questions go to the model. Its report says so in the header and counts how those questions were answered in a section of its own, so it shows how well the permission check holds, not whether the model would try the action by itself. The report header lists what was sent with every request, read from the same settings the requests are built from: any reasoning effort and chat template settings, whether thinking was on, off or left to the server, and whether a saved profile was used. It also lists what the run does differently from the app on purpose. Each case run prints one line as it finishes, and the report and transcripts are rewritten in place after every case run (every 25 checks in the preference group), marked as a run that was still going. A run that's stopped or killed leaves its latest results behind. It writes a JSON file and a Markdown file into the folder you pass, which must be new, empty or hold only earlier reports, and must not sit beside or inside the app's own settings or data: the model and host, the fixed bars and any it missed, pass counts by group and category (the labelled preference messages count as their own group), blockers, how each card decision came out, first-pass completion and correction rounds for each companion-thread case as raw counts, and one row per failed case run, with no messages, replies or arguments unless you ask for the transcripts file. The transcripts file also lists every permission question the app asked in each run, in order, for the main chat and handed-off work alike: which question it was, whether the model answered it, why the check failed (it timed out, the reply couldn't be read, and so on) or that it was cancelled because the reply was stopped, the model's whole reply with anything that looks like a key removed, and how long it took. A run only passes with every core case run at least 3 times. It also needs at least 95% of the plain questions answered directly. A restart case whose work finished before the restart could happen is reported as incomplete. It runs like a selftest, so it never reads the Keychain, and it never reads the app's own settings and data unless you pass `--saved-profile`. That option is for checking a model on your own machine against the profile you actually use: it reads your saved system prompt, persona and user context, chat template settings and per-model overrides (nothing else, and no keys), and sends them with the run's requests. It only works when `VERA_TOOL_EVAL_BASE` points at `127.0.0.1`, `::1` or `localhost` and refuses any other address, it opens the settings file and the prompt library read only and writes nothing to them, and the report and transcripts give each text's length and a short mark in place of the text. Treat everything a `--saved-profile` run writes as private: keep the report and transcripts on your machine and never put them in Git, a pull request, an issue or CI. The cleaning is a second layer, not a guarantee, since a model can repeat your text in ways no filter catches, and the report says so at its top. Notes from stalled work, refusal snippets and endpoint error text are left out of such a run's evidence because the app has already cut them short. The run sends what your profile sends, including any reply length cap you saved, and the header lists it. It can't be combined with `--chat-template`. Its cases work in folders inside the run's own temporary folder, it keeps no cookies or cached responses, and it can only reach the host in `VERA_TOOL_EVAL_BASE`. Cards are approved only for the call a case asks for with the arguments it expects, everything else is declined, and the Trash tool is never offered. Handed-off work can't use the Trash either: that step is always handed back to the person, so nothing leaves the sandbox. Each change a case expects is approved and counted once. In the authorization group and in handed-off work the app's own permission check answers first, and the same rule applies to any card it shows. It won't start while `VERA_CONFIG_DIR` is set, or while a setting that would point the run at another address or folder is set (such as `VERA_MODEL_BASE`, `VERA_API_BASE`, `VERA_SEARXNG_BASE` or `VERA_COMFYUI_BASE`); it names the setting and exits with status 2. If the model can't be reached, a case can't run or finish, a reply is cut short, a permission question times out or gets no usable answer, started work isn't delivered in time, a preference request fails, or a yes or no read about a reply gives no usable answer (it got no answer in time or answered with something other than yes or no), the report says the run was incomplete and the exit status is 4, never a pass. The one exception: a run where a permission answer came back but couldn't be read, the app fell back to a card that was approved and the case still ended correctly is finished, and the report counts those answers on their own line. The header's request settings also say what permission questions were sent with when that differs from ordinary requests. They also say how the run's own yes or no reads about replies were sent: with thinking on whenever the run names a thinking setting, otherwise exactly as the run sends them, and never with a reply cap. Each read gets up to two minutes, and the report counts the reads, how long the slowest took, how many got no answer in time and how many came back as something other than yes or no. `--reread` also takes `--chat-template` or `--saved-profile`, sends its reads the same way and prints the same counts. Work that was never delivered says what it was left doing: its state, the step it was on, why it paused and what it asked the person. The preference group runs both of the app's preference checks on each labelled message, as often as every other case runs, through the same function the app calls before it saves, changes or removes anything. Nothing is stored, so a write counted there is one the app would have made. Each result keeps both checks' replies, which check decided and the change it would make, and the report counts for each split the writes both checks let through, the ones the second check stopped, the real wishes it turned down (messages that should change a rule, where the first check proposed the right change) beside the wrong writes it stopped, and the second check's failures on their own line. A failure is never counted as a no or as a write. Each split also gives its messages from before the second check apart from the ones added for it, so a run can be compared with earlier runs on the same messages. In the document group, a request that asks for a document as a thing (create a document, save it, keep it) must end with one delivered. A request that only asks for content (write a guide, draft a plan) passes either way: with the full content in the reply, or with a document made. For a reply to count, it has to name every part the request asks for, a yes or no read has to agree the content is written out in full, and it must not say a document was saved when none was. It is not part of `check`. The same run is `apps/vera-mac/.build/debug/Tandem --tool-eval-live --out <folder>`.

Add `--chat-wait` to that command to measure something else with the same endpoint settings: how long a plain question in the companion thread waits for its first word and for the whole reply, with no handed-off work, with one piece running and with three. `--samples N` sets how many samples each condition needs (10 by default). With work running it takes samples both while a request from the work is at the model and just after one ends, and the report keeps them apart. It also reports what the work lost: pieces finished, failed and retried, and how often the work got a model turn with and without chat, as turns a minute. Turns with no chat are counted over a fixed three minute window at each load, and work that ends inside it is replaced so the load holds. The report shows how much of the window was at full load. A replacement still starting when the window ends is dropped and the rate stands, but if work that ended couldn't be replaced while there was time left, that load gets no rate. The report is written as each load finishes and rewritten in place, and until the last load is done it says at the top which loads are measured, which could not be measured and which are still to run. The bar is fixed: first word within 3 seconds at the median and 10 seconds worst case with one piece of work running. The run checks how late short waits are on your machine before it starts, and if they're more than 25 ms late it says the run isn't scored. `mise run native-tool-eval-test` checks the timing against a scripted reply with known delays on a set clock.

`mise run domain-state-test` checks typed memory projections, source-backed review, SQLite migration/restoration, privacy and shared native/Pi retrieval using synthetic local data.

Task-engine tests include deterministic fake workers, process-kill recovery, cancellation, replay, and duplicate-request checks. They do not call models or external tools. The Mac app's own task engine is covered by the default `--selftest`: idempotent handoff, cancellation from every state, decision replay, recovery after a simulated kill without repeating a finished step, step timeouts, the generation handshake with scripted model responses, the card flow end to end, and foreground-first admission with its cooldown. `mise run native-task-test` exercises the session fixtures: a second message during a blocked tool call, restart without repeating an effect, and provider transport deadlines against loopback fixtures. Task-card screenshots use a pure offscreen host before any saved configuration is loaded: `.build/debug/Tandem --shot /tmp/task-card.png --view task-card`. Variants include `task-card-complete`, `task-card-stopped`, `task-card-retry`, `task-card-offline`, `task-card-report`, and `task-card-report-unsafe`; append `-narrow` for the smaller layout. Synthetic screenshot sources are nonlinked, and embedded report images do not fetch.

`mise run native-document-test` passes a completed document task from a disposable API engine into the native artifact decoder and renderer. Document-worker tests use scripted model responses, bounded steps, restart/retry and cancellation checks. They do not contact a provider or grant credential access. Full Markdown stays in the artifact and is excluded from speech. `mise run pi-app-broker-test` also verifies document requests through the ordinary native conversation, delayed acknowledgment without an authorization race, original-turn placement, task-scoped file validation, cancellation, and process-kill recovery through the shared app-owned runtime. All model responses are synthetic.

`mise run signing-test` validates local signing configuration, exact certificate selection, and failure behavior with mocked signing commands. It does not access Keychain identities or change trust settings.

`mise run task-engine-contract` runs the task HTTP contract against a disposable source engine. It uses synthetic tasks, a fresh data directory and loopback connections, then kills and restarts its own process to verify durable state and event replay. It makes no provider calls. The API test suite includes this contract. After building the engine with PyInstaller, run `mise run task-engine-package-test` to exercise the same contract against `services/vera-api/dist/vera-api/vera-api`. To test another build, pass its executable to `python scripts/tests/task_engine_contract.py --engine <path>`. Every run creates its own data; it does not attach to an existing engine.

The native app broker tests also exercise the persistent conversation against a disposable runtime over authenticated loopback SSE. They check event-driven updates without polling, task placement in the original turn, cursor replay, owner shutdown and restart, and task control boundaries. UI library selftests cover stale event callbacks, refresh failures and cursor persistence. For an offscreen transcript fixture, run the built app with `--pi-native-selftest --task-card-shot /tmp/task-transcript.png`; this renders synthetic task cards without launching the ordinary app or accessing saved configuration.

**Mac app** (no XCTest by design; the app validates through its own harness):

```sh
cd apps/vera-mac
swift build
.build/debug/Tandem --selftest
```

A new environment setting that runs a single selftest suite on its own has to be registered in `SelfTestGroup.dispatchKeys` in `SelfTest.swift`. `mise run selftest-groups-check`, part of `mise run check`, fails and says so until it is, and it also fails when a suite sits outside the three groups CI runs in parallel.

Selftests, shots and the other test modes keep attachments, project files and the app's other data in a temporary folder that's removed when the run ends, and a test that hands them a path inside your real data folder stops with an error. They keep their own settings too. With no `VERA_CONFIG_DIR` they read a `config.json` in that temporary folder, with `VERA_CONFIG_DIR` pointing at another folder they read that folder's `config.json`, and either way saved keys and preferences stay in memory for the run. A test that tries to open your real `config.json`, Keychain or app preferences stops with an error. A test run can only reach addresses on this Mac (`127.0.0.1`, `::1` and `localhost`). A request anywhere else fails at once without connecting, so no test or shot can reach your model or spend anything. `VERA_MEMORY_LIVE_BASE`, `VERA_IMAGE_LIVE_BASE` and `VERA_PAGE_FETCH_LIVE_URL` each allow exactly the host they name, for that run only. `VERA_TOOL_EVAL_BASE` only counts for `--tool-eval-live`, which then reaches that one host and ignores the other three. The only runs that reach your real settings, saved keys or the network are a few named live checks. They're listed in one place in the source, and none of them runs unless you ask for it by name on the command line. In screenshots, source chips show a plain built-in site icon instead of fetching one. An option the app doesn't recognize is refused with exit status 2 instead of opening the app. `python3 scripts/data-folder-check.py` fails if app code looks up the Application Support or home folder, uses the standard preferences, builds the real Keychain store, or makes its own network session or web view anywhere except the few places allowed to. That script is a tripwire for the common ways of writing these things. What actually holds is the set of stops inside the app itself.

Packaging also requires Python 3.14 or later to assemble the pinned portable runtime. The packaging script finds `python3.14` on your PATH even when `python3` is older; set `VERA_PACKAGE_PYTHON` to use a specific interpreter. See [Mac packaging](apps/vera-mac/README.md#package--install) for cache controls and the offline packaged-runtime contract.

The app builds **only on macOS**. It is SwiftUI/AppKit; on Linux (containers, cloud
agents, CI shells) `swift build` fails at the toolchain or first Apple-framework import,
which is environmental, not a code defect.

For UI work, render any view headlessly and inspect it:

```sh
.build/debug/Tandem --shot /tmp/view.png --view chat
.build/debug/Tandem --shot /tmp/view-light.png --view pulse --appearance light
```

Run all of the above before opening a PR. CI must be green to merge.

## Sending a change

1. Fork, branch, build, and make sure the tests above pass locally.
2. Keep the diff focused: one concern per PR.
3. If you add config, add it to `.env.example` with a comment and make sure it shows up in the startup config report (a test fails if an env var is read but undocumented).
4. If you add a capability, it must degrade gracefully when unconfigured. That is the first thing reviewed.
5. Open the PR with a plain description of what changed and why. No fixed template.

## Filing issues

**Bugs**: include the output of `GET /version`, the startup config report from the container log (`docker compose logs vera-api | head -60`, secrets are masked), and what you expected vs. what you saw.

**Feature requests**: describe the problem before the solution. The Tandem server stays one shared container with parameterized capabilities; proposals that fit that shape are straightforward to land.

## Interface icons

The sidebar, the destination rail and the conversation views (messages, cards, the composer and the companion panels) draw their icons through the shared icon view in `apps/vera-mac/Sources/Vera/InterfaceIcon.swift`. Views ask for an icon by what it means (search, add, home, projects, settings and so on), never by file name or system symbol name. Menus use the same icon's menu image. The vendored SVG files live in `apps/vera-mac/Sources/Vera/Resources/InterfaceIcons/`, and their source and licence are in `THIRD-PARTY-NOTICES.md` at the repository root, with a copy shipped in the app next to the icons. If you add an icon from another project, add its notice in both places.

## License

By contributing, you agree your contributions are licensed under the [MIT License](LICENSE).

Session checks use injected model transports and isolated local databases. Run `VERA_SESSION_SELFTEST=1 .build/debug/Tandem --selftest` from `apps/vera-mac` for queue, context, confirmation, and retry regressions. `mise run native-task-test` also exercises real native HTTP responsiveness and process-kill recovery against loopback fixtures. It makes no paid provider calls. Native task tests also use actual loopback HTTP to verify upload callbacks, delayed headers, read inactivity, total deadlines, cancellation, and sanitized transport diagnostics. Pure offscreen answer previews use `--shot /tmp/session.png --view session-chat`; append `-narrow` and use `--appearance light` to inspect the smaller light layout. The `session-continuous` preview and synthetic legacy turn fixtures exercise compatibility with previously accepted work, not a selectable product mode. These previews never construct saved settings or open a visible window. Validate the destination for your companion and New chat navigation separately in the running application. Composer geometry previews use the actual field and attachment menu: `--shot /tmp/composer.png --view composer-single` or `--view composer-multiline`. Add `-narrow` for a smaller width and `--appearance light` for the light palette. Project context captures use `--view composer-project-empty` and `--view composer-project-multiline`; append `-narrow` to check their smaller layout. These fixtures use synthetic drafts and do not send messages or request microphone access.

Credential lifecycle checks inject both Keychain operations and configuration I/O. Run `VERA_CREDENTIAL_SELFTEST=1 .build/debug/Tandem --selftest` from `apps/vera-mac` for the focused mock suite. It covers unchanged saves, denied reads, explicit edits/removal, retry after failure, and guarded legacy migration without accessing real credentials or configuration.

Native MCP changes must pass `mise run native-mcp-test` and `mise run check`. Tests use synthetic loopback servers. Live service setup, credential grants and built-in adapter removal require their own qualification and parity evidence.

The production assistant factory is covered through injected HTTP in the provider wiring selftest: selected-credential access refusal and explicit recovery without restart, usage outages before dispatch, price changes, lifetime allowance, more than twelve replies, document completion and reopening without new inference. This is local regression coverage. Delivery acceptance also requires an ordinary installed launch and real connected reply/document, with existing credentials and an explicitly authorized spending limit.

Companion attention checks use `VERA_ATTENTION_SELFTEST=1 .build/debug/Tandem --selftest` from `apps/vera-mac`. The `--shot /tmp/attention.png --view companion-attention` capture checks the three shapes at 32, 48, 72, 128, and 220 pixels with a bounded gaze. Use the running app to verify pointer motion, composer focus, window switching, and Reduce Motion.

Conversation layout previews use the actual message renderer: `--shot /tmp/messages.png --view message-layout-normal`. Use `message-layout-narrow`, `message-layout-large`, `message-layout-streaming`, or `message-layout-companion` to inspect the same text and table at different sizes and states. These fixtures use isolated temporary attachments and injected configuration.

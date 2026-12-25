# Compos in Neovim

## Product contract

A workspace is a folder where work can continue for weeks. Someone should be able to open a project, see what is due for review, inspect a running agent, edit its output and resume the conversation after closing Neovim. A job search is one such project. It needs an accurate checklist even when an agent has finished researching a role and nobody has applied.

This document describes the native client in this repository against [Compos v0.9.46](https://github.com/svs/compos/tree/v0.9.46). The acceptance criteria specify the behavior to verify for each release. The final section proposes extensions and is outside the current client.

| Concern | Authority | What survives closing Neovim |
| --- | --- | --- |
| Folder membership, group identity and defaults | Compos group records and configuration | The group and its working directory |
| Tasks, notes, parent relationships and assignment | Compos todos | Saved task records, including closed work |
| Chats, agents, tools, permissions and routing | Compos chat buffers, archives and agent runtime | Daemon-managed conversations and running turns, subject to daemon lifecycle |
| Artifacts | Files on the shared local filesystem | Saved file contents |
| View and selection | Neovim state file per socket | Last workspace, view and eligible selected row |
| Unsent Neovim text | In-memory composer keyed by workspace, action and target | Drafts survive hiding the composer in the same session. Exiting Neovim discards them. |

Closing the client leaves Compos running. Restarting the daemon has different semantics. After a restart, read fresh state before claiming that a turn resumed. An archived transcript shows past work. An agent marked done tells us about a turn. Neither proves completion of a task or submission of an application.

## Working in a project

### Open a folder and resume work

1. Run `:ComposFolder` in an existing folder, pass it a directory, or use `o` from the board. Resolve the real path. Reuse a matching group. Ask for a name only when registering a new one.
2. Create a native group with the folder as its working directory. Keep the group's settings in Compos. Reject an occupied name pointing elsewhere. A group with no usable directory can still have tasks and chats worth reading.
3. Use `c` to create a task such as “Check the exported report”. Use `+` for a child, `N` to append findings, `R` to rename and `u` to change state. Use `d` to complete or reopen an ordinary task after confirmation.
4. Select the task and press `m` to confirm assignment. A fresh assignment gives the agent its brief through Compos. Repeating the action on a live assignment opens its conversation. Use `i` to follow up with its original chat. Verify the owner again under the task lock at delivery.
5. Close the dashboard. On return, `:Compos` reuses the session or loads navigation from disk. Resolve an explicit target by group ID, name or folder. Without a target, prefer the current or remembered group, then the configured default when no group was remembered. Fall back to an available group if the saved choice disappeared. A missing explicit target should leave the workspace picker visible.

### Inspect an agent and talk to it

The Agents view lists the selected group's conversations. Show parent and child relationships when the daemon supplies them. Render each visible chat once even if a parent is missing or links form a cycle. Show the agent's state, model, connector, effort and reason for waiting when available. Follow new text at the bottom and preserve the reader's position when they scroll back.

Use `C` to compose a new conversation or `i` to reply to a selected live chat. In Insert mode, Enter adds a line. Ctrl+S sends from either mode, and Normal mode Enter also sends. Escape followed by `q` hides the draft. Acknowledgment means the daemon accepted an operation. Read subsequent status and transcript updates to observe the outcome.

Read the global inbox in the same snapshot as the selected group’s tasks. Combine native `questions-open`, live agent requests and explicit review or blocked states. Deduplicate by group, kind and stable ID. A linked review or separate technical failure remains visible even when the same task has a filed question. The count includes user actions only. Opening a row rechecks workspace, identity and request revision. Changing focus, closing the pane or editing a draft cancels delayed navigation.

On macOS the optional daemon hooks react to task, question and agent state changes. Write only counts and a revision into a private file. The nonactivating indicator shows new or changed requests once and closes after the last one clears. An expired permission never authorizes an action. When desktop alerts are unavailable, use the next successful visible snapshot for a grouped Neovim notice. Hidden and failed refreshes preserve the previous notice set.

For an open task question, `i` drafts an answer keyed by workspace, question ID and a hash of the native task rendering. In a chat, require a unique match on both the recorded chat ID and displayed prompt. A live runtime request cannot use this path. A question row binds directly to its task ID. Show the prompt, options and eligible recipient. On Ctrl+s present an explicit review menu. Never infer an answer from a typed message addressed to a different turn.

Save only records the response through Compos’s native todo operations. A filed question is closed and its referenced tasks receive a note. A direct task blocker returns to todo. Revalidate the workspace, original question, revision, state and references under the todo lock. These writes are not a rollback transaction. If interrupted, check the task before retrying.

When the user explicitly chooses to resume, use the existing session of the unique linked task owner. Only use the recorded chat when there is no linked assignment. Reject conflicts, ambiguous IDs, another group, a pending permission, unfinished desktop input or an unavailable agent. Recheck after saving. Send a scoped todo event without injecting desktop selections. Persistence and dispatch have separate acknowledgements. Never replay an uncertain dispatch.

Neovim can respond to a verified, live permission card. Bind its popup to the selected chat, group and daemon request revision. Resolve the exact one-time action at response time, recheck the live request and use the request ID when responding. Never grant a broader permission, change saved policy or replay a failed decision. A sent response cannot establish that the backend executed an operation. The raw request stays in the daemon. Transcript text never creates an actionable card.

For [native live questions](LIVE_QUESTIONS.md) verify the group, chat, owner, active turn, request identifier, complete prompt and original choices against exactly one unanswered block. The user selects a choice or types the response. Cancellation leaves it pending. Reject stale or duplicate submissions. Preserve daemon permission policy and keep unverified prompts, persistent permissions and unsent desktop input in Compos. A blocked turn may require opening the desktop. A confirmed `x` requests cancellation of the selected running turn. Only a later status change establishes that it stopped. Reading an archived conversation must leave its runtime untouched.

### Review and edit artifacts

Browse Files from the group's working directory. Enter toggles a directory, focuses a PDF preview or opens the selected source file in a separate tab. Use `l` to expand or descend and `h` to collapse or select the parent. Preserve open branches on refresh. Keep matching ancestors when filtering. Show folder guides, the hidden count, and file icons and Git markers from Snacks when available. Ordinary text previews read at most 32 KiB and identify binary or truncated content. Use a separate scratch buffer for Markdown and highlighted HTML source. Preserve full Markdown lines and isolate renderer options from the other panes. On macOS, render self-contained HTML up to 2 MiB in an offscreen WebKit view. Preview one page of a local PDF up to 32 MiB through Poppler. Show the page number, cancel stale requests and offer source or text with `P`. Only `gx` opens a document externally. Hide dotfiles by default and toggle them with `H`. Skip control characters, links and special files. Recheck path containment after resolving the target.

Use `e` to edit the actual file in a normal Neovim tab. Check for unsaved Compos edits before opening it. A changed or missing path aborts the open. Save with `:write`, then use `:q` to return to the dashboard, including when other tabs are open. Asking about a file starts with its path in the draft. Save pending edits before asking the agent to read it.

In Files, use `r` to rename a regular file, `d` to confirm deletion and `R` to refresh. The direct actions use Snacks' LSP-aware rename and Explorer trash handling. They recheck the selected entry, file identity and both editors' pending edits after prompting. `E` on the board opens a floating Snacks Explorer rooted at the workspace. It retains native folder and bulk operations. Closing the popup refreshes the listing without changing the editor's working directory.

For files opened through the workspace, [compare current disk and daemon revisions](CONFLICTS.md) on focus and before saving. Reject known conflicts and external renames. Offer a read-only diff, a clean reload or explicit acceptance of a reviewed disk revision. A writer can still race the final write, and offline daemon edits may be unknown. The file list shows the directory's contents. It cannot attribute a particular change to an agent.

### Maintain the applications checklist

`:ComposJobs` targets the group named `Job Applications` and opens Pending. Any group containing a task with `project = applications` also gains the application views. Other tasks remain visible in Tasks, Review, Closed and All.

| User action | Result |
| --- | --- |
| Add a public HTTPS posting with `a` | Store the title, source and fit-check goal in a native todo. No external request is needed to record a link. |
| Press `s` | Prepare an editable job-search request. Review its criteria before sending. |
| Press `f` or `:ComposApply` on one eligible Job Applications board row | Start or continue that job with authority to submit once when verified. |
| Press `F` | Prepare an editable draft request without submission authority. |
| Finish a fit check | Keep the completed fit check in Closed unless the agent explicitly requests a review. |
| Press `d` on an unconfirmed application | Require a nonempty receipt reference or personal confirmation. Record the evidence in the task and set its state to done. |
| Reopen an applied row | Return it to the active checklist. Preserve its notes and history. |

Each direct request binds the selected task, owner, workspace, title, state, status and source. The sender validates these again under the task lock. An exact user apply command on a task or its linked conversation has the same effect. A draft, page content, search or generic assignment can never authorize a final click. The separate Firefox helper requires an active, bound submission claim. It verifies the original inactive draft, the posting and every populated field. The claim ends on reassignment, a technical stop, cancellation, a confirmed receipt or an uncertain outcome. A linked question can pause the request until it is answered.

The driver saves an attempt marker under a canonical posting identity before dispatch. Concurrent workers, aliases and restarts cannot issue a second click. Only positive receipt evidence marks Applied. Missing or ambiguous evidence stays in Review with a verification instruction. The client never sends an application during refresh or startup.

Reject credentials in the URL authority and common sensitive query parameters. Use publicly shareable links because the source becomes part of the todo record. Check all groups and states for duplicates before creating a task. Ignore fragments and normalize common application suffixes and tracking variants on supported applicant tracking sites. Preserve query distinctions on unrelated sites. Different URLs can still refer to one vacancy.

## Interaction and rendering

The dashboard uses a dedicated tab page with scratch buffers. It has a workspace and agent rail, a board of selectable rows, a detail pane and an optional composer. Wide screens (`>= 138` cols) allocate ~20% (clamped 24–36) to the rail and inbox, ~56% of the remainder to the center canvas, and the rest to the right chat/detail pane. On a narrow screen Projects replaces the rail. On a smaller screen open details below the board on demand. The same actions must remain reachable across widths.

- Press `z` (`<C-w>z` or `:ComposFocus [pane]`) to maximize a pane with live telemetry winbar pills (`1–4` swap maximized panes while zoomed), or `Z` for split-focus (`board` + `detail`). Closing or detaching guards against `layout.primary_pane(s)` so zooming `rail`, `inbox`, or `detail` keeps the session alive and clears media on hidden windows.
- `Overview` and `Graph` (plus `ALL OPS` via `gA` or `:ComposOverview all`) dock the active workspace chat in the right pane (`Overview` prefers an existing `Dashboard Designer` chat when present, overridable with `[a`/`]a`); `gp` pins or unpins that chat across all other tabs. Ordinary tabs keep their existing detail behavior whenever `chat_pinned` is false. On `Job Applications` workspaces, `Overview` and `Graph` append after `All` to preserve `1–9` tab positions.
- **Per-workspace AI Dashboard Designer (`Overview`):** When `Dashboard/dashboard.html` (or fallback `Dashboard/index.html`, `Dashboard.html`, `Dashboard/dashboard.md`, `Dashboard/summary.md`) exists under `group.dir` or `group.home` (fetched via `group-home-dir`), `Overview` renders a full-pane Retina 2× viewer (`slot = 'dashboard'`) with a slim freshness bar (`FRESH` / `STALE·N`), `[p`/`]p` paging, `P` Markdown text toggle, `gx` public-link/file picker, `e` editing, and live auto-reload on refresh/chat updates. Before design, `Overview` displays a domain-aware AI Dashboard Designer launcher (`gD` / `:ComposDesign`) plus text telemetry (keeping the node-edge graph on `Graph` / `gG` and `ALL OPS` / `gA`). Local `{{img:relative/path}}` tokens expand strictly inside `group.dir`/`group.home` with `O_NOFOLLOW`, PNG/JPEG magic headers, and a cumulative `1,920 KiB` stdin budget. `html-preview.swift` accepts an optional 5th `#RRGGBB` background-fill argument (preserving 4-arg white compatibility) so multi-page dark dashboards never render white trailing voids.
- **Durable cache DB (`cache.lua`):** `stdpath('state')/compos.nvim/dashboard-cache.sqlite` (mode `0600`, WAL mode, `umask 0077`, symlink refusal on DB/`-wal`/`-shm`, 100% parameterized `?` queries via `python3 -I -B`, with an atomic `0600` Lua/JSON fallback) stores `dashboards`, LRU-bounded `render_cache` (64 entries / 20 MiB), `facts_cache`, and `dashboard_history` (latest 10 revisions per workspace). `Overview`, the rail (`◆`/`ΔN`), and `ALL OPS` remain snapshot-only during draw via `cache.peek_dashboards()`.
- Inline media supports multiple slots per window (`media.sync` and `media.clear(win, slot)`) across both `board` and `detail` while keeping `media.show` on the `'primary'` slot. `media.lua` recognizes Rex (`TERM_PROGRAM=rex`, `REX_BLOCK`, `REX_SESSION`), Ghostty, and Kitty with `2560×1800>` thumbnails. Generated `ALL OPS` HUD, ontology graph, and AI dashboard HTML render at Retina 2× (within `html-preview`'s pixel and 2 MiB stdin limits) with zero JS, zero external URLs, strict escaping, and `default-src 'none'; style-src 'unsafe-inline'; img-src data:` CSP. Embedded local image data URIs require canonical workspace containment, `O_NOFOLLOW` regular-file checks, PNG/JPEG magic headers, and `<= 1,350 KiB` raw size. `html-preview` resolves in order: `COMPOS_HTML_PREVIEW`, local `support/html-preview`, installed site release, then `${XDG_CACHE_HOME:-~/.cache}/compos.nvim/html-preview`.

- Use `j` and `k` for rows, `[t` and `]t` for views, Tab and Shift+Tab for panes, Enter to open, `gw` for workspaces and `?` for help. Keep actions and help synchronized. Keep ordinary editor buffers and Insert mode free of navigation overrides.
- Filter the current list with `/` and clear with Escape. Match literal text on available title, name, state, project, source, status and notes. Filter changes are local. Counts for the workspace and the number of visible matches can differ.
- Render offline, loading, empty, filtered-empty and error states distinctly. Preserve selection by object identity across refreshes. When a row disappears, choose a valid row or clear details.
- Keep the dashboard read-only outside the composer. Use Neovim display cells for layout and byte offsets for highlights. Treat titles, notes and transcripts as content. Never execute commands embedded in displayed text.

## Data model

| Object | Key | Fields used by the client |
| --- | --- | --- |
| Workspace | Native `grp:` ID | Name, working directory (`dir`), and native `group-home-dir` (`home`) for folderless dashboard fallback |
| Task | Native todo ID, checked against the group | Title, project, state, parent, assignee, goal, status, notes, source, log and dates. Derive flags for dirty files, duplicate IDs and submission evidence. |
| Chat | Group ID and stable `chat:` ID | Title, state, kind, message, parent, children, task link, connector, model and effort. Fetch text and truncation only for the selected conversation. |
| Unsent native chat | Temporary `draft:` identity | Derived from the buffer name until a stable ID is available. Replace it with the acknowledged ID on send. |
| Archive | Group ID and `archive:` filename | Preview only listed files in the group. On explicit resume, verify the log identity and reuse any confirmed live owner. |
| File | Canonical path below the selected root | Display name, directory flag and optional preview. Revalidate before editing. |

Task ownership comes from the native assignee. A related question can carry a separate buffer-local task reference. That reference alone grants no ownership and may be unavailable after restoration. A chat title can change during the first turn. Never use a title or row number as a mutation key.

The board categorizes tasks before filtering. All includes every task in the selected group. Filed questions are also available in Tasks on job boards. The global inbox is independent of the workspace filter.

| Native state | Ordinary task | Application |
| --- | --- | --- |
| `inbox`, `todo`, `doing`, `waiting` | Open, or Tasks on a job board | Pending |
| `blocked` or a stopped agent still assigned to work in progress | Blocked | Blocked |
| `review` | Review | Review |
| `done` | Closed | Applied with recognized evidence, otherwise Closed |
| `cancelled` | Closed | Closed |

Recording a submission writes a note and a confirmation log entry. Scan the log backward for a Neovim or Taskdesk confirmation in the current cycle. A recorded transition from done or cancelled to todo resets the earlier manual confirmation. A preserved note that explicitly records an employer portal confirming receipt can count again once the same task closes, unless the newer status contradicts it. Older records can also carry a submission note or a limited set of affirmative phrases. Check for negative wording before accepting this fallback. Free text can be ambiguous. Review the record if a classification looks wrong.

## Implementation boundaries

| Module under `lua/compos/` | Responsibility |
| --- | --- |
| `init.lua`, `controller.lua` | Session lifecycle, commands from `plugin/`, timer, active workspace, refresh sequencing, selection and draft state |
| `actions.lua`, `prompts.lua`, `help.lua` | Buffer-local actions, confirmation prompts, editable requests and key descriptions |
| `state.lua` | Tab projection, filtering, counts and local navigation storage |
| `layout.lua`, `chatbar.lua`, `view.lua`, `view_text.lua`, `style.lua`, `overview.lua` | Native windows, focus zoom (`z`/`Z`), telemetry winbars, Overview/`ALL OPS`, row and mouse targets, text layout, highlights and status lines |
| `designer.lua`, `cache.lua` | Per-workspace AI Dashboard Designer (`prepare_html`, bounded `{{img:...}}`, Obsidian CSS preamble, incremental delta prompts, link extraction) and SQLite/JSON cache DB (`dashboards`, `render_cache`, `facts_cache`, `dashboard_history`, snapshots & staleness) |
| `intel.lua`, `intel_view.lua`, `research.lua`, `dashboard_view.lua` | Pure deterministic entity/claim/bridge/contradiction index, offline SVG ontology graph renderer, Evidence Matrix, and validated OSINT report schema & drafts |
| `transcript.lua`, `chat_markdown.lua`, `tool_output.lua` | Chat layout, Tree-sitter inline marks and asynchronous jq decoding of expanded results |
| `permissions.lua`, `permission_ui.lua` | Snapshot, review and respond to a single live permission using its exact agent request ID |
| `questions.lua`, `answers.lua` | Question notifications, request matching, response persistence and optional scoped delivery |
| `tasks.lua`, `chats.lua`, `files.lua`, `file_tree.lua`, `file_actions.lua` | Group and todo operations, chat and agent operations, filesystem access and conflict checks |
| `rpc.lua` | Socket selection, request framing, data encoding, deadlines, decoding and cleanup |

The Lua entry points are `setup(opts)`, `open(target, tab)`, `overview(target)`, `design(target)`, `focus(pane)`, `folder(path)`, `inbox()`, `jobs()`, `refresh()`, `close()` and `status()`. The status snapshot exposes navigation, counts, connectivity, busy state and errors for integrations. Keep transient controller tables private. The view consumes snapshots and returns selectable item positions. It performs no RPC.

### Wire contract

The client connects to a trusted local Unix socket. Resolve an explicit `socket` option, then `COMPOS_NVIM_SOCKET`, then the socket under `COMPOS_STATE_DIR`, then the state directory of a nondefault `COMPOS_HOME`, and finally the normal XDG state location for Compos. The client and daemon must see the same filesystem paths.

Use newline-delimited JSON-RPC 2.0 over one connection per request. This example round trip returns the number 42.

```json
{"jsonrpc":"2.0","id":17,"method":"eval","params":{"code":"(base64-encode (json-encode 42))"}}
```

```json
{"jsonrpc":"2.0","id":17,"result":"\"NDI=\""}
```

Compos returns the printed Scheme value. Decode the envelope, validate the reply ID, decode the quoted string, decode Base64 and parse the inner JSON. The `initialize` method returns an ordinary object with daemon name, version and primer. It can identify a daemon but cannot establish that every Scheme package or optional hook is present.

Construct Scheme only from fixed operation templates. Encode every dynamic string with `rpc.str`, including values received from the daemon. Base64 keeps quotes, newlines and Unicode inside data. It supplies no encryption or authentication. Access to this socket permits arbitrary Scheme evaluation. Keep it local and restricted to a trusted user.

### Adapter contracts and upstream dependencies

Asynchronous adapters accept an error-first callback `cb(error, value)`. Success supplies a nil error. Keep the following boundary intact if a transport is replaced.

| Operation | Result and guard | Upstream implementation in `svs/compos` |
| --- | --- | --- |
| `tasks.list`, `tasks.create` | Return real groups or a single resolved group. Serialize registration and seed configuration only for a new group. | `scheme/packages/groups.scm` and `group-config.scm` |
| `tasks.list_tasks`, `create_task`, `update`, `mark_applied` | Return normalized group rows or the saved row. Read all IDs for ambiguity detection. Use the native todo lock and validate group, parent, dirty buffers and expected state on edits. | `scheme/stdlib/todo/todo.scm` |
| `chats.list`, `chats.read` | Return group summaries or one transcript. Resolve a live buffer again for each operation. Restrict archive reads to listed entries. | `scheme/stdlib/agent-fleet/agent-fleet.scm` and `scheme/stdlib/chat-mode/chat-mode.scm` |
| `chats.tool_result` | On explicit expansion, check the chat and group and return one matching saved result. Reject missing and ambiguous IDs. | `agent--tool-block` in `agent-transcript.scm`, `chat-record` in `chat.scm` |
| `chats.send` | Return ID, title, delivery and available runtime metadata. Check group, draft, pending images and blocked state. Use group defaults, skill expansion and native send. | `group-chat-make!` in `groups.scm` and `llm-session-send!` in `scheme/stdlib/agent-session/agent-session.scm` |
| `chats.assign`, `chats.stop` | Resolve an existing owner or assign an open, unassigned task with a group-specific chat and a native `todo--brief`. Request cancellation through `llm-session-cancel!` only for a running or starting runtime. | Native todo, agent and LLM session primitives |
| `files.list`, `files.preview`, `files.edit` | Local synchronous listing and preview. Asynchronous dirty-buffer check before opening a real path. | Neovim libuv and Compos buffer primitives |

The transport lives in `apps/compos_rpc/lib/compos/rpc/server.ex`. Its eval runs against the last active frame. Use explicit group and buffer identities and avoid changing the desktop's selection. Some helpers, including `todo--via-buffer?`, `todo--kept-live` and `group-config--defaults-text`, are internal Scheme functions. Check these when changing the supported Compos version. Routing remains daemon policy. Model and effort are display metadata. There is no persistent client effort setting.

### Where the upstream GUI and this client meet

The reference checkout is [svs/compos](https://github.com/svs/compos). The shipped desktop is a [Tauri shell](https://github.com/svs/compos/blob/e0911db5/desktop/src-tauri/src/main.rs) that points a WebView at the daemon. The actual [Phoenix LiveView](https://github.com/svs/compos/blob/e0911db5/apps/compos_ui/lib/compos/ui/editor_live.ex) attaches a browser frame, subscribes to frame events and handles key, intent, selection and geometry messages. [app.js](https://github.com/svs/compos/blob/e0911db5/apps/compos_ui/priv/static/app.js) translates browser interactions. [editor.css](https://github.com/svs/compos/blob/e0911db5/apps/compos_ui/priv/static/editor.css) draws the editor and app surfaces.

Neovim owns its own windows, keyboard, scrolling and unsent drafts. It uses the [local JSON-RPC server](https://github.com/svs/compos/blob/v0.9.46/apps/compos_rpc/lib/compos/rpc/server.ex) to operate on explicit task and chat identities. Simulating the GUI's keystrokes on the RPC-selected desktop frame would move the user's cursor. Subscribing to that frame's HTML patches would couple the client's layout to the browser. Neither is appropriate for independent workspaces. The Neovim client polls native records and renders them with extmarks. The [optional live client](LIVE.md) uses a separate browser frame for rich app panels, terminals and user-defined Scheme commands. It leaves the native dashboard protocol independent.

### Live client contract

The read-only catalog uses the configured local RPC socket. No package refresh runs while browsing metadata. Explicit live commands start an isolated Playwright context at the local editor URL and address only that frame. Newline-delimited messages carry input and viewport changes in one direction and bounded visual frames or accessible text in the other. A viewport generation invalidates stale clicks and renders on resize or hide. The helper sends one frame at a time, coalesces changes and waits for an acknowledgement. Hiding the tab releases image placements. Closing the tab closes the helper. The native Compos runtime owns command effects, dialogs, and the app's lifecycle.

The example Scheme command is an integration fixture for third-party apps. Registered commands use M-x without an application-specific adapter. Confirm exact selection before invocation and never replay on timeout or reconnect. Test custom, built-in and unknown commands against a disposable daemon with its own home and port.

### Editable-buffer replies

An inline request belongs to a live Neovim selection and an explicit Compos group. Neovim tracks byte positions using extmarks and renders a provisional answer with virtual lines. Only a deliberate insertion or replacement changes the source. A changed quote requires visible review of a selection-only diff before sending a follow-up.

The daemon adapter registers a real group chat through `chat-for!` and reads its streamed assistant text. The desktop inline event path assumes a desktop document and [can answer a question automatically](https://github.com/svs/compos/blob/v0.9.47/scheme/stdlib/chat-mode/chat-mode.scm#L507-L535). This client keeps normal native chat permissions and questions. It checks the workspace root, companion key, chat and turn identity before polling, following up or interrupting. An explicitly dismissed preview detaches locally. A dropped read can be checked again without replaying the send.

### Chat display and result expansion

The chat winbar exposes Summary, Info and Log. Switch locally with the mouse, `[v`, `]v` or `:ComposView`. Store the choice by workspace and chat ID in memory. The default Info view folds consecutive successful tools under the last title. Log exposes all compact call rows. Neither view requests a result until explicit expansion. Summary shows prompts, decisions and stored status blocks. If none exist, use the native saved summary or a labeled latest reply excerpt. Never request a summary model turn or change desktop verbosity.

The bottom bar uses CHAT for a chat and DETAIL for other previews. Show the per-chat model and actual connector first. A configured model is labeled as a default if no session model is reported. Include reasoning effort, directory, committed byte count and Neovim position as space permits. Escape all status-format tokens supplied by the daemon. The byte count uses the snapshot boundary before the live input or the archive text before private records.

Compos stores text, tool input and output, and the user's unsent draft in one buffer. Poll the public `agent-blocks` list and the pending prose offset alongside the input boundary and buffer text. Reject a snapshot when the buffer version changes during the read. Retry up to three times and use the portable conversation if reads keep racing. Preserve saved user text and skip stale ranges that overlap newer messages. Never copy the gaps between blocks. A running tool can append results there. Parallel tool ranges can overlap even when both calls succeeded.

The client receives visible text and bounded tool titles. Adjacent completed calls share a collapsed row. Failed and running calls remain visible. Compos wake messages such as automatic assignment briefs fold separately. Enter or `za` opens or closes a row in the detail pane. For a completed or failed call, fetch the matching result by ID, up to 131,072 characters. Keep the wire record and unsent input out of the response. Check selection and expansion state both after RPC and after jq returns. Drop late replies. No expansion is persisted.

Neovim’s bundled Tree-sitter parser recognizes emphasis, inline code and links before wrapping. Keep fenced code and authored messages literal. Expose ordinary HTTP and HTTPS destinations as native URL marks. Stack Markdown table cells under each row's first column so job titles and fit notes share the width. The installed render-markdown.nvim plugin was tested separately and its padded table layout broke across a 62-column pane. Leave file buffers and the user's Markdown settings alone.

Use jq with a fixed filter and stdin for adjacent MCP objects, escaped text, structured JSON and attachments. No shell interpolation or evaluation of displayed text is allowed. Show up to 8 KiB of decoded output with an omission marker. If jq is unavailable, display a hint in the expanded row. Plain text results remain available.

### Prompt isolation

In 0.9.46 the native desktop helper `agent-send-msg!` builds `agent-editor-context`, which can include selected text from other visible desktop windows. Evaluating it from Neovim would import unrelated text. Instead, free-form sends and assignments use the chat's own `agent-chat-context-once` and `llm-session-send!`. They preserve source attribution, the task wake prefix, fresh-session transcript replay and the native delivery queue. They leave the desktop preamble, pending images and one-shot desktop notes alone. The agent still has the tools, policy and provider configured in Compos. This scope check is not an OS sandbox.

## Asynchronous behavior and recovery

1. Fetch group summaries on connection and manual refresh. After choosing a group, issue todo and chat reads independently. Capture the workspace generation and request sequence. Ignore obsolete results, including a late response after switching away and back.
2. By default, while the dashboard is active, poll lists on the configured refresh interval and read the selected live chat more frequently. The default list interval is 4.5 seconds, with a one-second timer for chat updates and a 15-second request timeout. Avoid overlapping ordinary refreshes and transcript reads. Recheck the group and chat before painting. A hidden tab pauses polling and leaves the agent alone.
3. Keep the most recent rows available on a read error and show the connection state. A partial refresh can contain rows from different moments. Disable writes while offline. Reconnect on subsequent reads or with `r` outside Files and `R` in Files.
4. Permit one client mutation at a time. Confirm consequential actions, revalidate stale targets on the daemon and refresh after acknowledgment. A Scheme evaluation can have side effects before an error. Locks protect specific operations and provide no general rollback.
5. Preserve a draft on failure. On success, clear only the submitted version. A later edit or a newly selected conversation must survive a late acknowledgment.
6. A connection error before dispatch and a lost reply after dispatch have different implications. After dispatch, report an unknown outcome and read back the native record before considering another attempt. Never automatically replay a write. A client timeout does not cancel daemon work.
7. Stop and close the polling timer on detach. Save navigation through a temporary file and rename it under `stdpath('state')`, keyed by a hash of the socket path. Keep transcript bodies, task notes, file previews, composer text and credentials out of this file.

Current limits include a 7,900-byte encoded request, a 16 MiB reply, pages of up to 60 archives and transcript pages of 400 native blocks and up to 48,000 characters. The wire limit includes Scheme and encoding overhead. To fit a long prompt, the adapter stages large Base64 string literals in mode 0600 temporary files and unlinks them on completion, cancellation or timeout. Both processes need access to the same local temporary directory. Abnormal termination may leave temporary files behind. Expressions over 1 MiB are refused before staging. Reference a saved workspace file for longer context. The default client polls snapshots and does synchronous directory scans. The optional [workspace event bridge](WORKSPACE_EVENTS.md) waits for changes, uses per-reader cursors and forces a fresh snapshot on a gap. Large groups, slow filesystems and long replies can increase latency.

## Acceptance criteria

Use disposable groups, synthetic documents and an isolated daemon with a deterministic stub connector for write tests. Record the daemon version, layout dimensions and tests actually run. These scenarios define the release checks, independent of automated test coverage.

| Scenario | Observable result |
| --- | --- |
| Register a directory twice, then reuse its name for another directory | The original ID is stable. The conflicting registration fails without retargeting it. |
| Switch groups during a delayed read, then return | The visible rows, selection and transcript belong to the latest request. An obsolete prompt cannot mutate the new group. |
| Close Neovim during a turn and reopen | The same group and chat are available from Compos. A reply produced while away appears on refresh. Closing sent no interrupt. |
| Change a task in Compos before confirming an edit in Neovim | A stale state transition is rejected. Duplicate IDs, unsaved todo buffers and cross-group parents cannot redirect a write. |
| Complete research, confirm a submission, reopen it and finish a second fit check | The application moves through Closed, Applied, Pending and Closed. Blank evidence leaves it unchanged. An ordinary completed task stays Closed. |
| Add a tracking variant of a closed posting | Creation is refused. Two distinct postings identified by query parameters on another site remain distinct. |
| Assign twice, ask a separate question and inspect linked chats | One assignment brief is sent. The second assignment opens the owner. Asking leaves ownership intact. |
| Open a long agent chat, expand concurrent calls and resize across 96 columns | The reply is visible with tools closed. Only the requested call expands. Focus and selection survive reflow. |
| Inspect a blocked, archived or draft-bearing chat | No pending input or private archive record appears in the transcript. The client refuses an unsafe reply. Desktop focus is preserved. |
| Type during a slow send, then drop the next response | New edits survive. The uncertain operation is reported and never repeated by polling. |
| Edit a normal file, then try a dirty file and an escaping path | The first save changes the intended disk file. The latter two opens are refused. |
| Resize, filter, move through rows and return to an ordinary editor tab | Every view stays reachable by keyboard. Text entry, unrelated windows and existing editor mappings survive. |
| Feed malformed, mismatched, fragmented or oversized RPC replies | Each request completes once. A valid fragmented response decodes. Invalid responses produce errors and free the pipe and timer. |

## Proposed path to richer clients

The operations below are proposed interfaces. Compos v0.9.46 does not expose them as JSON-RPC methods. Keep the existing adapter working until a negotiated capability replaces each operation.

1. **Publish a versioned Scheme facade.** Put workspace, todo, chat and agent policy behind named functions. Let Elixir handle transport, framing and subscriptions. Advertise protocol version, supported operations, maximum frame size and optional capabilities during initialization. A client can disable only unsupported actions.
2. **Make a consistent read model.** Return a workspace snapshot with a revision, task summaries, agent relationships and artifact references. Page full transcripts and archives by opaque cursor. Each event should carry a workspace ID, sequence, object ID, revision and change kind. Fetch the initial snapshot, subscribe after its sequence and resnapshot after a gap, expired cursor or daemon restart.
3. **Make writes recoverable.** Give every mutation a client-generated operation ID and expected object revision. Store its outcome alongside the change. Return the existing result for a repeated operation ID with the same payload. Reject reuse with different input. Allow a client to query an uncertain outcome before it retries. Surface conflicts with the current record and preserve the user's draft.
4. **Track artifacts and submissions explicitly.** Link a file revision to the task, chat and turn that produced it. Include relative path, media type, content hash and base revision. A richer client can show a diff before applying edits and reject conflicting saves. Record submission evidence and revocation as explicit events so reopening a task never reuses stale evidence.
5. **Add richer surfaces behind capabilities.** A desktop or web client could render document previews, permission cards and structured questions from the same records. Bind responses to a pending request ID and reject expired or already answered requests. Keep navigation local to each client. Remote access would require an authenticated, authorized service with a restricted operation set. Never forward the raw eval socket to a browser.

### Candidate operations for the versioned protocol

| Proposed operation | Input | Output or failure mode |
| --- | --- | --- |
| `workspace.snapshot` | Workspace ID, optional cursor | Revision, event sequence, rows and next cursor. All pages refer to the same revision. |
| `workspace.subscribe` | Workspace ID, last consumed sequence | Ordered events or a reset request when history has expired |
| `chat.page` | Workspace ID, chat ID, cursor and size | Typed turns, tool events, attachment references and an earlier cursor. Exclude private runtime records and unsent input. |
| `task.update`, `task.assign`, `chat.send` | Workspace ID, operation ID, target, expected revision and payload | Committed revision and resulting IDs, or a conflict with the current revision |
| `operation.get` | Workspace ID and operation ID | Pending, committed, rejected or unknown. An expired record must remain distinguishable from a rejected write. |
| `artifact.diff`, `artifact.apply` | Workspace ID, artifact ID, base hash and proposed revision. Apply also requires an operation ID. | Preview or committed content hash. A mismatched base requires rereading the file. |

For example, a client reads a snapshot through sequence 120. It receives events 121 and 122, disconnects and asks to resume after 122. A replay of 122 is harmless. Receiving 124 first means the client missed an update. It must recover 123 or fetch another snapshot before presenting the workspace as current. Events can acknowledge a changed task while its agent continues working.

For each migration, run the same workspace, assignment, evidence, conflict and reconnection scenarios against the old and new adapters. A richer presentation should preserve the native IDs and allow switching clients without copying a project or starting another agent.

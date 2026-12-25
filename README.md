# compos.nvim

A native Neovim workspace for the [Compos daemon](https://github.com/svs/compos). Open a folder, move between tasks and agent conversations, and edit the files they produce in your regular Neovim buffers. Close the dashboard while an agent works, then return to its chat.

![A project rail, job queue and linked chat in the Neovim dashboard](docs/board.png)

*Terminal capture from an isolated Compos session with example jobs and scripted agents.*

## Install with lazy.nvim

Start the [Compos daemon](https://github.com/svs/compos) on the same machine. The client needs Neovim and access to its local socket. Tested on macOS with Neovim 0.12.2 and Compos 0.9.47.

Add this file to your lazy.nvim plugin specs, for example as `lua/plugins/compos.lua`.

```lua
return {
  'pscyk/compos.nvim',
  version = '^0.4.0',
  opts = {},
}
```

Run `:Lazy sync`, then `:ComposFolder` in an existing directory. Press **?** for your current keys, or read `:help compos.nvim`. Use **gO** for Overview. If the project has no dashboard, **gD** opens a draft you can edit before sending.

With [package discovery](https://lazy.folke.io/packages) enabled, the bundled [lazy.lua](lazy.lua) registers the Compos commands. The first Compos command loads the client. A bare `'pscyk/compos.nvim'` spec follows the repository branch. If package discovery is disabled, set `lazy = false` alongside `opts = {}`. Choose one installation method. The [local installer](#local-installation) already makes Compos available to Neovim.

### Configuration

Use only the options you need in `opts`. The following example opens a particular workspace on first use, waits five seconds between board refreshes and changes two Markdown shortcuts.

```lua
opts = {
  default_workspace = 'Lab',
  refresh_ms = 5000,
  calendar = { days = 14 },
  markdown = {
    keys = { ask = '<leader>aq', peek = false },
  },
},
```

Set your leader before lazy.nvim starts. In this example, `<leader>aq` followed by **ip** quotes a paragraph, and the Markdown preview leaves **K** free. The footer, action menu and **?** use your settings. Set `markdown.keys = false` to disable all extra Markdown mappings. **Enter** still opens review actions on a pending edit.

See [the full option and key list](doc/compos.nvim.txt) or `:help compos-options` for the socket path, workspaces, question alerts, timing, calendar, inline images and individual bindings. Partial calendar settings retain the other defaults. An invalid option reports its name during setup. To configure without a plugin manager, pass the same table to `require('compos').setup()` before opening a dashboard.

### Optional integrations

- [Snacks](https://github.com/folke/snacks.nvim) adds file management and an explorer. [render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim) decorates file previews. Both use your existing configuration.
- On macOS, add `build = 'sh scripts/build-html.sh'` to the plugin spec to compile the WebKit preview. It uses local Swift developer tools and skips the build when unavailable.
- Run `:checkhealth compos` after opening the plugin to inspect the daemon and optional tools. Model providers, credentials, routing and agents belong to Compos.

## Start here

Use `:ComposFolder` to connect the current directory or `:Compos` to resume your last workspace. `:ComposJobs` opens the configured jobs board. The dashboard gets its own tab. All shortcuts are local to the dashboard.

1. Choose a row with **j/k**. Use **[t** and **]t** for views and **Tab** to change panes. Press **?** at any time for the full key list.
2. **c** creates a task. **N** appends a note. **m** offers to start its agent or open an existing assignment. This can run tools and use your configured model.
3. Open **Agents**, select a conversation and press **i** to reply. **C** starts a new chat draft. Enter adds lines in Insert mode. **Ctrl+s** sends, as does **Enter** in Normal mode. Use **Esc**, then **q**, to hide a draft.
4. In **Files**, press **Enter** to browse or edit. Save with **:w** and use **:q** to return to the board. Press **g** then **Tab** to switch back while keeping the file open. **r** renames a file, **d** asks before deleting it and **R** refreshes the list. **E** opens Snacks Explorer.
5. Press **q** from the board to close it. Compos owns running tasks, chats and agents. Unsent drafts live only in this Neovim process.

The strip above the board shows nearby workspaces. Click a name or press **[w** / **]w** to switch. **gw** or the **more** count opens the full list. Your view, selected row, focused pane and zoom follow each workspace. **[t** / **]t** still change views inside it.

The board adapts to terminal width. In a narrow terminal use **Enter** to show details and **o** to open another folder. Set `workspace_tabs = false` to hide the strip and keep the shortcuts.

## Compos apps and packages

Use `:Compos` for the workspace dashboard and `:ComposApps` to browse Scheme apps. Each app pane is a Neovim split. Run `:ComposApp events` to inspect incoming events, `:ComposPick packages` for a read-only local package search or `:ComposPackages` to open the package manager. The manager can fetch updates.

![Sample incident list, request diagram and hourly chart in three Neovim splits](docs/native-operations.png)

**Try `:ComposDemo`** with four synthetic incidents. Press `]r` to move to the next record. Use `Ctrl-W l` to focus the middle split, `]a` to select a button and **Enter** to activate it. Press `g.` for app actions. Vim keeps its usual motions, search and macro keys.

**Try `:ComposDemo notes`** to see a local photo and two links alongside a writable [field note](examples/field-notes/). In the note, use `gg0ciwAzure<Esc>`, undo with `u` and write with `:w`.

Generated views are read-only. In writable buffers, edit normally and use `:w` to save through Compos. Close a split with `:q`, restore the app panes with `:ComposRefresh` or leave the app with `:ComposLiveClose`. See [app keys, custom Scheme and rendering limits](docs/LIVE.md).

## Visual workspaces

![A Phuket itinerary beside four photos, map links, local notes and the workspace agent](docs/explore-phuket.png)

*Replay of an isolated Neovim session using its captured text cells and Kitty image placements. The chat is scripted. [Photo credits](examples/phuket/README.md#photographs).*

Press **gV** or run `:ComposExplore`. Pick an entry with **j/k** in the left index. The center shows a gallery, notes and links. The workspace chat stays on the right. Use **[f** and **]f** to switch photos and **gx** to open a map, Wikipedia article or linked note. In a narrow split **Backspace** brings back the index.

Try `:ComposExplore Plan three days in Phuket with local photos, map pins and Wikipedia links`. Check the draft and press **Ctrl-S** to send. Your agent writes `Dashboard/explore.md` and saves images in the workspace. Press **i** on an entry to draft changes to that item. You can edit the Markdown yourself with **e**.

[Open the editable sample](examples/phuket) · [Author a collection](docs/EXPLORE.md) · [Image requirements](docs/MEDIA.md)

## Ask from an editable file

Try **g!ip** on a paragraph in a workspace file opened from Files. Type a question and press **Ctrl-S**. A reply streams beneath the paragraph while you keep editing. From a regular Neovim buffer you can also run `:ComposInline`.

Press **g.** for actions. Use `:ComposReply follow` to continue in the same chat or `:ComposReply chat` to open it in Agents. A change to the quoted text brings up a diff before a follow-up. **Insert** and **Replace** make one undoable edit. The file stays unsaved until you write it.

See [inline replies](docs/INLINE.md) or `:help compos-inline` for Visual selections, custom shortcuts, copying code blocks and cancellation.

## Optional workspace events

For large workspaces you can enable a [resumable local event bridge](docs/WORKSPACE_EVENTS.md). A change wakes the dashboard through a bounded socket reply. Reconnecting catches up or reads a new snapshot without repeating an action. The original refresh loop remains available when the bridge is absent. Use `:checkhealth compos` to check which mode is active.

## The global inbox

Run `:ComposInbox` or `compos-nvim --inbox`. From a dashboard, **gb** focuses the inbox and **gB** shows blocked tasks in the current workspace. The inbox appears below the workspace rail on wide screens and below the board in smaller windows. **j/k** selects a request, **Enter** opens its original workspace and **Backspace** returns to the board. **q** hides the pane without resolving anything.

The top count covers all workspaces. It includes questions, live requests, permissions and tasks explicitly handed over for review. The technical section lists ordinary blockers and stopped agents with unfinished assignments. These do not increase the personal request count.

- **Answer** opens the exact question. Press **i** to answer it and **Ctrl+s** to review the reply.
- **Permission** opens the verified one-time permission card. Review the action, then press **Ctrl+y** to allow it once, **Ctrl+n** to deny it or **Esc** to leave it pending.
- **Live chat** opens the original conversation and its verified choices. Pick an answer, type your own, or cancel to leave it pending. See [live questions](docs/LIVE_QUESTIONS.md).
- **Review** shows the reason and next step. Mark a job applied with **d** only once you have confirmation.

### Mac alerts while Neovim is closed

With Compos running, the optional menu bar indicator displays a quiet nine-second banner for new or changed requests. Its count stays until the requests are resolved. Click the tray icon to reopen the banner. A batch you have not dismissed appears once more when the display wakes. The Mac receives counts and a revision hash, with no names, application fields or prompt text.

Run `./scripts/install-alerts.sh` with the macOS command line tools installed. Then add `(load "inbox/alerts.scm")` after the packages in `~/.compos/init.scm` and load that file in Compos. The helper starts when there is an outstanding request and exits when the count reaches zero. It uses the same task and question data as the pane. It installs no background service.

## Command cockpit & AI dashboards

Run `:Compos` (or `:ComposOverview`) to open a workspace's **Overview** tab, or `:ComposOverview all` (or **gA**) for the **ALL OPS** global command view.

Press **gD** for the Dashboard Designer. It drafts a request to create or update `Dashboard/dashboard.md`. Overview reloads saved changes automatically. **P** switches to an optional HTML dashboard when available.

### [Act on a Markdown record](docs/MARKDOWN.md)

Move to a table row or a checklist item in Overview, or press **Tab** on a Markdown file in Files. Press **g.** for actions at the cursor.

- **K** shows evidence and live task or agent status. **g+** creates or visits a linked Compos task. **gm** opens its agent or offers to start one after confirmation.
- **g!ip** opens a draft about a paragraph. **V**, **j**, **g!** quotes two rows. Review the text and destination before sending.
- **Enter** checks an item or stages a table cell edit. **ga** applies the proposed edit and **gX** discards it. **u** undoes a local Markdown change.

![Inspecting an experiment and its linked agent in a synthetic Neovim workspace](docs/markdown-peek.png)

### More dashboard controls

- **Local SQLite cache & freshness:** `stdpath('state')/compos.nvim/dashboard-cache.sqlite` (mode `0600`, WAL mode, parameterized queries, atomic JSON fallback) caches workspace fingerprints, rendered Retina PNGs (0ms instant tab/restart hits, LRU-bounded), extracted facts, and bounded revision history. **Overview**, the workspace rail (`◆` / `ΔN`), and **ALL OPS** (`FRESH` / `STALE·N` / `AI DASH`) show freshness at a glance, and **gD** sends an **incremental delta brief** so updates touch only what changed.
- **Focus zoom:** Press **z** (or **Ctrl+W z** / `:ComposFocus [pane]`) to maximize the current pane with live telemetry pills in the winbar (**1–4** swap maximized panes while zoomed; **z** restores). Press **Z** for split-focus (`board` + `detail` side by side).
- **Persistent chat:** Press **gp** to pin or unpin the active workspace chat in the right pane across all tabs, and **[a** / **]a** to cycle workspace chats.
- **Ontology Graph & Matrix:** Press **gG** to open the **Graph** tab (Retina 2× curved-edge SVG link-analysis graph mining orgs, domains, agents, `companion`/`linked` artifacts, blockers, reports, and claims — or a 2D Unicode fallback — plus 2-hop inspector, entity directory, cross-surface bridges, and Evidence Matrix with inline quote diffs on **Enter**).
- **Rex & preview:** `media.lua` auto-detects Rex (`TERM_PROGRAM=rex`, `REX_BLOCK`, `REX_SESSION`), Ghostty, and Kitty with up to `2560×1800` Kitty snapshots. `./scripts/preview.sh` auto-compiles and caches `html-preview` under `${XDG_CACHE_HOME:-~/.cache}/compos.nvim/html-preview` and launches straight into `:ComposOverview`.
- **OSINT actions:** **[f** / **]f** cycles figures, **P** pins or unpins the active figure on Research/pre-design Overview (and toggles visual/text mode on designed AI dashboards, HTML, and PDF previews), **K** opens a floating entity or claim mini-dossier, **X** drafts a red-team counter-evidence brief, and **G** drafts a target OSINT dossier brief (while keeping **G** scroll-to-bottom inside a docked chat transcript).

## Research and meeting preparation

Run `:ComposResearch` for reports with figures, findings and sources. **D** drafts a new research brief and **gx** opens sources. Run `:ComposMeetings` for the agenda or `:ComposPeople` for profile lookup. **p** searches a public name and optional organization using Exa after confirmation. **A** accepts an exact public URL. **s** reviews a link before saving it. **i** drafts a brief for the selected row.

See [workspace setup and key bindings](docs/WORKSPACES.md), [Calendar](docs/CALENDAR.md), [public profile lookup](docs/PEOPLE.md) and [inline images](docs/MEDIA.md). Use `:checkhealth compos` to verify the installed providers.

## Managing workspace files

If another editor changes a file while you work, use `:ComposConflict` in that buffer to check both versions. `:ComposConflict diff` opens a read-only comparison. You control when to reload a clean file or merge and save your changes.

The Files board shows folders and files together. Branch guides connect children to their parents. Open folders stay expanded through refreshes. In Git workspaces, changed entries show status icons.

The board uses your existing [Snacks](https://github.com/folke/snacks.nvim) installation for file management. Enable its `picker`, `explorer` and `input` modules. Browsing, previewing and editing with **Enter** work without Snacks.

- **Enter** toggles a folder, opens an editable file in a new tab or focuses a PDF preview. **l** expands, descends or opens. **h** collapses or jumps to the parent. **H** toggles hidden entries.
- Use **/** to filter visible names while keeping their parents in view. Press **Esc** to clear the filter.
- Press **r** on a file, edit the name and press **Enter**. The file stays in the same folder. Existing destinations and unsaved changes in either editor block the operation.
- Press **d** and explicitly select **Yes** to delete. Snacks uses the system Trash when configured and available. Otherwise deletion is permanent.
- Press **E** on the board to open the full Snacks Explorer at the workspace root. Use it for folders and other native actions. **q** closes the popup and refreshes the board. **Enter** on a file opens it in a separate tab.

Outside the file tree, **h** and **l** move the cursor. Detail supports counts like **3l**. Press **[t** or **]t** to switch views, or use **1–9** on the board and workspace rail. **r** still refreshes other views.

### Reading files without leaving the board

Select a file to preview it. **Tab** moves into the preview, including on narrow screens. **q** returns to the board. Open an editable file with **Enter** and use `:q` to return after saving.

| File | Preview | Controls |
| --- | --- | --- |
| Markdown | Headings, lists, links, code and tables using [render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim) when installed. Long lines wrap. | Scroll with normal Neovim motions. |
| HTML | A static rendering on macOS, with inline styles and embedded data images. | **P** switches to highlighted source and back. **gx** opens the original in your browser. |
| PDF | One page at a time. Direct graphics terminals show the layout. Text terminals start with extracted text when available. | **P** switches between page and text when both are available. **gx** opens the original in your PDF viewer. |

For HTML and PDF use **]p** for the next page or **[p** for the previous one, from the board or preview. A count such as **3]p** skips ahead. Static HTML previews leave scripts, external stylesheets and linked resources disabled. Use **gx** when you need the interactive page.

See [preview dependencies and limits](docs/MEDIA.md) and run `:checkhealth compos` to check the active installation.

## Reading an agent chat

Open **Agents** and press **Enter** on a conversation. The pinned header shows the chat name, turn count, state and a clickable view selector. Use **[v** and **]v** to cycle views or run `:ComposView summary`, `:ComposView info` or `:ComposView log`. Each chat keeps its own selection for this Neovim session. Desktop Compos stays independent.

| View | What appears |
| --- | --- |
| Summary | Prompts, saved summaries and pending questions. A labeled reply excerpt appears when no saved summary exists. Switching views never calls a model. |
| Info | The default transcript, with consecutive successful calls folded under the latest title. |
| Log | Each individual call and its timing, with results still collapsed until opened. |

The **CHAT** status line shows the model, effort and connector. If the agent reports no model, the configured default is labeled explicitly. Wider panes also show the chat directory, committed size, cursor location and progress. Task and file previews retain their **DETAIL** label.

Running and failed calls stay visible. Use **Enter** or **za** on a chevron to show or hide its contents. Expand a group, move down to a call and expand again to inspect that result. Use **G** to follow new replies and **Backspace** to return to the board.

The client uses Neovim’s Tree-sitter Markdown parser, highlights and native links. Place the cursor on a linked role and press **gx** to open the posting. Wide tables stack vertically in the chat pane. JSON results use **jq** on demand. Run `:checkhealth compos` to check both dependencies. Without jq, chat and tool summaries still work. Expanded output is a preview of up to 8 KiB. Large encoded values, binary content and media are omitted.

### Reviewing a permission

Select the requesting chat in **Agents**. When **PERMISSION REQUEST** appears, press **Ctrl+C** in Normal mode. The popup shows the workspace, agent and the action title supplied by Compos. **Ctrl+Y** allows that request once, **Ctrl+N** denies it, and **Esc** leaves it pending. No always-allow action is available. If the title does not identify what you want to allow, cancel and check the operation before approving it.

These shortcuts apply only inside the dashboard. An expired request stays denied. If a new request replaces the one you were reviewing, open the new card explicitly. A filed question uses **i** to answer.

### Answering questions

When **LIVE QUESTION** appears, press **i** in the requesting chat or **Enter** on its inbox entry. The picker starts on Cancel. Choose an exact answer to send it or select **Type an answer…** for your own text. If the original question has changed, open the updated card before answering. A live answer resumes the pending call. It grants no permission to use a tool.

The following steps apply to questions saved as tasks.

The global inbox uses Compos’s native open questions and permission records. New and reopened questions appear on the next dashboard refresh. The client leaves your cursor where it is.

1. Select a question in **Tasks** or the chat displaying it in **Agents**. Press **i**. The composer should say **ANSWER**. When several questions share one chat, select the individual task for the exact question you want.
2. Type your answer. **Ctrl+s** or Normal-mode **Enter** opens the review menu.
3. **Save answer only** records the response and leaves the agent idle. **Save and resume** sends it to the named agent so it can continue working. Check that name before choosing it. Escape cancels review and keeps your draft.

If the question changed or closed while you were typing, the client keeps your text and refuses to submit it. A missing, busy or ambiguous agent can prevent resumption. If delivery is unconfirmed, check the task before retrying.

Without the Mac indicator, the dashboard uses [nvim-notify](https://github.com/rcarriga/nvim-notify) or Neovim’s built-in notification on the next visible refresh. To opt out of Neovim popups, set `question_notifications = false` in `require('compos').setup`. Set `inbox = false` to open the pane only on demand. These settings do not change the Mac indicator.

## Job applications

**f applies and submits.** Open `:ComposJobs` and select one posting in Pending, Blocked or Review. Press **f** on its board row or run `:ComposApply` there. The owning agent fills the form and can submit that application once after verification, without a second review prompt. Sending exactly `apply`, `apply now`, `/apply`, `submit` or `submit now` as a message on the job or its linked conversation also requests direct application.

- **F** prepares an editable draft-only request. **a** saves a public HTTPS link and **s** drafts a job search. Research, ordinary assignments, questions and refreshes never start an application.
- If an answer or access is missing, open `:ComposInbox`. An already attempted application needs receipt verification. Never retry it based only on a timeout or an unchanged form.
- Direct submission needs the signed-in Firefox bridge, the private background-forms controls with one-use submission support and the matching [Compos dispatcher](lua/compos/support/direct-apply.scm) loaded after those controls. Without these, keep using **F**. Outside the configured jobs workspace **f** remains a draft action. The bundled dispatcher checks **Job Applications** independently. Renaming the board in Neovim cannot authorize a new submission target.

The driver supports recognized Greenhouse, Lever and Ashby job forms. It verifies the source, original worker, inactive tab, document, selected values and files before clicking. A changed field or challenge blocks the action. A lost response or redirect without a verified receipt stays under **Verify receipt**.

**Pending** is the work queue. **Blocked** shows the reason an agent stopped and what would unblock it. **Review** distinguishes a draft you should check from a submission whose receipt is uncertain. **Applied** requires submission evidence. A completed fit check without a receipt goes to **Closed**. Use **u** to reopen a role or cancel a skipped one.

**m** opens an existing agent. **i** prepares a reply to the original owner. Opening a stopped chat leaves it stopped until you send. A reassignment invalidates the old route and preserves its draft. A job with an uncertain submission cannot start another form from **f**. Check the original receipt before taking any further action.

## Local installation

For the standalone `compos-nvim` launcher, use this method instead of installing the plugin with lazy.nvim. Run these commands from a clean checkout with Python 3, Neovim and Git installed.

```sh
./scripts/install-local.sh
compos-nvim --jobs
compos-nvim .
compos-nvim 'Reading list'
```

On macOS the installer builds the WebKit helper when the developer tools are available. The script puts a copy under `~/.local/share/compos.nvim/releases`, updates the `current` symlink and links the plugin and help into Neovim's site directory. It installs the launcher in `~/.local/bin`. Existing unmanaged entries are left alone. Start a new Neovim process after upgrading. The script respects `XDG_DATA_HOME`, `NVIM_APPNAME` and `COMPOS_NVIM_BIN`.

### Lualine

Compos provides a status line for each pane. To prevent Lualine from replacing the labels and shortcut hints on its own timer, add the three filetypes to the existing `options.disabled_filetypes.statusline` list in your Lualine configuration.

```lua
disabled_filetypes = { statusline = { 'compos', 'compos-input', 'compos-live' } },
```

This leaves Lualine active for regular files. The setting belongs to Lualine and requires no extra plugin.

## Commands

| Command | Result |
| --- | --- |
| `:Compos` or `:Compos Reading list` | Resume the dashboard or choose a named workspace |
| `:ComposOverview [all\|workspace]` | Open the Overview dashboard or **ALL OPS** global command view |
| `:ComposPick [apps\|packages\|commands] [filter]` | Search the daemon's catalog |
| `:ComposApp [command]` | Return to the app tab or run an exact M-x command |
| `:ComposApps` or `:ComposPackages` | Browse the app registry or manage packages |
| `:ComposDemo [notes]` | Open the incident dashboard or a photo beside an editable note |
| `:ComposAction` or `:ComposKey {key}` | Choose a pane action or explicitly send an app key |
| `:ComposPrompt` | Answer a pending app prompt |
| `:ComposAppDiff` | Compare the editable buffer with its daemon copy |
| `:ComposAppReload[!]` | Reload the current app buffer. Adding `!` discards local edits |
| `:ComposLiveClose` | Close the app and release its frame |
| `:ComposExplore [brief]` | Browse a visual collection or draft a request for the workspace agent |
| `:[range]ComposInline [question]` | Ask about unsaved text in an editable buffer |
| `:ComposReply [action]` | Continue the thread or act on an inline answer |
| `:ComposDesign [workspace]` | Open or incrementally update the AI Dashboard Designer brief |
| `:ComposFocus [rail\|inbox\|board\|detail\|pair\|off]` | Toggle pane maximization or split-focus zoom |
| `:ComposArchives [first\|next\|prev]` | Browse the workspace’s archived chats |
| `:ComposOlder` and `:ComposLatest` | Read earlier messages or return to the newest page |
| `:ComposResume` | Restore the selected archive or return to its original live chat |
| `:ComposInbox` | Inspect requests across workspaces |
| `:ComposJobs` | Open the applications queue |
| `:ComposApply` | Request one verified application for the selected job |
| `:ComposResearch [workspace]` | Open research reports |
| `:ComposMeetings` and `:ComposPeople` | Open the agenda or profile research |
| `:ComposCalendarConnect` and `:ComposGoogleConnect` | Choose and authorize an available calendar connection |
| `:ComposFolder [directory]` | Reuse the group for a folder or prompt for a name |
| `:ComposView summary\|info\|log` | Set the active transcript view |
| `:ComposModel [model\|preset]` | Switch model, reasoning effort, backend or saved preset for the active chat (`M`) |
| `:ComposRefresh` | Refresh the active dashboard or restore the app panes |
| `:ComposClose` | Close just this dashboard |
| `:checkhealth compos` | Verify daemon capabilities and optional skill discovery |

The default socket follows the Compos state directory. Set `COMPOS_NVIM_SOCKET` or `opts.socket` for another local instance. The option takes precedence.

## What stays in Compos

The plugin uses your daemon's existing connectors. If you have a custom routing policy, you can expose a Scheme function named `compos-nvim-route-draft!` with arguments `(buffer text)` in your private Compos configuration. It runs before ordinary sends and new assignments. New chats with an explicit model selection and task replies to an existing owner skip this hook. A router should leave active chats alone.

- The daemon owns connectors, presets and permissions. Use **`M`** / `:ComposModel` to switch an idle live chat's model, effort, backend or saved preset, and **`x`** to interrupt a running turn. Use desktop Compos for unverified prompts and permission options beyond a single request.
- Use `:ComposArchives first` and `:ComposArchives next` to browse saved chats. `:ComposOlder` reads earlier messages and `:ComposLatest` returns to live output. Only `:ComposResume` restores an archive with a verifiable identity. It sends no request to a model. See [chat history](docs/ARCHIVES.md).
- Files are local to the workspace. Files opened through Compos check for changes on disk and unsaved edits in the daemon. Run `:ComposConflict diff` to compare, or `:ComposConflict reload` when both editors are clean. See [concurrent edits](docs/CONFLICTS.md) for the merge workflow and offline limits.
- Use only your own trusted local Compos socket. Its Scheme evaluation API has the authority of your editor. The client does not open a network listener.

See [the specification](docs/SPEC.md) for state, interactions and protocol details. [The handoff](docs/HANDOFF.md) covers testing, deployment, known limits and future work.

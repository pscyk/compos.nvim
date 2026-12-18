# compos.nvim

A native Neovim workspace for the [Compos daemon](https://github.com/svs/compos). Open a folder, move between tasks and agent conversations, and edit the files they produce in your regular Neovim buffers. Close the dashboard while an agent works, then return to its chat.

![A project rail, job queue and linked chat in the Neovim dashboard](docs/board.png)

*Terminal capture from an isolated Compos session with example jobs and scripted agents.*

## Start here

Run `:ComposJobs` to open **Job Applications**, or `:ComposFolder` to connect the current directory to a workspace. `:Compos` returns to your last workspace. The dashboard gets its own tab. All shortcuts are local to the dashboard.

1. Choose a row with **j/k**. Use **[t** and **]t** for views and **Tab** to change panes. Press **?** at any time for the full key list.
2. **c** creates a task. **N** appends a note. **m** offers to start its agent or open an existing assignment. This can run tools and use your configured model.
3. Open **Agents**, select a conversation and press **i** to reply. **C** starts a new chat draft. Enter adds lines in Insert mode. **Ctrl+s** sends, as does **Enter** in Normal mode. Use **Esc**, then **q**, to hide a draft.
4. In **Files**, press **Enter** to browse or edit. Save with **:w** and use **:q** to return to the board. Press **g** then **Tab** to switch back while keeping the file open. **r** renames a file, **d** asks before deleting it and **R** refreshes the list. **E** opens Snacks Explorer.
5. Press **q** from the board to close it. Compos owns running tasks, chats and agents. Unsent drafts live only in this Neovim process.

The board adapts to terminal width. In a narrow terminal use **Projects** or **gw** for workspace selection and **Enter** to show details. Use **o** to open another folder.

## Research and meeting preparation

Run `:ComposResearch` for reports with figures, findings and sources. **D** drafts a new research brief and **gx** opens sources. Run `:ComposMeetings` for the agenda or `:ComposPeople` for profile lookup. **p** searches a public name and optional organization using Exa after confirmation. **A** accepts an exact public URL. **s** reviews a link before saving it. **i** drafts a brief for the selected row.

See [workspace setup and key bindings](docs/WORKSPACES.md), [Calendar](docs/CALENDAR.md), [public profile lookup](docs/PEOPLE.md) and [inline images](docs/MEDIA.md). Use `:checkhealth compos` to verify the installed providers.

## Managing workspace files

The Files board shows folders and files together. Branch guides connect children to their parents. Open folders stay expanded through refreshes. In Git workspaces, changed entries show status icons.

The board uses your existing [Snacks](https://github.com/folke/snacks.nvim) installation for file management. Enable its `picker`, `explorer` and `input` modules. Browsing, previewing and editing with **Enter** work without Snacks.

- **Enter** toggles a folder or opens a file. **l** expands, descends or opens. **h** collapses or jumps to the parent. **H** toggles hidden entries.
- Use **/** to filter visible names while keeping their parents in view. Press **Esc** to clear the filter.
- Press **r** on a file, edit the name and press **Enter**. The file stays in the same folder. Existing destinations and unsaved changes in either editor block the operation.
- Press **d** and explicitly select **Yes** to delete. Snacks uses the system Trash when configured and available. Otherwise deletion is permanent.
- Press **E** on the board to open the full Snacks Explorer at the workspace root. Use it for folders and other native actions. **q** closes the popup and refreshes the board. **Enter** on a file opens it in a separate tab.

Outside the file tree, **h** and **l** move the cursor. Detail supports counts like **3l**. Press **[t** or **]t** to switch views, or use **1–9** on the board and workspace rail. **r** still refreshes other views.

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

When you open a workspace, Compos shows pending task questions in a single notification. New and reopened questions appear on the next dashboard refresh. The client groups them by task and leaves your cursor where it is.

1. Select a question in **Tasks** or the chat displaying it in **Agents**. Press **i**. The composer should say **ANSWER**. When several questions share one chat, select the individual task for the exact question you want.
2. Type your answer. **Ctrl+s** or Normal-mode **Enter** opens the review menu.
3. **Save answer only** records the response and leaves the agent idle. **Save and resume** sends it to the named agent so it can continue working. Check that name before choosing it. Escape cancels review and keeps your draft.

If the question changed or closed while you were typing, the client keeps your text and refuses to submit it. A missing, busy or ambiguous agent can prevent resumption. If delivery is unconfirmed, check the task before retrying.

If [nvim-notify](https://github.com/rcarriga/nvim-notify) is available, the popup lasts eight seconds. Otherwise Neovim displays a short notice. To opt out, set `question_notifications = false` in `require('compos').setup`.

## Job applications

**a** saves a public HTTPS job link as a native task. **s** prepares a search request. **f** prepares a Firefox form-filling request for a selected job. The requests are editable drafts until you send them. The agent needs the relevant browser integration and the optional `background-forms` skill in Compos. The plugin itself sends no application.

The **Review** view includes completed research with no submission evidence. After you have submitted, use **d** and enter a receipt reference or personal confirmation to record the application. Use **u** to cancel a skipped role. Existing Compos clients can categorize historical records differently.

## Installation

Tested with Neovim 0.12.2 and Compos 0.9.46 on macOS. The plugin uses built-in Neovim Lua APIs and a local Unix socket. Start Compos as usual. Use one installation method.

**Lazy.nvim** can load the plugin from a checkout, or from this repository if you have access.

```lua
return {
  'pscyk/compos.nvim',
  cmd = { 'Compos', 'ComposJobs', 'ComposFolder', 'ComposView', 'ComposRefresh', 'ComposClose' },
  opts = {},
}
```

**Local install** from a clean checkout with Python 3 and Git available:

```sh
./scripts/install-local.sh
compos-nvim --jobs
compos-nvim .
compos-nvim 'Reading list'
```

The script puts a copy under `~/.local/share/compos.nvim/releases`, updates the `current` symlink and links the plugin into Neovim's site directory. It installs the launcher in `~/.local/bin`. Existing unmanaged entries are left alone. Start a new Neovim process after upgrading. The script respects `XDG_DATA_HOME`, `NVIM_APPNAME` and `COMPOS_NVIM_BIN`.

### Lualine

Compos provides a status line for each pane. To prevent Lualine from replacing the labels and shortcut hints on its own timer, add both filetypes to the existing `options.disabled_filetypes.statusline` list in your Lualine configuration.

```lua
disabled_filetypes = { statusline = { 'compos', 'compos-input' } },
```

This leaves Lualine active for regular files. The setting belongs to Lualine and requires no extra plugin.

## Commands

| Command | Result |
| --- | --- |
| `:Compos` or `:Compos Reading list` | Resume the dashboard or choose a named workspace |
| `:ComposJobs` | Open the applications queue |
| `:ComposFolder [directory]` | Reuse the group for a folder or prompt for a name |
| `:ComposView summary\|info\|log` | Set the active transcript view |
| `:ComposRefresh` | Fetch the current workspace and records |
| `:ComposClose` | Close just this dashboard |
| `:checkhealth compos` | Verify daemon capabilities and optional skill discovery |

The default socket follows the Compos state directory. Set `COMPOS_NVIM_SOCKET` for a different local instance. In a plugin manager, or before opening a dashboard, customize only the options you need.

```lua
require('compos').setup({
  default_workspace = 'Job Applications',
  refresh_ms = 4500,
  chat_ms = 1000,
  timeout_ms = 15000,
})
```

## What stays in Compos

- The daemon selects connectors, models, reasoning effort and permissions. Use desktop Compos for live runtime prompts and permission options beyond a single request. The plugin does not change those settings.
- Archived chats can be read here. Restore them in Compos to continue. The active transcript shows up to 400 recent blocks and 48,000 characters of messages and tool titles. It updates by polling.
- Files are local to the workspace. The client checks for pending Compos edits before opening a file. Avoid simultaneous writes in two editors.
- Use only your own trusted local Compos socket. Its Scheme evaluation API has the authority of your editor. The client does not open a network listener.

See [the specification](docs/SPEC.md) for state, interactions and protocol details. [The handoff](docs/HANDOFF.md) covers testing, deployment, known limits and future work.

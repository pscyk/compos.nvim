# Live Scheme apps in Neovim

A local Compos daemon can serve more apps than the ones that have dedicated Neovim views. Open the actual Compos frontend in one Neovim tab. It shows whatever an app draws, including the workspace bar, listings, pages, charts, photos, chat and permission prompts. When the app redraws, the tab updates.

![Sample incident dashboard from a running Compos frame](live-operations.png)

*The browser frame sent to image.nvim during an isolated test. All incident data is synthetic.*

## First run

1. Start Compos and open Neovim. Use `:ComposPick packages` to inspect package metadata immediately. This works without a browser. Try `:ComposPick packages calendar` to narrow the list.
2. With Node.js 20+ and npm installed, run `:ComposLiveInstall` once. It installs a pinned copy of Playwright Core in the Neovim data directory and downloads Chromium Headless Shell to Playwright's cache. Installing a plugin or opening a workspace never runs npm. See [Playwright browser setup](https://playwright.dev/docs/browsers) for platform requirements.
3. Run **`:ComposDemo`**. This loads the [bundled Scheme example](../examples/operations-preview/) into the daemon for this session. The sample has no account, API, agent or schedule dependency. Press `j` to move from the checkout incident to the pricing incident. Watch the middle page and right chart change. Press `r` twice to resolve and reopen the sample. Press `o` to show its runbook.
4. Press `q` to close the tab. Opening another app while the tab is open reuses its frame. Switch back to your files with normal Neovim tab commands. Returning to the live tab resumes drawing.

Install [image.nvim](https://github.com/3rd/image.nvim) and ImageMagick for a graphical view in a compatible terminal such as Kitty or Rex. See [terminal setup](MEDIA.md). Other terminals get searchable text with pane names, selected rows, buttons and image labels. Keyboard commands still reach the app. Clicks require a graphical view. For a three-column app use a wide terminal.

## Find a package or launch an app

| Command | What it opens |
| --- | --- |
| `:ComposPick packages [filter]` | A read-only Neovim picker for local package metadata and known sources. It does not refresh remotes. |
| `:ComposPick apps [filter]` | Registered apps. Select an entry to launch it. |
| `:ComposPick commands [filter]` | The daemon's command list, including autoloaded commands. Selecting a command runs it. |
| `:ComposPackages` | Compos's interactive package manager. It can fetch updates as part of opening the page. |
| `:ComposApps` | Compos's app registry with modes, commands and open buffers. |
| `:ComposApp [name]` | The live frame, optionally running an exact M-x command. |
| `:ComposOpenLink` | Review the last external page requested by the frame and decide whether to open it in your normal browser. |
| `:ComposLiveClose` | Close this plugin's live frame, even when viewing another tab. |

The [package manager](https://github.com/svs/compos/blob/main/scheme/packages/packages.scm) and [app registry](https://github.com/svs/compos/blob/main/scheme/stdlib/app-registry/app-registry.scm) answer different questions. A package can register several apps, provide libraries only or load on demand. The picker distinguishes observed local state from cached offerings and release pins. Its live counterpart in Compos knows the full package inventory. A loaded package can still need a connected account.

In Packages the **All**, **Packages**, **Stdlib** and **Core** tabs group rows by origin. Available packages appear under Packages. Navigate to a row to preview dependencies and state. Follow the action keys shown by your daemon. A local Scheme customization can change the operation bound to a particular key. Changes in that UI affect the running daemon and can install or remove packages. Use the picker for inspection without management actions.

## Control the live frame

| Key in the live tab | Effect |
| --- | --- |
| `h j k l` | Send arrow keys to the app. |
| `[t` and `]t` | Send left and right, which step tabs on Compos lists. |
| `[w` and `]w` | Invoke the daemon's previous and next group navigation. |
| `i` or `F6` | Capture typing for the app, including ordinary letters and control chords. |
| `Esc` | Release capture. In Normal mode, send Escape to Compos. |
| `F2` or `Alt-x` | Open M-x. The visible command prompt accepts typing. |
| `p` | Send the chosen Neovim register as text. Use `"ap` for register a. |
| `F5` | Repaint. This does not replay the previous command. |
| `?` | Open help in another tab. |
| `q` | Close the client. Use `i` then `q` for the app's own quit key. |

The green **NAV** badge means `hjkl` send arrows. The amber **APP KEYS** badge means the app receives the actual letters. In Packages, `k` can unload a package in this mode. A Compos input prompt shows **PROMPT**. The outlined pane owns input.

Use your normal Neovim `Ctrl-W` commands for windows. Capture forwards the app's own letter bindings. For example, a package's literal `l` action requires input mode when `l` normally sends Right. Read the command inside Compos before accepting a prompt. Mouse, drag and wheel events work over the graphical viewport. Terminal cells limit pointer precision.

## Use your own Scheme

Use `:ComposApp load-file` and enter a trusted local Scheme file path in the Compos prompt. Then run `:ComposApp your-command`. Existing `define-command` and `define-list-mode!` apps work through their own keymaps and renderers. App code runs with the authority of the daemon. Opening a folder does not source its Scheme files.

See [the sample's commands and pane layout](../examples/operations-preview/operations-preview.scm). Edit a copy and load that copy to iterate. A command must be visible in M-x in the active mode. The launcher checks for one exact match and refuses to choose a fuzzy substitute. If an app has a modal dialog open, finish or cancel it first.

## What the Compos demos depend on

| Workflow | Entry point or requirement |
| --- | --- |
| Group context, layouts, buffers | `:ComposApp groups`, `:ComposApp window-layout-halves`, `:ComposApp window-layout-columns`. Layout commands affect the active Compos group. |
| Custom listings, detail pages, charts and actions | `:ComposDemo` runs independent Scheme code. Real [Sentry](https://github.com/compos-dev/compos-sentry) needs the package and account. A metrics screen like the one on the website also needs its dashboard code. |
| Travel galleries and links | [Explore](EXPLORE.md) works with workspace Markdown. A custom Compos travel app can also be launched by its own registered command. |
| App connections, web pages, terminals | `:ComposApps` and `:ComposApp mcp-hub`. Each service uses its own credentials or bridge. [Spotify](https://github.com/compos-dev/compos-spotify) uses its own signed-in player and browser integration. |
| Models, agents, tasks, handoffs, permissions | `:ComposApp ai`, `:ComposApp todo`, `:ComposApp permissions` and the existing Agents and Inbox views. The daemon owns model connectors, tool approvals, memory, secrets and worker execution. |
| Incoming events, agent wakeups and schedules | `:ComposApp events`, `:ComposApp watchers` and `:ComposApp cron-list` display different stages. Event producers, listeners and schedules are configured separately. |
| Workflow changes while running | Reload a trusted file or use Compos's own tools. LiveView delivers the updated app without adding Neovim code for its schema. |

The [website examples](https://compos.svs.io/#how) include custom apps, synthetic scenarios and external services. Installing this client does not provision those accounts, business data or private apps. It does not start WhatsApp, enable feeds, register listeners, schedule jobs, send messages or grant permissions. For unattended work the daemon, host and required bridges have to remain available.

## Configuration

```lua
require('compos').setup({
  live = {
    graphics = true,
    layout = 'halves', -- 'columns' or 'keep' are also supported
    -- executable = '/absolute/path/to/chromium',
  },
})
```

Only a new ungrouped frame with one pane gets the initial layout. Set `keep` for the daemon's default. Set `graphics = false` for text. A custom Chromium binary skips the browser download when installing the runtime. Playwright's matching browser is preferred.

The helper asks the configured local socket for `(editor-url)`. It accepts loopback HTTP only and opens a fresh, non-persistent Chromium context. It never attaches to your existing browser profile. The app has its own frame and shares the daemon's buffers, tasks and package state. As with any Compos client, interacting can make this the daemon's most recently active frame. Use a trusted local daemon.

The graphical viewport displays the upstream web frontend. Browser-native downloads, file choosers, OAuth popups, Tauri-only integrations and sites that block iframe embedding may require the normal browser or desktop app. Closing the client ends the helper. A disconnected view stops forwarding input. Recheck a pending operation after reconnecting, since the server might have received it already.

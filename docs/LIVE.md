# Native Compos apps in Neovim

Use `:Compos` for the workspace dashboard. Use `:ComposApp` for a Scheme app from your local Compos daemon. The app has its own tab and private Compos frame. Each pane is a real Neovim split. You can search with `/`, select text, yank it, resize windows and switch panes with `Ctrl-W`.

![Sample incident list, request path and metrics in three Neovim splits](native-operations.png)

## Try the sample

1. Start Compos and run `:ComposDemo`. It registers the [operations example](../examples/operations-preview/) in the daemon if needed. The four incidents are synthetic.
2. Press `]r` to select the next incident. Watch the detail and hourly chart update. Use `[r` to go back. Ordinary `j` and `k` move by line, including continuation lines.
3. Press `Ctrl-W l` to focus the middle split. Use `]a` to move between **Resolve** and **Open runbook**. Press **Enter** on a button. Resolving the issue lowers the open count and leaves its recorded failures intact.
4. Press `g.` to choose another app action, or use `:ComposKey r` to send the example's resolve or reopen key directly.
5. Use `:q` to close the current split. While the app tab is open, `:ComposRefresh` restores missing panes. Use `:ComposLiveClose` to close the app. Plain `q` keeps its Vim macro behavior.

## Edit a note beside a photo

![A photo with links beside a writable note](native-field-notes.png)

Run `:ComposDemo notes`. In the right split use `gg0ciwAzure<Esc>`, `u`, `Ctrl-R` and `:w`. Close and reopen the example to see the saved word in the same daemon. Press `Ctrl-W h` to reach the photo. Use `]a` to step between Wikipedia and Google Maps. Enter follows the selected link. The [example source](../examples/field-notes/) uses standard Scheme commands.

Both previews in this guide were reconstructed from real Neovim terminal cells and the corresponding image.nvim placements. Only the individual figures are images in the running app.

## Find a command

| Command | What it does |
| --- | --- |
| `:ComposPick packages calendar` | Search known packages locally without refreshing remote sources. Omit the filter to see the full local catalog. |
| `:ComposPick apps` | Find a registered app and select it to launch. |
| `:ComposPick commands` | Find an M-x command, including autoloaded commands. Selecting one runs it. |
| `:ComposApps` | Browse the daemon's app registry, modes and commands. |
| `:ComposPackages` | Open the package manager. Opening it can fetch updates from configured sources. |
| `:ComposApp events` | Run an exact command. Without a name, return to the app tab or open the registry. |

A package may register several apps or provide libraries only. A loaded app can still need a connected account. In Packages, use the **All**, **Packages**, **Stdlib** and **Core** tabs to browse by origin. Package actions affect the running daemon and can install, unload or remove software.

## Work in an app

The following shortcuts apply to generated, read-only panes. Use `g.` or `:ComposAction` in any app pane for its action picker.

| Keys | Result |
| --- | --- |
| `[r` / `]r` | Previous or next list record, with a preview when the app provides one |
| `[a` / `]a` | Previous or next button, link or other control |
| `Enter` | Activate the control under the cursor or send the row's Return key |
| `gx` | Open the link or control under the cursor |
| `[t` / `]t` | Send left or right to step through tabs in lists that support them |
| `F5` | Refresh from the daemon |

Vim shortcuts appear in each split's status line. With Lualine, a custom status line or one shared status line, the shortcuts move to the pane header. App bindings start with `:ComposKey`. A gold highlight marks the control under the cursor. Green marks the active tab. Use `:ComposKey /` to run a list's own filter. Use `:ComposKey k` only if you intend the app's `k` action, which can unload a package in Packages. Local `k` moves the Vim cursor. A supported Compos prompt uses Neovim's input or selection UI. Use `:ComposPrompt` to return to a pending prompt.

Writable daemon buffers use Neovim's `acwrite` mode. Edit normally and use `:w` to send your changes to Compos. For a file-backed buffer this also requests a save to disk. If the daemon copy changes while you edit, use `:ComposAppDiff` to compare the two versions. `:ComposAppReload` reloads a clean buffer. **`:ComposAppReload!` discards local edits** in the current app buffer.

## Custom apps and service connections

Run `:ComposApp load-file` and give Compos a trusted local Scheme file, then run `:ComposApp your-command`. Loading Scheme executes code in the daemon. Opening a workspace folder does not automatically load its Scheme files.

Try `:ComposApp events` for incoming events, `:ComposApp watchers` for agent listeners and `:ComposApp cron-list` for schedules. Each view reads a different part of Compos. Incoming feeds, accounts, listeners and jobs require their own setup. Background work depends on the host, daemon and any required bridges remaining available.

## Frame and recovery

Each app session starts on a private, empty Compos frame. Other workspaces’ recent buffers stay out of the new splits. If a preview covers the list that opened it, Compos uses the app’s own layout to bring both back. Neovim closes its splits immediately. Compos keeps the private frame for one preview interval plus 100 ms so a late list preview stays off your desktop.

A temporary handler keeps the frame alive across tab switches. A heartbeat runs every 20 seconds. The daemon releases a disconnected client after 90 seconds without a heartbeat and removes the handler after the last native client closes. A daemon restart can invalidate the frame. No command or edit is automatically repeated after a disconnect.

If the frame is gone, open a fresh app with `:ComposApp`. When you still have edits, `:ComposLiveClose!` detaches them into ordinary unnamed Neovim buffers. Check `:ls` and use `:write {path}` to save copies before quitting. This also works if the app has removed the original buffer. `:ComposAppReload!` explicitly discards a local edit when the matching remote buffer still exists.

## Configuration and limits

These defaults belong in your lazy.nvim `opts` table.

```lua
live = {
  graphics = true,
  layout = 'halves',
  refresh_ms = 1500,
  preview_ms = 110,
},
```

`layout` selects the initial pane layout. Choose `'halves'`, `'columns'` or `'keep'` to retain the daemon's choice. An app can request its own layout. `refresh_ms` controls visible app polling (minimum 400 ms). `preview_ms` controls the delay after moving between records (minimum 30 ms).

The renderer supports text, lists, buttons, links, statistics, tables, read-only Markdown and static HTML with the corresponding Neovim parser. Live websites, scripts and remote terminal emulation are outside the native renderer. These surfaces expose their supplied text or an explicit link when available. Generated UI, chat histories and narrowed buffers stay read-only. Raw app text above 1 MiB is withheld from the projection. Use the file directly for large edits. App writes are limited to 680 KiB. [Terminal graphics](MEDIA.md) add local images and supported SVG diagrams. Set `graphics = false` for text and available figure labels. Custom styling, embedded websites, media playback and desktop dialogs can require the upstream client. The frame has its own layout, while buffers, tasks and package state remain shared with the daemon.

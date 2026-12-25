# Workspace events

This optional adapter lets an open dashboard wait for Compos to report a change. It works over the same local socket as ordinary dashboard reads. Polling remains the default.

## Enable it

Load the bridge **after the packages** in `~/.compos/init.scm`. Use one of these lines, depending on how you installed compos.nvim.

For `scripts/install-local.sh` with its default paths, use

```scheme
(load (expand-path "~/.local/share/compos.nvim/current/lua/compos/support/workspace-events.scm"))
```

For lazy.nvim with its default paths, use

```scheme
(load (expand-path "~/.local/share/nvim/lazy/compos.nvim/lua/compos/support/workspace-events.scm"))
```

With a custom install, find the file after opening Compos with `:lua print(vim.api.nvim_get_runtime_file('lua/compos/support/workspace-events.scm', false)[1])`. The daemon must be able to read this file. Load the line in Compos or let it run on the daemon's next start.

Add `workspace_events = true` to your existing Neovim setup table or lazy.nvim `opts`. Reopen the workspace and run `:checkhealth compos`. It reports active, available without a subscription, or unavailable. If the package is absent or incompatible, the dashboard keeps its v0.9.46 request-response path. Use `:ComposRefresh` to try again after loading the package. To disable, remove the option and reopen Neovim. Remove the load line before uninstalling the plugin.

## What refreshes

- A task edit, chat lifecycle change or attention change refreshes the workspace lists and current live chat. Every workspace shares the global inbox.
- An agent batch in the current workspace refreshes the selected live transcript. Updates arriving together share a read. After an idle period the client waits 60 ms to collect changes, then spaces successive event reads at least 300 ms apart.
- Local Files, Research, Explore, Graph and Overview checks keep the configured `refresh_ms` cadence and run when returning to the tab. A full check about once a minute covers changes that bypass native hooks, including direct archive edits. Use `:ComposRefresh` for an immediate check.
- Inline replies retain their own update loop. No connector, model or desktop window is needed by the bridge.

## Protocol and limits

The first v1 reply establishes a workspace ID, a reader generation (`epoch`) and a cursor **before** the usual task and chat list requests. Those reads form the snapshot. They can finish at different times. A change during either read is covered by the next request after that cursor.

The [Compos RPC server](https://github.com/svs/compos/blob/v0.9.47/apps/compos_rpc/lib/compos/rpc/server.ex) supports deferred replies. The bridge holds one read with `eval-defer!` until a native hook fires or a 15-second heartbeat is due. Each reply identifies a range from the previous cursor, exclusive, through the new cursor, inclusive. The daemon remembers the latest change and latest list change per reader. It can summarize up to 64 changes in one reply. A missing range, expired reader, daemon restart or larger backlog causes a fresh snapshot. Duplicate ranges are ignored.

Only the current Neovim process keeps the per-workspace cursors. After a socket failure it resumes from the same cursor and uses ordinary reads while disconnected. Reconnecting never resends a prompt, mutation or open action. Switching or closing unregisters the reader. The last reader removes the hooks. If a close is lost, the daemon expires the reader after at most two heartbeat periods.

A daemon holds up to 32 readers. Event replies are capped at 2 KiB and contain only version, workspace, epoch, range and change kind. Snapshot reads keep the existing 16 MiB per-reply limit, 60 archived rows and live transcript tail of 400 blocks or 48,000 characters. A busy workspace can still pay for full list reads on task changes.

## Reproduce the measurements

Run from the repository root with a local Compos binary. Each command creates and removes a private daemon and home.

```sh
export COMPOS_BIN="$HOME/.local/bin/compos" ERL_AFLAGS='+S 3:3'
scripts/test-daemon.sh tests/workspace_events_daemon.lua
scripts/test-daemon.sh scripts/benchmark-events.lua
```

Measured on an Apple M5 with macOS 26.4.1, Neovim 0.12.2 and Compos 0.9.47. The benchmark creates 200 task records, 120 archive files and one live draft on the disposable daemon. It warms the Agents view and counts RPCs started during an idle window long enough to include the minute check. CPU time comes from the daemon process and headless Neovim. The Open view then receives five real task edits at different points in the refresh cycle. Latency runs from issuing the update until its new title appears in the board buffer.

| Mode | Idle window | RPCs | List pairs | Transcript reads | Daemon CPU | Neovim CPU | Median edit to board |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Default polling | 66.3 s | 90 | 13 | 64 | 4.80 s | 0.170 s | 2,696 ms |
| Events | 65.8 s | 7 | 1 | 1 | 0.33 s | 0.092 s | 95 ms |

The event count includes four wait renewals. Individual delays were 4,742, 3,660, 2,696, 1,700 and 702 ms with polling, and 95, 93, 94, 97 and 98 ms with events. These local measurements use generated records and an idle live chat. Active-agent traffic, machine load and workspace size will affect the result.

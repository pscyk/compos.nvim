# Engineering handoff

## Start in one minute

1. Start the existing Compos daemon. Check `:checkhealth compos` from a fresh Neovim process.
2. Run `:ComposJobs` or `:ComposFolder`. Use `j/k` for rows and `[t` and `]t` for views. In Files, expand with `l`, collapse with `h` and toggle hidden entries with `H`. Confirm you see the expected workspace before assigning anything.
3. Open **Agents**, select a conversation and press `i`. Type a question, then press Escape and `q` to leave it unsent. Return to the same chat and press `i`. The draft should still be there.
4. In a disposable workspace, use `c` to create a task, `N` to add a note and `d` to close it. Check the desktop's Todo view. Both clients read the same native record.

Read the [product and protocol spec](SPEC.md) for acceptance criteria. Use the [GitHub issue tracker](https://github.com/pscyk/compos.nvim/issues) for active work.

## Inline replies

Read [the interaction guide](INLINE.md) and the [protocol notes](SPEC.md#editable-buffer-replies). The shared Vim operator is in `operator.lua`. Source tracking, display and daemon ownership are separate modules under `lua/compos/inline*`. Keep the two daemon tests on the temporary home created by `scripts/test-daemon.sh`. The workspace test starts in Files and returns through Agents. An explicit named destination must finish loading its chat list before the navigation callback runs.

## Visual workspaces

[Explore](EXPLORE.md) uses the existing rail, board and chat panes. Keep source parsing in `explore_source.lua` free of side effects, layout in `explore_view.lua`, and targeting and input checks in `explore.lua`. The gallery shares the original image adapter with reports and Markdown. The optional `col` and `width` fields place several photos on one row. Neovim byte columns differ from the virtual cell offsets used by the image backend.

The public [Phuket sample](../examples/phuket) includes local CC0 photos. Use a copy when testing file edits. The workspace test runs on an isolated stub, checks the right chat and a changed-photo refusal, and returns from a real file edit. Recheck both wide and narrow layouts when changing entry selection.

## Live app client

Read [LIVE.md](LIVE.md) for user commands and the limits of embedding. The native catalog and optional browser frame are independent. The app example contains only synthetic data. The regular disposable suite includes the catalog and Scheme example. For browser verification, run `:ComposLiveInstall` once in Neovim and pass the existing Neovim data directory and browser cache into the test. The script assigns a fresh home, daemon state and loopback port.

```sh
XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}" \
PLAYWRIGHT_BROWSERS_PATH="${PLAYWRIGHT_BROWSERS_PATH:-$HOME/Library/Caches/ms-playwright}" \
./scripts/test-daemon.sh tests/live_daemon.lua
```

The example above uses the macOS browser cache. For Linux use your Playwright browser directory, normally `~/.cache/ms-playwright`. The interactive test loads a local Scheme app, changes a synthetic issue, opens a runbook, switches to other built-in apps, leaves an unsaved buffer alone and rejects a missing command. Do not use the user's daemon for fixture tests.

The browser transport also has a loopback-only regression test with a synthetic page. Set `COMPOS_TEST_PLAYWRIGHT` to the absolute `node_modules/playwright-core` directory reported by the third element of `require('compos.live_runtime').argv()`, then run `node --test tests/live_protocol.cjs`. This covers an unchanged page during reconnect in both display modes, stale input, resize, graphical clicking and process shutdown. Without this variable only URL and name validation runs.

## Optional dashboards

[Research and meeting workspaces](WORKSPACES.md) share the normal board and detail lifecycle. Review [Calendar sources](CALENDAR.md), [Exa lookup](PEOPLE.md), [terminal media](MEDIA.md) and [Recall](RECALL.md) before changing the integrations. The test suite uses temporary files, synthetic calendar responses and mocked Exa transport. A local profile lookup or research draft must never send data merely because a dashboard was opened.

## Ownership

The only shipped changes are in this client. No Compos fork, migration, extra service, database or hosted endpoint is required. The client reads the user-selected local daemon. It neither starts the daemon nor installs or changes the user's model configuration. The desktop retains ownership of agent sessions, permission cards, live runtime prompts and browser skills.

The reference installation was Compos 0.9.46, commit `c0617e9d`, and Neovim 0.12.2 on macOS. Upstream main at implementation time was `e0911db5`. The client is coupled to the Scheme APIs in [the reference release](https://github.com/svs/compos/tree/v0.9.46), including private helpers. Treat new releases as compatibility work until the integration suite passes.

## Markdown interaction

See [the Markdown guide](MARKDOWN.md). The Overview renderer returns a source map alongside its frame. Files indexes its raw preview with Tree-sitter. Both feed `md_context.lua`, `md_display.lua` and `md_actions.lua`. Context and render marks stay in the current Neovim session. The Compos task store and its chat ownership rules remain authoritative. Check `tests/interactive_markdown.lua` for terminal behavior and `tests/md_workspace.lua` for a full task and agent round trip with a stub and temporary home. Never run that test against a working daemon.

## Development loop

Run `./scripts/preview.sh` from a worktree to try its UI in a fresh, separate Neovim process. It leaves the installed release untouched. A preview still connects to the configured daemon. For disposable tests, set `COMPOS_NVIM_SOCKET` and isolate `XDG_STATE_HOME`.

Use a feature worktree branched from freshly fetched origin/main. Keep the main checkout clean. File management reuses an optional Snacks installation. Set `COMPOS_SNACKS` to its checkout path to run the file manager tests against a disposable folder with system Trash disabled for that test process.

```sh
git fetch origin
git worktree add ../compos.nvim-wt-next -b feat/next origin/main
cd ../compos.nvim-wt-next
export COMPOS_SNACKS="$HOME/.local/share/nvim/lazy/snacks.nvim"
export COMPOS_RENDER_MARKDOWN="$HOME/.local/share/nvim/lazy/render-markdown.nvim"
./tests/run.sh
./scripts/test-daemon.sh
LAZY_PATH="$HOME/.local/share/nvim/lazy/lazy.nvim" ./tests/lazy_install.sh
```

The preview tests run with basic formatting and again with the optional renderer if `COMPOS_RENDER_MARKDOWN` is set. The document tests exercise late callbacks, selection changes, paging, text and graphics. Install Poppler to include real PDF page extraction. On macOS run `./tests/html-preview.sh` separately with Swift and ImageMagick to check the static renderer, including network isolation, long pages, and 4-arg white vs. 5-arg `#RRGGBB` background fills.

The first command suite runs RPC, view, chat view, tool output, lifecycle, intel, OSINT research, SQLite/JSON dashboard cache (`tests/cache.lua`), AI dashboard designer (`tests/designer.lua`), cockpit layout, question UI and permission UI tests without a daemon if `COMPOS_NVIM_SOCKET` is unset. The second suite creates a temporary home, selects loopback ports, starts the installed `compos` executable, waits for the Unix socket, runs the integration suites and stops only the daemon it started. Set `COMPOS_BIN` to the absolute binary path if needed. It needs Python 3, Neovim with the Markdown inline parser, jq and the Compos binary. Allow a few minutes for cold startup. `KEEP_COMPOS_TEST=1` preserves the temporary directory for debugging. Remove retained fixtures when finished.

**Never point the integration suites at a working daemon.** They create groups and test files, install a stub connector and modify summary and compaction behavior in the disposable process. A fixture deliberately creates conflicting IDs. Tests verify the temporary home before writing. The native RPC socket is privileged. Keep it local.

Run manually from a worktree against an already running disposable daemon:

```sh
COMPOS_NVIM_SOCKET=/path/to/test/state/sock \
  nvim -u NONE -i NONE -n --cmd 'set rtp^=.' -c 'runtime plugin/compos.lua' -c Compos
```

Formatting uses StyLua and the tracked `.stylua.toml`. Run `stylua --check lua plugin tests` before merging. The test entry point uses Neovim's Lua runtime.

## Verification record

| Check | Evidence and scope |
| --- | --- |
| Read-only compatibility | Listed real groups and task states through the same local Unix socket used by the desktop. No live application was started by a test. |
| Real chat | In a private test workspace an agent accepted a prompt, Neovim exited, and a later client read the completed reply. A separate assigned task returned the requested reply and saved its review through Compos. These are small connectivity checks. |
| Native UI | Exercised the board in a detached terminal, including resizing, composing and sending a follow-up to a local scripted backend. The README image comes from a terminal capture of that fixture. |
| Chat regression | Exercise `tests/view.lua`, `tests/lifecycle.lua`, `tests/tool_output.lua` and the isolated daemon. Check a long chat on screen with tools collapsed and expanded, including a wrapped employer link, before releasing. The December 17 verification used eight live conversations and 220 completed calls read-only. |
| Model choice | The build team used persistent effort for longer implementation and audit work. The client follows daemon routing. An early isolated experiment explicitly tested persistent effort, then the override was removed. |
| Independent review | The Codex account rejected the requested Neon model at xhigh. The fallback reviewer ran on GPT-6.3 Astra at xhigh. The review found cross-workspace prompt context and two callback races. Both paths have regression coverage. |
| Configuration | A copy of the existing Lazy.nvim and Carbonfox setup loaded the client via the site path. No edit to the user's Neovim git checkout is needed. |
| AI Dashboard Designer & Cache DB | Verified real Retina 2× multi-page WebKit PNG renders across Job Applications, HyperGate-WM (embedded local PNG plot + flat SVG gauge), and Meetings (cached local JPEG/PNG avatars + monogram fallback), `#10171c` Page-2 trailing fill, SQLite SQLi/`0600`/symlink/LRU + atomic JSON fallback (`tests/cache.lua`, `tests/designer.lua`), `1..273` single/double ambiwidth sweeps, `./tests/html-preview.sh`, `stylua --check`, and full disposable `./scripts/test-daemon.sh`. |

## Failure guide

| Symptom | Check first |
| --- | --- |
| Offline | Check `:checkhealth compos`, the effective socket path and Compos daemon status. The dashboard can retry reads. It never repeats a failed mutation. |
| Unknown result | Reopen the task or chat and check the native record before trying a write again. A timeout cannot prove a rejected operation. |
| Question response | Check the ANSWER label and the recipient in the review menu. Use `tests/question_ui.lua` for the draft and confirmation paths. `tests/answers.lua` uses a disposable daemon and an offline connector for persistence and delivery. |
| Agent not starting | Set the working folder in Compos. Resolve dirty task files, conflicting assignees and existing drafts there. Look for a pending permission or question. |
| Stale conversation | Inspect the desktop runtime and archive. Restoring a conversation is distinct from resuming the original model session. |
| Different Applied counts | The Neovim view requires affirmative evidence. A desktop plugin that treats every completed application as submitted can overcount. Keep eligibility research in Review. |
| Dashboard command missing | Check `:verbose command ComposJobs` and `:set runtimepath?`. The old standalone job reader can define the same command if manually sourced. Avoid loading it alongside this plugin. |
| Form skill unavailable | The skill must exist in the selected Compos instance. The Neovim client drafts the request. It cannot provide browser credentials, grant approvals or confirm submission on its own. |

## Installation and rollback

For a lazy.nvim release, keep `lazy.lua` and `plugin/compos.lua` in sync. The isolated lazy test exercises both a bare spec and a configured spec, compares the real command lists and checks the help tags. Verify the public version in a fresh data directory before recommending it. A local installation already provides the client, so avoid also installing a lazy.nvim copy in that profile.

Model routing stays in the daemon. A private `(compos-nvim-route-draft! buffer text)` function can apply local policy. Ordinary Compos installations need no hook.

Build from a clean detached worktree at the merged commit. Run `./scripts/install-local.sh` there. It copies runtime files, docs and the launcher into a versioned user data directory and installs four links. The data root defaults to `~/.local/share`. The installed links are `nvim/site/lua/compos`, `nvim/site/plugin/compos.lua`, `nvim/site/doc/compos.nvim.txt` and `~/.local/bin/compos-nvim`. A fresh editor uses the release selected by `compos.nvim/current`.

Reinstall a previous clean commit to roll back. For removal, inspect each link with `readlink` and unlink only links targeting this installation. Leave daemon state and workspace folders untouched. The Neovim navigation state and dashboard SQLite cache (`dashboard-cache.sqlite`) live in `stdpath('state')/compos.nvim`. Removing that directory resets saved navigation and cached dashboard renders only (workspace `Dashboard/` files stay intact).

## Next maintainer

- [Live questions](LIVE_QUESTIONS.md) bind an answer to the exact requesting agent and the displayed payload. Keep the shared daemon lock with one-time permission decisions and inline cancellation. Test duplicate callbacks and competing clients on a private stub.
- [Chat history](ARCHIVES.md) covers paging, live scrollback and explicit restore. Test against a workspace whose original chat was reopened by the desktop between listing and resume.
- [File conflicts](CONFLICTS.md) documents disk and daemon checks, first saves, and buffered recovery. Verify both programmatic and real interactive writes, including `:silent! write!`, after changes to the write guard.
- [Workspace events](WORKSPACE_EVENTS.md) documents the optional Scheme bridge and its benchmark. Keep the no-package path functional and avoid replaying any mutation on reconnect.

### Paste-ready continuation

> Continue work on pscyk/compos.nvim from a fresh feature worktree. Read docs/SPEC.md, docs/HANDOFF.md and the open issues. Reproduce the issue you choose against an isolated Compos daemon before making changes. Keep task state and agent routing in Compos. Preserve Neovim input and never move the desktop frame or copy its selection into model prompts. Test fragmented replies, stale IDs, retries and keyboard navigation. Run the full disposable suite, document any daemon version constraint and link the issue in your PR. Do not submit a real application or message anyone as a test.

# Chat history and resume

Run `:ComposArchives first` in an open Compos workspace to select its newest saved conversation in **Agents**. Moving to an archive previews the saved transcript. Previewing or paging never starts an agent.

| Command | Effect |
| --- | --- |
| `:ComposArchives next` | Show up to 60 older archives. Live chats stay on the list. |
| `:ComposArchives prev` | Go back one page. |
| `:ComposArchives first` | Return to the newest archives. |
| `:ComposOlder` | Load earlier messages above the current transcript, including in a live chat. Repeat as needed. |
| `:ComposLatest` | Return to the end and resume following a live chat. |
| `:ComposResume` | Restore the selected archive or switch to its existing Compos chat. |

Without an argument, `:ComposArchives` opens the first page from another view or advances to the next page in Agents. Use the usual navigation keys to select a row and Enter to focus the transcript. The commands add no mappings to text buffers.

Archive pages use the last saved time and filename as the boundary. Newer arrivals and reopened chats do not shift this boundary. A workspace refresh keeps the current page. Switching workspaces resets the page.

## Reading a long chat

Each read takes up to 48,000 characters or 400 live blocks. A long message can span several reads. Scroll up and run `:ComposOlder` to keep your place as earlier text appears. Running it from the end takes you to the boundary between pages. Use `:ComposView info` or `:ComposView log` for the transcript if you are viewing a summary.

While you read older messages the transcript stays still. The agent can keep working in Compos. Run `:ComposLatest` to see its latest output. If Compos rewrites the earlier transcript, return to the latest page before paging again.

## Continuing an archive

Only `:ComposResume` reopens a saved conversation. It sends nothing. Press `i` to compose a reply and Ctrl-S to send it. If the desktop already has a draft, finish or clear it there before sending from Neovim. Use Esc then `q` to hide a Neovim draft before browsing history.

Compos checks the workspace, log name and original chat ID again during resume. A matching open chat is reused even if it was renamed. Archives without a verifiable ID stay read-only. A conflicting owner, changed ID or different log blocks the restore. If a request times out, refresh Agents and check for the existing chat before trying again.

The preview excludes the serialized chat record. Live scrollback uses Compos message ranges up to the input boundary. Desktop selections and unsent input are never part of a resume request.

## Offline verification

Run the dashboard checks from the plugin root.

```sh
nvim --headless -u NONE -i NONE -n --cmd 'set rtp^=.' -l tests/archives.lua
./tests/lazy_install.sh
```

For the native tests, use the disposable daemon runner. It creates its own home and socket. The archive fixture uses a scripted local connector.

```sh
COMPOS_BIN="$HOME/.local/bin/compos" ERL_AFLAGS='+S 3:3' ./scripts/test-daemon.sh
```
